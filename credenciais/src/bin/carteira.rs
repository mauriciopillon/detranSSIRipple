// Carteiras de teste (titulares das credenciais do Detran).
// Uso:
//   carteira nova <nome>                          DID novo, link secret e carteira vazia
//   carteira mostrar <nome>                       DID e credenciais guardadas
//   carteira provar <nome> <pedido.json> <prova.json>
//                                                 prova para o pedido de prova

use detran_credenciais::{carteira::Carteira, ledger::BesuLedger};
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
        ["nova", nome] => {
            let carteira = Carteira::nova(nome).unwrap_or_else(|e| falha(e));
            println!("carteira {} criada: {}", carteira.nome, carteira.did);
        }
        ["mostrar", nome] => {
            let carteira = Carteira::carregar(nome).unwrap_or_else(|e| falha(e));
            println!(
                "{}",
                serde_json::to_string_pretty(&carteira.resumo()).unwrap()
            );
        }
        ["provar", nome, pedido, saida] => {
            let carteira = Carteira::carregar(nome).unwrap_or_else(|e| falha(e));
            let bz = std::fs::read(pedido).unwrap_or_else(|e| falha(format!("{pedido}: {e}")));
            let pedido =
                serde_json::from_slice(&bz).unwrap_or_else(|e| falha(format!("pedido: {e}")));
            let ledger = BesuLedger::new().await.unwrap_or_else(|e| falha(e));
            let (prova, usadas) = carteira
                .provar(&ledger, &pedido)
                .await
                .unwrap_or_else(|e| falha(e));
            std::fs::write(saida, serde_json::to_vec_pretty(&prova).unwrap())
                .unwrap_or_else(|e| falha(format!("{saida}: {e}")));
            let usadas: Vec<String> = usadas
                .iter()
                .map(|u| format!("{} {}", u.tipo, u.indice))
                .collect();
            println!(
                "prova de {} gravada em {saida} (usa {})",
                carteira.nome,
                usadas.join(", ")
            );
        }
        _ => falha(
            "uso: carteira nova <nome> | mostrar <nome> | provar <nome> <pedido.json> <prova.json>",
        ),
    }
}