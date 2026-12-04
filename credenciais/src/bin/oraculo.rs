// Oraculo emissor do Detran: escuta o EmissaoSolicitada do DetranEmissor na
// indy_besu, revoga a CRLV anterior, emite a nova na carteira do comprador e
// grava o ack no contrato (confirmarEmissao), que o relayer leva ao Fabric.
// O pagamento ja foi feito: nenhum pedido e recusado. Cada pedido tenta ate
// emitir, com espera crescente, sem segurar os outros; o que depende do Detran
// e a falha que se repete viram AVISO no log.
//
//   INDY_RPC               no da indy_besu (padrao http://127.0.0.1:8645)
//   DETRAN_EMISSOR         endereco do DetranEmissor (padrao: deployments da indy_besu)
//   INDY_DEPLOYMENTS       arquivo de deployments da indy_besu (padrao indy-besu/deployments/indy_besu.json)
//   ORACULO_INTERVALO_SEG  intervalo entre as leituras e espera da 1a nova tentativa (padrao 3)
//   ORACULO_ESPERA_MAX_SEG espera maxima entre tentativas do mesmo pedido (padrao 60)
//
// So atende pedido PENDENTE no contrato; ao subir, le os eventos desde o bloco 0
// e pula os ja atendidos. A emissao e idempotente (oraculo::atender), entao
// tentar de novo ou cair no meio de um pedido nao emite duas vezes.

use detran_credenciais::{
    detran,
    ledger::BesuLedger,
    oraculo::{self, Erro, Fila, Solicitacao, AVISO_TENTATIVAS},
};
use std::{
    env, fs,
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
const GAS: u64 = 3_000_000;
// o Besu limita o intervalo do eth_getLogs (padrao 5000 blocos): le em janelas
const JANELA: u64 = 1000;
const EVENTO: &str = "EmissaoSolicitada(bytes32,string,string,string,string,string,string,uint64)";

struct Oraculo {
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

fn env_seg(nome: &str, padrao: u64) -> u64 {
    env::var(nome)
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(padrao)
}

fn deployments() -> PathBuf {
    env::var("INDY_DEPLOYMENTS").map(PathBuf::from).unwrap_or_else(|_| {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../indy-besu/deployments/indy_besu.json")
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

    // transacao legada com gas 0 (a indy_besu nao cobra e a conta nao tem saldo)
    async fn enviar(&self, funcao: &str, a: &str, b: &str) -> Result<H256, Erro> {
        self.enviar_tx(funcao, a, b).await.map_err(Erro::Falha)
    }

    async fn enviar_tx(&self, funcao: &str, a: &str, b: &str) -> Result<H256, String> {
        let dados = chamada(
            funcao,
            &[ParamType::String, ParamType::String],
            &[Token::String(a.to_string()), Token::String(b.to_string())],
        );
        let tx = TransactionParameters {
            to: Some(self.contrato),
            gas: U256::from(GAS),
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
        for _ in 0..60 {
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
            async_std::task::sleep(Duration::from_secs(1)).await;
        }
        Err(format!("{funcao} sem recibo (tx {hash:?})"))
    }

    // uma tentativa do pedido: Ok(true) atendido agora, Ok(false) ja atendido
    // no contrato, Err para tentar de novo
    async fn atender(&self, s: &Solicitacao) -> Result<bool, Erro> {
        let situacao = self.situacao(&s.pedido_id).await.map_err(Erro::Falha)?;
        if situacao != PENDENTE {
            return Ok(false);
        }
        // seq e duracao para separar o tempo do emissor na latencia da emissao
        let inicio = Instant::now();
        let id = oraculo::atender(&self.ledger, s).await?;
        let tx = self.enviar("confirmarEmissao", &s.pedido_id, &id).await?;
        log(&format!(
            "{} (seq {}): {id} emitida, ack gravado em {} ms (tx {tx:?})",
            s.pedido_id,
            s.sequencia,
            inicio.elapsed().as_millis()
        ));
        Ok(true)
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

    // tenta os pedidos cuja vez chegou; cada falha reagenda so aquele pedido
    async fn tentar(&self, fila: &mut Fila) {
        for s in fila.prontas(agora()) {
            match self.atender(&s).await {
                Ok(atendido) => {
                    if !atendido {
                        log(&format!("{} ja atendido", s.pedido_id));
                    }
                    fila.concluir(&s.pedido_id);
                }
                Err(erro) => {
                    let Some((tentativas, espera)) = fila.falhou(&s.pedido_id, agora()) else {
                        continue;
                    };
                    let aviso = matches!(erro, Erro::Impedimento(_))
                        || tentativas >= AVISO_TENTATIVAS;
                    log(&format!(
                        "{}{}: tentativa {tentativas} sem emitir ({}); tenta de novo em {espera}s",
                        if aviso { "AVISO ao Detran: " } else { "" },
                        s.pedido_id,
                        erro.texto()
                    ));
                }
            }
        }
    }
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
    let intervalo = env_seg("ORACULO_INTERVALO_SEG", 3);
    let mut fila = Fila::nova(intervalo, env_seg("ORACULO_ESPERA_MAX_SEG", 60));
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
        web3,
        ledger: BesuLedger::new().await?,
        contrato: endereco_emissor()?,
        chave,
        chain_id,
    };
    log(&format!(
        "escutando o DetranEmissor {:?} em {rpc}",
        oraculo.contrato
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
        async_std::task::sleep(Duration::from_secs(intervalo)).await;
    }
}
