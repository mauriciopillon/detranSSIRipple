// Oraculo emissor do Detran: escuta o EmissaoSolicitada do DetranEmissor na
// indy_besu, revoga a CRLV anterior, emite a nova na carteira do comprador e
// grava o ack no contrato (confirmarEmissao), que o relayer leva ao Fabric. Se
// a solicitacao nao puder ser atendida, grava a recusa (recusarEmissao).
//
//   INDY_RPC              no da indy_besu (padrao http://127.0.0.1:8645)
//   DETRAN_EMISSOR        endereco do DetranEmissor (padrao: deployments da indy_besu)
//   DETRAN_PRIVATE_KEY    conta do emissor (padrao: conta de desenvolvimento do Detran)
//   ORACULO_INTERVALO_SEG intervalo entre as leituras de eventos (padrao 3)
//
// So atende pedido PENDENTE no contrato; ao subir, le os eventos desde o bloco 0
// e pula os ja atendidos. A emissao e idempotente (oraculo::atender), entao
// cair no meio de um pedido e subir de novo nao emite duas vezes.

use detran_credenciais::{
    detran,
    ledger::BesuLedger,
    oraculo::{self, Erro, Solicitacao},
};
use std::{env, fs, path::PathBuf, str::FromStr, time::Duration};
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

fn deployments() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../indy-besu/deployments/indy_besu.json")
}

fn endereco_emissor() -> Result<Address, String> {
    let texto = match env::var("DETRAN_EMISSOR") {
        Ok(e) => e,
        Err(_) => {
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
    async fn enviar(&self, funcao: &str, a: &str, b: &str) -> Result<H256, String> {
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

    // Err so em falha passageira: o bloco e lido de novo no proximo ciclo
    async fn processar(&self, s: &Solicitacao) -> Result<(), String> {
        let situacao = self.situacao(&s.pedido_id).await?;
        if situacao != PENDENTE {
            log(&format!(
                "{} ja atendido (situacao {situacao})",
                s.pedido_id
            ));
            return Ok(());
        }
        log(&format!(
            "{}: placa {}, revoga {} e emite ao comprador {}",
            s.pedido_id, s.placa, s.crlv_anterior, s.did_comprador
        ));
        match oraculo::atender(&self.ledger, s).await {
            Ok(id) => {
                let tx = self.enviar("confirmarEmissao", &s.pedido_id, &id).await?;
                log(&format!(
                    "{}: {id} emitida, ack gravado (tx {tx:?})",
                    s.pedido_id
                ));
            }
            Err(Erro::Recusa(motivo)) => {
                let motivo = oraculo::motivo_seguro(&motivo);
                let tx = self.enviar("recusarEmissao", &s.pedido_id, &motivo).await?;
                log(&format!(
                    "{}: recusado ({motivo}), ack gravado (tx {tx:?})",
                    s.pedido_id
                ));
            }
            Err(Erro::Falha(e)) => return Err(format!("{}: {e}", s.pedido_id)),
        }
        Ok(())
    }

    // le os eventos de [de, ate] e atende cada solicitacao
    async fn ciclo(&self, de: u64, ate: u64) -> Result<(), String> {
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
                Ok(s) => self.processar(&s).await?,
                Err(e) => log(&format!(
                    "evento ilegivel no bloco {:?}: {e}",
                    l.block_number
                )),
            }
        }
        Ok(())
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
    let intervalo = env::var("ORACULO_INTERVALO_SEG")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(3);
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

    let mut proximo = 0u64;
    loop {
        match oraculo.web3.eth().block_number().await {
            Ok(topo) => {
                let topo = topo.as_u64();
                if topo >= proximo {
                    match oraculo.ciclo(proximo, topo).await {
                        Ok(()) => proximo = topo + 1,
                        Err(e) => log(&format!("falha, tenta de novo: {e}")),
                    }
                }
            }
            Err(e) => log(&format!("indy_besu fora do ar: {e}")),
        }
        async_std::task::sleep(Duration::from_secs(intervalo)).await;
    }
}
