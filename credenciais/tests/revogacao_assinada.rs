// Revogacao assinada pelo DID do Detran conferida pelo RevocationRegistry real
// da indy_besu, so com eth_call (nada e publicado nem gravado no detran.json):
// a assinatura e os parametros montados para o DetranEmissor tem de passar no
// createRevocationRegistryEntrySigned (uma entrada com varias CRLVs, como no
// lote do oraculo), e uma assinatura alterada nao.
//
// Precisa da rede no ar e dos artefatos do Detran:
//   cargo test --test revogacao_assinada -- --ignored

use detran_credenciais::{detran, ledger::BesuLedger};
use std::str::FromStr;
use web3::{
    ethabi::{self, ParamType, Token},
    transports::Http,
    types::{Address, Bytes, CallRequest},
    Web3,
};

const REGISTRO: &str = "0000000000000000000000000000000000002222";

fn chamada(r: &detran::RevogacaoAssinada) -> Vec<u8> {
    let tipos = [
        ParamType::Address,
        ParamType::Uint(8),
        ParamType::FixedBytes(32),
        ParamType::FixedBytes(32),
        ParamType::FixedBytes(32),
        ParamType::String,
        ParamType::Bytes,
    ];
    let mut dados = ethabi::short_signature("createRevocationRegistryEntrySigned", &tipos).to_vec();
    dados.extend(ethabi::encode(&[
        Token::Address(Address::from_str(r.identidade.trim_start_matches("0x")).unwrap()),
        Token::Uint(r.v.into()),
        Token::FixedBytes(r.r.clone()),
        Token::FixedBytes(r.s.clone()),
        Token::FixedBytes(r.id_registro.clone()),
        Token::String(r.emissor_id.clone()),
        Token::Bytes(r.entrada.clone()),
    ]));
    dados
}

#[async_std::test]
#[ignore]
async fn registro_aceita_a_revogacao_assinada() {
    let rpc = std::env::var("INDY_RPC").unwrap_or_else(|_| "http://127.0.0.1:8645".to_string());
    let web3 = Web3::new(Http::new(&rpc).unwrap());
    let ledger = BesuLedger::new().await.unwrap();
    // so leitura: revogacao_assinada nao grava os artefatos
    let artefatos = detran::carregar().unwrap();
    let art = artefatos.credencial("CRLV").unwrap();
    // lote de ate 3 CRLVs ativas numa entrada so
    let indices: Vec<u32> = art
        .emitidas
        .iter()
        .filter(|e| !e.revogada && !e.reservada)
        .map(|e| e.indice)
        .take(3)
        .collect();
    assert!(!indices.is_empty(), "nenhuma CRLV ativa para simular");

    let r = detran::revogacao_assinada(&ledger, &artefatos, "CRLV", &indices)
        .await
        .unwrap();
    let entrada: serde_json::Value = serde_json::from_slice(&r.entrada).unwrap();
    println!("CRLVs {indices:?}: {entrada}");
    assert_eq!(r.emissor_id, artefatos.did);
    assert_eq!(r.indices, indices);
    // posicoes na rede (indice - 1) de todas as CRLVs do lote
    let esperadas: Vec<u64> = indices.iter().map(|i| *i as u64 - 1).collect();
    let revogadas: Vec<u64> = entrada["revRegEntryData"]["revoked"]
        .as_array()
        .expect("entrada sem revoked")
        .iter()
        .map(|v| v.as_u64().unwrap())
        .collect();
    assert_eq!(revogadas, esperadas);

    // indice repetido no lote e recusado antes de assinar
    let repetido = [indices[0], indices[0]];
    assert!(
        detran::revogacao_assinada(&ledger, &artefatos, "CRLV", &repetido)
            .await
            .is_err()
    );

    // o Detran e ENDORSER, entao pode chamar o registro direto no eth_call
    let simular = |dados: Vec<u8>| CallRequest {
        from: Some(Address::from_str(artefatos.conta.trim_start_matches("0x")).unwrap()),
        to: Some(Address::from_str(REGISTRO).unwrap()),
        data: Some(Bytes(dados)),
        ..Default::default()
    };
    web3.eth()
        .call(simular(chamada(&r)), None)
        .await
        .expect("o registro recusou a revogacao assinada");

    let mut adulterada = r.clone();
    adulterada.entrada.push(b' ');
    assert!(
        web3.eth()
            .call(simular(chamada(&adulterada)), None)
            .await
            .is_err(),
        "o registro aceitou a entrada adulterada"
    );
}
