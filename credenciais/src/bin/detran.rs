// CLI do Detran na indy_besu.
// Uso:
//   detran artefatos                        publica DID, schemas CNH/CRLV, CredDefs e
//                                           registros de revogacao
//   detran resolver                         le cada artefato direto da indy_besu
//   detran emitir <CNH|CRLV> <carteira> atributo=valor...
//                                           CNH: categoria, validade (AAAAMMDD)
//                                           CRLV: placa, validade (AAAAMMDD)
//   detran emitidas                         credenciais emitidas e revogadas
//   detran revogar <CNH|CRLV> <indice>      revoga e publica o novo acumulador
//   detran pedido <vendedor|comprador> <placa>
//                                           pedido de prova do fluxo (JSON)
//   detran verificar <pedido.json> <prova.json>

use detran_credenciais::{carteira::Carteira, detran, ledger::BesuLedger, verifier::Verifier};
use serde_json::{json, Value};
use std::{collections::BTreeMap, process::exit};

const USO: &str =
    "uso: detran artefatos | resolver | emitir <CNH|CRLV> <carteira> atributo=valor... \
| emitidas | revogar <CNH|CRLV> <indice> | pedido <vendedor|comprador> <placa> \
| verificar <pedido.json> <prova.json>";

fn falha(msg: impl std::fmt::Display) -> ! {
    eprintln!("erro: {msg}");
    exit(1)
}

fn ler_json(path: &str) -> Value {
    let bz = std::fs::read(path).unwrap_or_else(|e| falha(format!("{path}: {e}")));
    serde_json::from_slice(&bz).unwrap_or_else(|e| falha(format!("{path}: {e}")))
}

fn imprimir(valor: &Value) {
    println!("{}", serde_json::to_string_pretty(valor).unwrap());
}

// artefatos salvos, desde que publicados na rede atual
async fn artefatos_da_rede(ledger: &BesuLedger) -> detran::ArtefatosDetran {
    let artefatos =
        detran::carregar().unwrap_or_else(|e| falha(format!("{e} (rode detran artefatos)")));
    if !detran::publicados(ledger, &artefatos)
        .await
        .unwrap_or_else(|e| falha(e))
    {
        falha("artefatos salvos nao estao nesta rede (rode detran artefatos)");
    }
    artefatos
}

#[async_std::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    if args.is_empty() {
        falha(USO);
    }
    let ledger = BesuLedger::new().await.unwrap_or_else(|e| falha(e));
    // comandos que gravam o detran.json ou carteiras: com a trava do servico e do oraculo
    let _trava = matches!(args[0], "artefatos" | "emitir" | "revogar")
        .then(|| detran::travar().unwrap_or_else(|e| falha(e)));

    match args.as_slice() {
        ["artefatos"] => {
            let artefatos = match detran::carregar() {
                Ok(salvos)
                    if detran::publicados(&ledger, &salvos)
                        .await
                        .unwrap_or_else(|e| falha(e)) =>
                {
                    println!(
                        "Artefatos do Detran ja publicados nesta rede ({})",
                        salvos.did
                    );
                    salvos
                }
                _ => {
                    println!("Publicando os artefatos do Detran...");
                    let novos = detran::publicar(&ledger).await.unwrap_or_else(|e| falha(e));
                    println!(
                        "Publicados; dados privados em {}",
                        detran::dados_dir().display()
                    );
                    novos
                }
            };
            let resumo = detran::conferir(&ledger, &artefatos)
                .await
                .unwrap_or_else(|e| falha(e));
            imprimir(&resumo);
        }
        ["resolver"] => {
            let artefatos = detran::carregar()
                .unwrap_or_else(|e| falha(format!("{e} (rode detran artefatos)")));
            let resumo = detran::conferir(&ledger, &artefatos)
                .await
                .unwrap_or_else(|e| {
                    falha(format!("{e} (dados de outra rede? rode detran artefatos)"))
                });
            imprimir(&resumo);
        }
        ["emitir", tipo, nome, atributos @ ..] => {
            let mut artefatos = artefatos_da_rede(&ledger).await;
            let mut carteira = Carteira::carregar(nome).unwrap_or_else(|e| falha(e));
            let mut valores = BTreeMap::new();
            for a in atributos {
                let (k, v) = a
                    .split_once('=')
                    .unwrap_or_else(|| falha(format!("{a}: use atributo=valor")));
                valores.insert(k.to_string(), v.to_string());
            }
            let indice = detran::emitir(&mut artefatos, tipo, &mut carteira, &valores)
                .unwrap_or_else(|e| falha(e));
            println!(
                "{tipo} {indice} emitida para {} ({})",
                carteira.nome, carteira.did
            );
        }
        ["emitidas"] => {
            let artefatos = artefatos_da_rede(&ledger).await;
            let lista: Vec<Value> = artefatos
                .credenciais
                .iter()
                .map(|c| json!({"tipo": c.nome, "emitidas": c.emitidas}))
                .collect();
            imprimir(&json!(lista));
        }
        ["revogar", tipo, indice] => {
            let mut artefatos = artefatos_da_rede(&ledger).await;
            let indice = indice
                .parse()
                .unwrap_or_else(|_| falha(format!("indice invalido: {indice}")));
            detran::revogar(&ledger, &mut artefatos, tipo, indice)
                .await
                .unwrap_or_else(|e| falha(e));
            println!("{tipo} {indice} revogada; novo acumulador publicado");
        }
        ["pedido", "vendedor", placa] => {
            let artefatos = artefatos_da_rede(&ledger).await;
            imprimir(&detran::pedido_vendedor(&artefatos, placa).unwrap_or_else(|e| falha(e)));
        }
        ["pedido", "comprador", placa] => {
            let artefatos = artefatos_da_rede(&ledger).await;
            imprimir(&detran::pedido_comprador(&artefatos, placa).unwrap_or_else(|e| falha(e)));
        }
        ["verificar", pedido, prova] => {
            let pedido = serde_json::from_value(ler_json(pedido))
                .unwrap_or_else(|e| falha(format!("pedido: {e}")));
            let prova = serde_json::from_value(ler_json(prova))
                .unwrap_or_else(|e| falha(format!("prova: {e}")));
            let veredito = Verifier::verificar(&ledger, &pedido, &prova)
                .await
                .unwrap_or_else(|e| falha(e));
            imprimir(&json!(veredito));
            if !veredito.valida {
                exit(2);
            }
        }
        _ => falha(USO),
    }
}
