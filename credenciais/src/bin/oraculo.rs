// Oraculo emissor do Detran: escuta o EmissaoSolicitada do DetranEmissor na
// indy_besu e atende os pedidos prontos em lote (oraculo::preparar_lote: reserva
// a nova CRLV de cada comprador e assina uma entrada que revoga todas as
// anteriores), manda tudo numa transacao so (confirmarEmissoes: o contrato
// publica a revogacao e grava um ack por pedido, que o relayer leva ao Fabric)
// e, confirmada a transacao, entrega as novas CRLVs nas carteiras
// (oraculo::concluir_lote). O pagamento ja foi feito: nenhum pedido e recusado.
// Um lote que falha e tentado de novo pedido a pedido; cada pedido tenta ate
// emitir, com espera crescente, sem segurar os outros; o que depende do Detran
// e a falha que se repete viram AVISO no log.
//
//   INDY_RPC               no da indy_besu (padrao http://127.0.0.1:8645)
//   DETRAN_EMISSOR         endereco do DetranEmissor (padrao: deployments da indy_besu)
//   INDY_DEPLOYMENTS       arquivo de deployments da indy_besu (padrao indy-besu/deployments/indy_besu.json)
//   ORACULO_INTERVALO_MS   intervalo entre as leituras dos eventos e entre as
//                          consultas do recibo (padrao 250; o bloco da indy_besu e de 1 s)
//   ORACULO_ESPERA_SEG     espera da 1a nova tentativa de um pedido que falhou (padrao 3)
//   ORACULO_ESPERA_MAX_SEG espera maxima entre tentativas do mesmo pedido (padrao 60)
//   ORACULO_LOTE           pedidos por transacao de confirmacao (padrao 10, ate 20)
//
// So atende pedido PENDENTE no contrato; ao subir, le os eventos desde o bloco 0
// e, dos ja confirmados, so entrega a CRLV que ficou reservada (queda depois da
// transacao). O preparo e idempotente, entao tentar de novo ou cair no meio de
// um pedido nao revoga nem emite duas vezes.

use detran_credenciais::{
    detran,
    ledger::BesuLedger,
    oraculo::{self, Erro, Fila, Item, Lote, Solicitacao, AVISO_TENTATIVAS},
};
use futures::FutureExt;
use std::{
    cell::Cell,
    env, fs,
    future::Future,
    panic::AssertUnwindSafe,
    path::PathBuf,
    str::FromStr,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use web3::{
    ethabi::{self, ParamType, Token},
    signing::{keccak256, SecretKey},
    transports::Http,
    types::{
        Address, BlockNumber, Bytes, CallRequest, FilterBuilder, TransactionParameters, H256, U256,
        U64,
    },
    Web3,
};

const PENDENTE: u64 = 1;
const CONFIRMADA: u64 = 2;
// limite de gas da confirmacao: base + por pedido (~250 mil medidos por pedido)
const GAS_BASE: u64 = 500_000;
const GAS_PEDIDO: u64 = 400_000;
// pedidos por transacao: o DetranEmissor aceita ate MAX_LOTE (20)
const MAX_LOTE: usize = 20;
// quanto a transacao espera pelo recibo antes de virar falha (nova tentativa)
const RECIBO_MAX: Duration = Duration::from_secs(60);
// o Besu limita o intervalo do eth_getLogs (padrao 5000 blocos): le em janelas
const JANELA: u64 = 1000;
const EVENTO: &str = "EmissaoSolicitada(bytes32,string,string,string,string,string,string,uint64)";

struct Oraculo {
    // entre as consultas do recibo
    intervalo: Duration,
    // pedidos por transacao de confirmacao
    lote: usize,
    // acertar o acumulador local com a rede no proximo preparo (ao subir e
    // depois de uma falha)
    sincronizar: Cell<bool>,
    web3: Web3<Http>,
    ledger: BesuLedger,
    contrato: Address,
    chave: SecretKey,
    chain_id: u64,
}

fn log(msg: &str) {
    eprintln!("[oraculo] {msg}");
}

fn agora() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

fn env_num(nome: &str, padrao: u64) -> u64 {
    env::var(nome)
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(padrao)
}

fn deployments() -> PathBuf {
    env::var("INDY_DEPLOYMENTS")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../indy-besu/deployments/indy_besu.json")
        })
}

fn endereco_emissor() -> Result<Address, String> {
    // vazio conta como ausente (o docker compose passa a variavel sempre)
    let texto = match env::var("DETRAN_EMISSOR") {
        Ok(e) if !e.is_empty() => e,
        _ => {
            let path = deployments();
            let bz = fs::read(&path)
                .map_err(|e| format!("{}: {e} (make indy-deploy-emissor)", path.display()))?;
            let json: serde_json::Value = serde_json::from_slice(&bz).map_err(|e| e.to_string())?;
            json["detran_emissor"]
                .as_str()
                .ok_or_else(|| {
                    format!(
                        "{} sem detran_emissor (make indy-deploy-emissor)",
                        path.display()
                    )
                })?
                .to_string()
        }
    };
    Address::from_str(texto.trim_start_matches("0x")).map_err(|e| format!("endereco {texto}: {e}"))
}

fn chamada(funcao: &str, tipos: &[ParamType], args: &[Token]) -> Vec<u8> {
    let mut dados = ethabi::short_signature(funcao, tipos).to_vec();
    dados.extend(ethabi::encode(args));
    dados
}

// confirmarEmissoes(pedidos, idsCRLV, Revogacao) ou
// confirmarEmissoesSemRevogar(pedidos, idsCRLV) do DetranEmissor; a tupla segue
// o struct Revogacao: (identidade, v, r, s, idRegistro, emissorId, entrada)
fn confirmacao(lote: &Lote) -> Result<(&'static str, Vec<u8>), String> {
    let lista = |f: fn(&Item) -> String| {
        Token::Array(lote.itens.iter().map(|i| Token::String(f(i))).collect())
    };
    let pedidos = lista(|i| i.solicitacao.pedido_id.clone());
    let ids = lista(|i| i.id_crlv.clone());
    let texto = ParamType::Array(Box::new(ParamType::String));
    let Some(r) = &lote.revogacao else {
        let funcao = "confirmarEmissoesSemRevogar";
        return Ok((
            funcao,
            chamada(funcao, &[texto.clone(), texto], &[pedidos, ids]),
        ));
    };
    let identidade = Address::from_str(r.identidade.trim_start_matches("0x"))
        .map_err(|e| format!("identidade {}: {e}", r.identidade))?;
    let tupla = ParamType::Tuple(vec![
        ParamType::Address,
        ParamType::Uint(8),
        ParamType::FixedBytes(32),
        ParamType::FixedBytes(32),
        ParamType::FixedBytes(32),
        ParamType::String,
        ParamType::Bytes,
    ]);
    let funcao = "confirmarEmissoes";
    Ok((
        funcao,
        chamada(
            funcao,
            &[texto.clone(), texto, tupla],
            &[
                pedidos,
                ids,
                Token::Tuple(vec![
                    Token::Address(identidade),
                    Token::Uint(r.v.into()),
                    Token::FixedBytes(r.r.clone()),
                    Token::FixedBytes(r.s.clone()),
                    Token::FixedBytes(r.id_registro.clone()),
                    Token::String(r.emissor_id.clone()),
                    Token::Bytes(r.entrada.clone()),
                ]),
            ],
        ),
    ))
}

// panic do VDR (consulta a indy_besu) vira falha do pedido, nao derruba o oraculo
async fn protegido<T>(passo: impl Future<Output = Result<T, Erro>>) -> Result<T, Erro> {
    match AssertUnwindSafe(passo).catch_unwind().await {
        Ok(resultado) => resultado,
        Err(panic) => {
            let motivo = panic
                .downcast_ref::<String>()
                .map(String::as_str)
                .or_else(|| panic.downcast_ref::<&str>().copied())
                .unwrap_or("panic");
            Err(Erro::Falha(format!("indy_besu indisponivel: {motivo}")))
        }
    }
}

fn decodificar(dados: &[u8]) -> Result<Solicitacao, String> {
    let tipos = [
        ParamType::String,
        ParamType::String,
        ParamType::String,
        ParamType::String,
        ParamType::String,
        ParamType::String,
        ParamType::Uint(64),
    ];
    let tokens = ethabi::decode(&tipos, dados).map_err(|e| e.to_string())?;
    let texto = |i: usize| tokens[i].clone().into_string().unwrap_or_default();
    Ok(Solicitacao {
        pedido_id: texto(0),
        placa: texto(1),
        did_vendedor: texto(2),
        did_comprador: texto(3),
        crlv_anterior: texto(4),
        cred_def_crlv: texto(5),
        sequencia: tokens[6].clone().into_uint().unwrap_or_default().as_u64(),
    })
}

impl Oraculo {
    async fn situacao(&self, pedido: &str) -> Result<u64, String> {
        let dados = chamada(
            "situacao",
            &[ParamType::String],
            &[Token::String(pedido.to_string())],
        );
        let req = CallRequest {
            to: Some(self.contrato),
            data: Some(Bytes(dados)),
            ..Default::default()
        };
        let resp = self
            .web3
            .eth()
            .call(req, None)
            .await
            .map_err(|e| e.to_string())?;
        let tokens = ethabi::decode(&[ParamType::Uint(8)], &resp.0).map_err(|e| e.to_string())?;
        Ok(tokens[0].clone().into_uint().unwrap_or_default().as_u64())
    }

    // transacao legada com gas 0 (a indy_besu nao cobra e a conta nao tem
    // saldo); limite de gas pelo tamanho do lote
    async fn enviar(&self, funcao: &str, dados: Vec<u8>, pedidos: usize) -> Result<H256, String> {
        let tx = TransactionParameters {
            to: Some(self.contrato),
            gas: U256::from(GAS_BASE + GAS_PEDIDO * pedidos as u64),
            gas_price: Some(U256::zero()),
            data: Bytes(dados),
            chain_id: Some(self.chain_id),
            ..Default::default()
        };
        let assinada = self
            .web3
            .accounts()
            .sign_transaction(tx, &self.chave)
            .await
            .map_err(|e| e.to_string())?;
        let hash = self
            .web3
            .eth()
            .send_raw_transaction(assinada.raw_transaction)
            .await
            .map_err(|e| e.to_string())?;
        let inicio = Instant::now();
        while inicio.elapsed() < RECIBO_MAX {
            if let Some(recibo) = self
                .web3
                .eth()
                .transaction_receipt(hash)
                .await
                .map_err(|e| e.to_string())?
            {
                if recibo.status != Some(U64::one()) {
                    return Err(format!("{funcao} revertida (tx {hash:?})"));
                }
                return Ok(hash);
            }
            async_std::task::sleep(self.intervalo).await;
        }
        Err(format!("{funcao} sem recibo (tx {hash:?})"))
    }

    // preparo, transacao e entrega do lote; devolve tambem o tempo ate os acks
    // gravados e as solicitacoes que ficaram fora. Com a trava do detran.json do
    // preparo a entrega: o servico nao grava no meio (nem revoga com o
    // acumulador que a revogacao assinada ja usou)
    async fn confirmar_lote(
        &self,
        solicitacoes: &[Solicitacao],
    ) -> Result<(Lote, Option<(H256, u128)>, Vec<(Solicitacao, Erro)>), Erro> {
        let inicio = Instant::now();
        let _trava = detran::travar().map_err(Erro::Falha)?;
        let sincronizar = self.sincronizar.get();
        let (lote, fora) = protegido(oraculo::preparar_lote(
            &self.ledger,
            solicitacoes,
            sincronizar,
        ))
        .await?;
        self.sincronizar.set(false);
        if lote.itens.is_empty() {
            return Ok((lote, None, fora));
        }
        let (funcao, dados) = confirmacao(&lote).map_err(Erro::Falha)?;
        let tx = self
            .enviar(funcao, dados, lote.itens.len())
            .await
            .map_err(Erro::Falha)?;
        let confirmado = inicio.elapsed().as_millis();
        oraculo::concluir_lote(&lote)?;
        Ok((lote, Some((tx, confirmado)), fora))
    }

    // um lote: Ok com os atendidos (e os que ficaram fora, com o erro); Err se o
    // lote inteiro falhou (preparo, transacao ou entrega)
    async fn atender_lote(
        &self,
        solicitacoes: &[Solicitacao],
        fila: &mut Fila,
    ) -> Result<(), Erro> {
        let inicio = Instant::now();
        let resultado = self.confirmar_lote(solicitacoes).await;
        if resultado.is_err() {
            self.sincronizar.set(true);
        }
        let (lote, tx, fora) = resultado?;
        if let Some((tx, confirmado)) = tx {
            let entregue = inicio.elapsed().as_millis();
            for item in &lote.itens {
                log(&format!(
                    "{} (seq {}): {} {} (lote de {}), ack gravado em {confirmado} ms, entregue em {entregue} ms (tx {tx:?})",
                    item.solicitacao.pedido_id,
                    item.solicitacao.sequencia,
                    item.id_crlv,
                    if item.revoga {
                        "com a anterior revogada na mesma tx"
                    } else {
                        "sem revogar (anterior ja revogada)"
                    },
                    lote.itens.len(),
                ));
                fila.concluir(&item.solicitacao.pedido_id);
            }
        }
        for (s, erro) in fora {
            falhou(fila, &s, erro);
        }
        Ok(())
    }

    // le os eventos de [de, ate] e poe cada solicitacao na fila
    async fn ler(&self, de: u64, ate: u64, fila: &mut Fila) -> Result<(), String> {
        let topico = H256::from(keccak256(EVENTO.as_bytes()));
        let filtro = FilterBuilder::default()
            .address(vec![self.contrato])
            .topics(Some(vec![topico]), None, None, None)
            .from_block(BlockNumber::Number(de.into()))
            .to_block(BlockNumber::Number(ate.into()))
            .build();
        let logs = self
            .web3
            .eth()
            .logs(filtro)
            .await
            .map_err(|e| e.to_string())?;
        for l in logs {
            match decodificar(&l.data.0) {
                Ok(s) => {
                    log(&format!("{} (seq {}): na fila", s.pedido_id, s.sequencia));
                    fila.incluir(s, agora())
                }
                Err(e) => log(&format!(
                    "evento ilegivel no bloco {:?}: {e}",
                    l.block_number
                )),
            }
        }
        Ok(())
    }

    // tenta os pedidos cuja vez chegou: os pendentes no contrato vao em lotes de
    // ate `lote`; um lote que falha inteiro e tentado de novo pedido a pedido, e
    // cada falha reagenda so aquele pedido
    async fn tentar(&self, fila: &mut Fila) {
        let mut pendentes = Vec::new();
        for s in fila.prontas(agora()) {
            match self.situacao(&s.pedido_id).await {
                Ok(PENDENTE) => pendentes.push(s),
                Ok(CONFIRMADA) => match self.entregar_reservada(&s) {
                    Ok(()) => fila.concluir(&s.pedido_id),
                    Err(erro) => falhou(fila, &s, erro),
                },
                Ok(_) => {
                    log(&format!("{} ja atendido", s.pedido_id));
                    fila.concluir(&s.pedido_id);
                }
                Err(e) => falhou(fila, &s, Erro::Falha(e)),
            }
        }
        for lote in pendentes.chunks(self.lote) {
            let Err(erro) = self.atender_lote(lote, fila).await else {
                continue;
            };
            if lote.len() == 1 {
                falhou(fila, &lote[0], erro);
                continue;
            }
            log(&format!(
                "lote de {} sem emitir ({}); tenta pedido a pedido",
                lote.len(),
                erro.texto()
            ));
            // o lote pode ter falhado depois da transacao (na entrega): o pedido
            // ja CONFIRMADA fica na fila e o proximo ciclo so entrega
            for s in lote {
                if self.situacao(&s.pedido_id).await != Ok(PENDENTE) {
                    continue;
                }
                if let Err(erro) = self.atender_lote(std::slice::from_ref(s), fila).await {
                    falhou(fila, s, erro);
                }
            }
        }
    }

    // pedido ja confirmado no contrato: entrega a CRLV se ficou reservada (o
    // oraculo caiu depois da transacao)
    fn entregar_reservada(&self, s: &Solicitacao) -> Result<(), Erro> {
        let _trava = detran::travar().map_err(Erro::Falha)?;
        match oraculo::entregar_reservada(s)? {
            Some(id) => log(&format!(
                "{} (seq {}): {id} reservada entregue (pedido ja confirmado)",
                s.pedido_id, s.sequencia
            )),
            None => log(&format!("{} ja atendido", s.pedido_id)),
        }
        Ok(())
    }
}

// reagenda o pedido depois de uma falha; impedimento ou falha que se repete
// viram aviso ao Detran
fn falhou(fila: &mut Fila, s: &Solicitacao, erro: Erro) {
    let Some((tentativas, espera)) = fila.falhou(&s.pedido_id, agora()) else {
        return;
    };
    let aviso = matches!(erro, Erro::Impedimento(_)) || tentativas >= AVISO_TENTATIVAS;
    log(&format!(
        "{}{}: tentativa {tentativas} sem emitir ({}); tenta de novo em {espera}s",
        if aviso { "AVISO ao Detran: " } else { "" },
        s.pedido_id,
        erro.texto()
    ));
}

#[async_std::main]
async fn main() {
    if let Err(e) = rodar().await {
        log(&e);
        std::process::exit(1);
    }
}

async fn rodar() -> Result<(), String> {
    let rpc = env::var("INDY_RPC").unwrap_or_else(|_| "http://127.0.0.1:8645".to_string());
    let intervalo = Duration::from_millis(env_num("ORACULO_INTERVALO_MS", 250).max(1));
    let mut fila = Fila::nova(
        env_num("ORACULO_ESPERA_SEG", 3),
        env_num("ORACULO_ESPERA_MAX_SEG", 60),
    );
    let web3 = Web3::new(Http::new(&rpc).map_err(|e| e.to_string())?);
    let chain_id = web3
        .eth()
        .chain_id()
        .await
        .map_err(|e| format!("indy_besu em {rpc}: {e}"))?
        .as_u64();
    let chave = SecretKey::from_str(detran::chave_detran().trim_start_matches("0x"))
        .map_err(|e| e.to_string())?;
    let oraculo = Oraculo {
        sincronizar: Cell::new(true),
        intervalo,
        lote: (env_num("ORACULO_LOTE", 10) as usize).clamp(1, MAX_LOTE),
        web3,
        ledger: BesuLedger::new().await?,
        contrato: endereco_emissor()?,
        chave,
        chain_id,
    };
    log(&format!(
        "escutando o DetranEmissor {:?} em {rpc} a cada {} ms, lotes de ate {}",
        oraculo.contrato,
        intervalo.as_millis(),
        oraculo.lote
    ));

    // os blocos sempre avancam depois de lidos: a nova tentativa e por pedido
    let mut proximo = 0u64;
    loop {
        match oraculo.web3.eth().block_number().await {
            Ok(topo) => {
                let topo = topo.as_u64();
                while proximo <= topo {
                    let ate = topo.min(proximo + JANELA - 1);
                    match oraculo.ler(proximo, ate, &mut fila).await {
                        Ok(()) => proximo = ate + 1,
                        Err(e) => {
                            log(&format!("eventos nao lidos, tenta de novo: {e}"));
                            break;
                        }
                    }
                }
            }
            Err(e) => log(&format!("indy_besu fora do ar: {e}")),
        }
        oraculo.tentar(&mut fila).await;
        async_std::task::sleep(intervalo).await;
    }
}
