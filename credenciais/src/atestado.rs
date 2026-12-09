// Veredito assinado pelo servico (atestado). O cliente pede a verificacao antes
// de enviar a transacao e leva o atestado ao cc_transferencia, que confere a
// assinatura Ed25519 com a chave publica da Config, sem chamar o servico no
// endosso. A assinatura cobre o rotulo VERSAO e os bytes exatos de `dados`
// (texto JSON): quem confere usa os bytes recebidos, sem reserializar.
// So veredito aceito vira atestado; o uso unico do nonce fica no ledger.

use crate::{
    assinatura::{de_hex, hex},
    detran::dados_dir,
};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use serde_json::{json, Value};
use std::{
    fs::{self, OpenOptions},
    io::{ErrorKind, Write},
    os::unix::fs::OpenOptionsExt,
    path::PathBuf,
};

pub const VERSAO: &str = "detran-veredito-v1";
// validade do atestado; o chaincode compara com o timestamp da transacao
pub const VALIDADE_SEG: u64 = 120;

fn arquivo_chave() -> PathBuf {
    dados_dir().join("servico-veredito.key")
}

// chave do servico em dados/ (hex), gerada na primeira vez e legivel so pelo dono
pub fn carregar_chave() -> Result<SigningKey, String> {
    let arquivo = arquivo_chave();
    let erro = |e: std::io::Error| format!("{}: {e}", arquivo.display());
    match fs::read_to_string(&arquivo) {
        Ok(texto) => chave_de_hex(texto.trim()).map_err(|e| format!("{}: {e}", arquivo.display())),
        Err(e) if e.kind() == ErrorKind::NotFound => {
            fs::create_dir_all(dados_dir()).map_err(erro)?;
            let chave = SigningKey::generate(&mut rand::rngs::OsRng);
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&arquivo)
            {
                Ok(mut f) => {
                    f.write_all(hex(&chave.to_bytes()).as_bytes())
                        .map_err(erro)?;
                    Ok(chave)
                }
                // outro processo criou ao mesmo tempo: vale a dele
                Err(e) if e.kind() == ErrorKind::AlreadyExists => carregar_chave(),
                Err(e) => Err(erro(e)),
            }
        }
        Err(e) => Err(erro(e)),
    }
}

fn chave_de_hex(texto: &str) -> Result<SigningKey, String> {
    let bytes: [u8; 32] = de_hex(texto)?
        .try_into()
        .map_err(|_| "chave ed25519 precisa de 32 bytes".to_string())?;
    Ok(SigningKey::from_bytes(&bytes))
}

pub fn chave_publica(chave: &SigningKey) -> String {
    hex(chave.verifying_key().as_bytes())
}

// o que e assinado: rotulo e dados, separados por quebra de linha
fn mensagem(dados: &str) -> Vec<u8> {
    format!("{VERSAO}\n{dados}").into_bytes()
}

// atestado do veredito aceito (resposta do /verificar) para o papel e a placa
// do pedido guardado no servico, valido por VALIDADE_SEG a partir de agora
pub fn atestar(
    chave: &SigningKey,
    papel: &str,
    placa: &str,
    nonce: &str,
    resposta: &Value,
    agora: u64,
) -> Value {
    let dados = json!({
        "versao": VERSAO,
        "papel": papel,
        "placa": placa,
        "nonce": nonce,
        "titular": resposta["titular"],
        "revelados": resposta["revelados"],
        "credDefs": resposta["credDefs"],
        "hashDocumento": resposta["hashDocumento"],
        "emitidoEm": agora,
        "expiraEm": agora + VALIDADE_SEG,
    })
    .to_string();
    let assinatura = chave.sign(&mensagem(&dados));
    json!({"dados": dados, "assinatura": hex(&assinatura.to_bytes())})
}

// confere a assinatura de um atestado (usado nos testes; o chaincode faz o mesmo em Go)
pub fn conferir(chave_publica: &str, atestado: &Value) -> Result<Value, String> {
    let chave: [u8; 32] = de_hex(chave_publica)?
        .try_into()
        .map_err(|_| "chave publica precisa de 32 bytes".to_string())?;
    let chave = VerifyingKey::from_bytes(&chave).map_err(|e| e.to_string())?;
    let dados = atestado["dados"].as_str().ok_or("atestado sem dados")?;
    let assinatura: [u8; 64] = de_hex(atestado["assinatura"].as_str().unwrap_or_default())?
        .try_into()
        .map_err(|_| "assinatura precisa de 64 bytes".to_string())?;
    chave
        .verify(&mensagem(dados), &Signature::from_bytes(&assinatura))
        .map_err(|_| "assinatura do atestado invalida".to_string())?;
    serde_json::from_str(dados).map_err(|e| e.to_string())
}
