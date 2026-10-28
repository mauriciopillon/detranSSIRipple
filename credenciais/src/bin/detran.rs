// CLI do Detran na indy_besu.
// Uso:
//   detran artefatos   publica DID, schemas CNH/CRLV, CredDefs e registros de
//                      revogacao 
//   detran resolver    le cada artefato direto dos registros da indy_besu

use detran_credenciais::{detran, ledger::BesuLedger};
use std::process::exit;

fn falha(msg: impl std::fmt::Display) -> ! {
    eprintln!("erro: {msg}");
    exit(1)
}

#[async_std::main]
async fn main() {
    let comando = std::env::args().nth(1).unwrap_or_default();
    if comando != "artefatos" && comando != "resolver" {
        falha("uso: detran artefatos | detran resolver");
    }
    let ledger = BesuLedger::new().await.unwrap_or_else(|e| falha(e));

    let artefatos = match (comando.as_str(), detran::carregar()) {
        ("artefatos", Ok(salvos)) if detran::publicados(&ledger, &salvos).await => {
            println!("Artefatos do Detran ja publicados nesta rede ({})", salvos.did);
            salvos
        }
        ("artefatos", _) => {
            println!("Publicando os artefatos do Detran...");
            let novos = detran::publicar(&ledger).await.unwrap_or_else(|e| falha(e));
            println!(
                "Publicados; dados privados em {}",
                detran::dados_dir().display()
            );
            novos
        }
        (_, Ok(salvos)) => salvos,
        (_, Err(e)) => falha(format!("{e} (rode detran artefatos)")),
    };

    let resumo = detran::conferir(&ledger, &artefatos)
        .await
        .unwrap_or_else(|e| falha(format!("{e} (dados de outra rede? rode detran artefatos)")));
    println!("{}", serde_json::to_string_pretty(&resumo).unwrap());
}
