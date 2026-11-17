// Pagamento na XRPLEVM pela carteira: a conta e o endereco do did:ethr (a chave
// secp256k1 do DID e a mesma de uma conta EVM). A carteira assina a transacao
// (transferencia direta ao vendedor) e entrega a VP do pagamento, no formato do
// create_vp.py, para o Detran enviar pelo cc_transferencia. O data leva o
// id_pedido (32 bytes): a XRPLEVM confere que a assinatura cobre o pedido.

use serde_json::{json, Value};
use std::str::FromStr;
use web3::{
    signing::{Key, SecretKeyRef},
    transports::Http,
    types::{Address, BlockNumber, Bytes, TransactionParameters, U256},
    Web3,
};

// gas de uma transferencia com 32 bytes de data (21000 + 32 * 16), com folga
pub const GAS: u64 = 60_000;

// conta EVM do did:ethr (did:ethr:0x<endereco>)
pub fn conta_do_did(did: &str) -> Result<String, String> {
    let conta = did
        .strip_prefix("did:ethr:")
        .and_then(|resto| resto.rsplit(':').next())
        .filter(|c| c.len() == 42 && c.starts_with("0x"))
        .ok_or_else(|| format!("{did} nao e um did:ethr com endereco"))?;
    Address::from_str(&conta[2..]).map_err(|e| format!("{did}: {e}"))?;
    Ok(conta.to_lowercase())
}

// id do pagamento: bytes32 em hex minusculo, nao nulo (o idPagamento do pedido)
fn bytes_id(id: &str) -> Result<Vec<u8>, String> {
    let hex = id
        .strip_prefix("0x")
        .filter(|h| h.len() == 64 && *h == h.to_lowercase())
        .ok_or_else(|| format!("idPagamento {id:?} deve ser bytes32 em hex minusculo"))?;
    let bytes: Vec<u8> = (0..64)
        .step_by(2)
        .map(|i| u8::from_str_radix(&hex[i..i + 2], 16))
        .collect::<Result<_, _>>()
        .map_err(|e| format!("idPagamento: {e}"))?;
    if bytes.iter().all(|b| *b == 0) {
        return Err("idPagamento nulo".to_string());
    }
    Ok(bytes)
}

// VP do pagamento como a do create_vp.py
pub fn vp(id: &str, raw: &[u8]) -> Value {
    json!({
        "@context": ["https://www.w3.org/ns/credentials/v2"],
        "type": ["VerifiablePresentation"],
        "payment": {"id_pedido": id, "raw_transaction": format!("0x{}", crate::assinatura::hex(raw))},
    })
}

pub struct Pagamento {
    pub vp: Value,
    pub hash: String,
    pub conta: String,
}

// Transacao legada EIP-155 da carteira (chave do DID) para o destino, com o
// valor em axrp. Sem nonce, gas_price ou chain_id, le do RPC (nonce pendente).
pub async fn assinar(
    rpc: &str,
    chave: &str,
    id: &str,
    destino: &str,
    valor: &str,
    nonce: Option<U256>,
) -> Result<Pagamento, String> {
    let dados = bytes_id(id)?;
    let destino = Address::from_str(destino.strip_prefix("0x").unwrap_or(destino))
        .map_err(|e| format!("destino {destino:?}: {e}"))?;
    let valor = U256::from_dec_str(valor).map_err(|e| format!("valor {valor:?}: {e:?}"))?;
    if valor.is_zero() {
        return Err("valor deve ser maior que zero".to_string());
    }
    let chave = web3::signing::SecretKey::from_str(chave.strip_prefix("0x").unwrap_or(chave))
        .map_err(|e| format!("chave da carteira: {e}"))?;
    let conta = SecretKeyRef::new(&chave).address();

    let web3 = Web3::new(Http::new(rpc).map_err(|e| e.to_string())?);
    let nonce = match nonce {
        Some(n) => n,
        None => web3
            .eth()
            .transaction_count(conta, Some(BlockNumber::Pending))
            .await
            .map_err(|e| format!("nonce na XRPLEVM ({rpc}): {e}"))?,
    };
    let tx = TransactionParameters {
        nonce: Some(nonce),
        to: Some(destino),
        value: valor,
        gas: U256::from(GAS),
        data: Bytes(dados),
        ..Default::default()
    };
    let assinada = web3
        .accounts()
        .sign_transaction(tx, &chave)
        .await
        .map_err(|e| format!("assinatura do pagamento ({rpc}): {e}"))?;
    Ok(Pagamento {
        vp: vp(id, &assinada.raw_transaction.0),
        hash: format!("{:?}", assinada.transaction_hash),
        conta: format!("{conta:?}"),
    })
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn conta_do_did_ethr() {
        assert_eq!(
            conta_do_did("did:ethr:0xF17f52151EbEF6C7334FAD080c5704D77216b732").unwrap(),
            "0xf17f52151ebef6c7334fad080c5704d77216b732"
        );
        assert!(conta_do_did("did:ethr:0xa1").is_err());
        assert!(conta_do_did("did:indy:0xf17f52151ebef6c7334fad080c5704d77216b732").is_err());
    }

    #[test]
    fn id_do_pagamento() {
        let id = "0x97e5b461ba59ca9318b3b390ca981125c4b49ceb87c32d2c62c795af9366fddb";
        assert_eq!(bytes_id(id).unwrap().len(), 32);
        assert!(bytes_id(&id.to_uppercase().replace("0X", "0x")).is_err());
        assert!(bytes_id("0x1234").is_err());
        assert!(bytes_id(&format!("0x{}", "0".repeat(64))).is_err());
    }

    #[test]
    fn vp_como_a_do_create_vp() {
        let vp = vp("0xab", &[0x02, 0xf8]);
        assert_eq!(vp["type"][0], "VerifiablePresentation");
        assert_eq!(vp["payment"]["id_pedido"], "0xab");
        assert_eq!(vp["payment"]["raw_transaction"], "0x02f8");
    }
}
