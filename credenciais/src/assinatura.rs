// Prova de controle do DID: o titular assina o nonce do pedido de prova com a
// chave da conta do did:ethr, como mensagem EIP-191; o
// verificador recupera a conta e compara com o did_titular revelado.

use secp256k1::{
    ecdsa::{RecoverableSignature, RecoveryId},
    Message, PublicKey, Secp256k1, SecretKey,
};
use sha3::{Digest, Keccak256};

pub fn keccak(bytes: &[u8]) -> [u8; 32] {
    Keccak256::digest(bytes).into()
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn de_hex(texto: &str) -> Result<Vec<u8>, String> {
    let texto = texto.strip_prefix("0x").unwrap_or(texto);
    if texto.len() % 2 != 0 {
        return Err("hex com tamanho impar".to_string());
    }
    (0..texto.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&texto[i..i + 2], 16).map_err(|e| e.to_string()))
        .collect()
}

// hash da mensagem EIP-191: "\x19Ethereum Signed Message:\n" + tamanho + mensagem
fn hash_mensagem(mensagem: &str) -> Message {
    let prefixo = format!("\x19Ethereum Signed Message:\n{}", mensagem.len());
    let hash = keccak(&[prefixo.as_bytes(), mensagem.as_bytes()].concat());
    Message::from_digest(hash)
}

// did:ethr da conta de uma chave publica
fn did_da_chave(chave: &PublicKey) -> String {
    let conta = &keccak(&chave.serialize_uncompressed()[1..])[12..];
    format!("did:ethr:0x{}", hex(conta))
}

// assinatura r || s || v (v = 27 ou 28), em hex com 0x
pub fn assinar(chave_privada: &str, mensagem: &str) -> Result<String, String> {
    let chave = SecretKey::from_slice(&de_hex(chave_privada)?).map_err(|e| e.to_string())?;
    let (recid, rs) = Secp256k1::new()
        .sign_ecdsa_recoverable(&hash_mensagem(mensagem), &chave)
        .serialize_compact();
    let v = 27 + recid.to_i32() as u8;
    Ok(format!("0x{}{:02x}", hex(&rs), v))
}

// did:ethr de quem assinou a mensagem
pub fn signatario(mensagem: &str, assinatura: &str) -> Result<String, String> {
    let bytes = de_hex(assinatura)?;
    if bytes.len() != 65 {
        return Err("assinatura precisa de 65 bytes (r, s, v)".to_string());
    }
    let v = bytes[64];
    let recid = RecoveryId::from_i32(i32::from(if v >= 27 { v - 27 } else { v }))
        .map_err(|e| e.to_string())?;
    let assinatura =
        RecoverableSignature::from_compact(&bytes[..64], recid).map_err(|e| e.to_string())?;
    let chave = Secp256k1::new()
        .recover_ecdsa(&hash_mensagem(mensagem), &assinatura)
        .map_err(|e| format!("assinatura invalida: {e}"))?;
    Ok(did_da_chave(&chave))
}
