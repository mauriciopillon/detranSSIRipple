// DIDs did:ethr na indy_besu.
// Uso:
//   did novo              gera uma conta e mostra a chave privada e o did:ethr
//   did resolver <did>    resolve o documento do DID na indy_besu

use detran_credenciais::{ledger::BesuLedger, wallet::BesuWallet};
use indy_besu_vdr::DID;
use rand::RngCore;
use std::process::exit;

fn falha(msg: impl std::fmt::Display) -> ! {
    eprintln!("erro: {msg}");
    exit(1)
}

#[async_std::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["novo"] => {
            // todo did:ethr ja existe: o documento padrao tem a propria conta
            let mut chave = [0u8; 32];
            rand::rngs::OsRng.fill_bytes(&mut chave);
            let chave: String = chave.iter().map(|b| format!("{b:02x}")).collect();
            let wallet = BesuWallet::new(Some(&chave));
            println!("chave privada: 0x{chave}");
            println!("conta:         {}", wallet.account.as_ref());
            println!(
                "did:           {}",
                DID::build("ethr", None, wallet.account.as_ref()).as_ref()
            );
        }
        ["resolver", did] => {
            let ledger = BesuLedger::new().await.unwrap_or_else(|e| falha(e));
            let doc = ledger.resolve_did(did).await.unwrap_or_else(|e| falha(e));
            println!("{}", serde_json::to_string_pretty(&doc).unwrap());
        }
        _ => falha("uso: did novo | did resolver <did>"),
    }
}
