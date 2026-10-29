// Servico AnonCreds do Detran em HTTP (JSON)
// Endereco em :8080
//
//   GET  /saude
//   GET  /artefatos                   artefatos do Detran lidos da indy_besu
//   POST /artefatos                   publica (se a rede ainda nao tiver)
//   GET  /carteiras                   carteiras de teste e suas credenciais
//   POST /carteiras  {nome}
//   GET  /emitidas
//   POST /emitir     {tipo, carteira, valores}
//   POST /revogar    {tipo, indice}
//   POST /pedidos    {papel: vendedor|comprador, placa?}   -> {id, pedido}
//   POST /provar     {carteira, pedido}  carteira de teste: prova + assinatura do nonce
//   POST /verificar  {pedido: id, prova, assinatura}        pedido de uso unico
//   GET  /dids/<did>                  documento do DID e o hash dele
//
// As carteiras de teste ficam no servico so na poc: numa carteira real, a
// prova e a assinatura sairiam do dispositivo do titular.

use detran_credenciais::{
    carteira::{agora, Carteira},
    detran::{self, id_credencial, ArtefatosDetran},
    ledger::BesuLedger,
    verifier::Verifier,
};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use tiny_http::{Header, Method, Request, Response, Server, StatusCode};

// validade de um pedido de prova ainda nao verificado
const VALIDADE_PEDIDO_SEG: u64 = 600;

struct Servico {
    ledger: BesuLedger,
    // pedidos emitidos e ainda nao verificados: nonce -> (pedido, criado em)
    pedidos: HashMap<String, (Value, u64)>,
}

type Resposta = Result<(u16, Value), String>;

fn campo<'a>(corpo: &'a Value, nome: &str) -> Result<&'a str, String> {
    corpo
        .get(nome)
        .and_then(Value::as_str)
        .filter(|v| !v.is_empty())
        .ok_or_else(|| format!("campo {nome} obrigatorio"))
}

impl Servico {
    async fn artefatos(&self) -> Result<ArtefatosDetran, String> {
        let artefatos = detran::carregar()
            .map_err(|_| "artefatos do Detran ainda nao publicados".to_string())?;
        if !detran::publicados(&self.ledger, &artefatos).await {
            return Err("artefatos salvos nao estao nesta rede (POST /artefatos)".to_string());
        }
        Ok(artefatos)
    }

    async fn tratar(&mut self, metodo: &Method, caminho: &str, corpo: &Value) -> Resposta {
        match (metodo, caminho) {
            (Method::Get, "/saude") => Ok((200, json!({"ok": true}))),
            (Method::Get, "/artefatos") => {
                let artefatos = self.artefatos().await?;
                Ok((200, detran::conferir(&self.ledger, &artefatos).await?))
            }
            (Method::Post, "/artefatos") => {
                let artefatos = match self.artefatos().await {
                    Ok(salvos) => salvos,
                    Err(_) => detran::publicar(&self.ledger).await?,
                };
                Ok((200, detran::conferir(&self.ledger, &artefatos).await?))
            }
            (Method::Get, "/carteiras") => {
                let lista: Vec<Value> = Carteira::listar()?.iter().map(Carteira::resumo).collect();
                Ok((200, json!(lista)))
            }
            (Method::Post, "/carteiras") => {
                let carteira = Carteira::nova(campo(corpo, "nome")?)?;
                Ok((201, carteira.resumo()))
            }
            (Method::Get, "/emitidas") => {
                let artefatos = self.artefatos().await?;
                let lista: Vec<Value> = artefatos
                    .credenciais
                    .iter()
                    .flat_map(|c| {
                        c.emitidas.iter().map(|e| {
                            json!({
                                "id": id_credencial(&c.nome, e.indice),
                                "tipo": c.nome,
                                "indice": e.indice,
                                "carteira": e.carteira,
                                "valores": e.valores,
                                "revogada": e.revogada,
                            })
                        })
                    })
                    .collect();
                Ok((200, json!(lista)))
            }
            (Method::Post, "/emitir") => {
                let mut artefatos = self.artefatos().await?;
                let tipo = campo(corpo, "tipo")?;
                let mut carteira = Carteira::carregar(campo(corpo, "carteira")?)?;
                let valores: BTreeMap<String, String> = corpo
                    .get("valores")
                    .and_then(Value::as_object)
                    .ok_or("campo valores obrigatorio")?
                    .iter()
                    .map(|(k, v)| {
                        (
                            k.clone(),
                            v.as_str()
                                .map(str::to_string)
                                .unwrap_or_else(|| v.to_string()),
                        )
                    })
                    .collect();
                let indice = detran::emitir(&mut artefatos, tipo, &mut carteira, &valores)?;
                Ok((
                    201,
                    json!({"id": id_credencial(tipo, indice), "tipo": tipo, "indice": indice, "titular": carteira.did}),
                ))
            }
            (Method::Post, "/revogar") => {
                let mut artefatos = self.artefatos().await?;
                let tipo = campo(corpo, "tipo")?;
                let indice = corpo
                    .get("indice")
                    .and_then(Value::as_u64)
                    .ok_or("campo indice obrigatorio")? as u32;
                detran::revogar(&self.ledger, &mut artefatos, tipo, indice).await?;
                Ok((
                    200,
                    json!({"id": id_credencial(tipo, indice), "revogada": true}),
                ))
            }
            (Method::Post, "/pedidos") => {
                let artefatos = self.artefatos().await?;
                let pedido = match campo(corpo, "papel")? {
                    "vendedor" => detran::pedido_vendedor(&artefatos, campo(corpo, "placa")?)?,
                    "comprador" => detran::pedido_comprador(&artefatos)?,
                    outro => {
                        return Err(format!(
                            "papel {outro} desconhecido (vendedor ou comprador)"
                        ))
                    }
                };
                let id = pedido["nonce"].as_str().unwrap_or_default().to_string();
                let agora = agora();
                self.pedidos
                    .retain(|_, (_, criado)| agora - *criado < VALIDADE_PEDIDO_SEG);
                self.pedidos.insert(id.clone(), (pedido.clone(), agora));
                Ok((201, json!({"id": id, "pedido": pedido})))
            }
            (Method::Post, "/provar") => {
                let carteira = Carteira::carregar(campo(corpo, "carteira")?)?;
                let pedido = corpo.get("pedido").ok_or("campo pedido obrigatorio")?;
                let nonce = campo(pedido, "nonce")?;
                let (prova, usadas) = carteira.provar(&self.ledger, pedido).await?;
                Ok((
                    200,
                    json!({"prova": prova, "assinatura": carteira.assinar(nonce)?, "usadas": usadas}),
                ))
            }
            (Method::Post, "/verificar") => {
                let id = campo(corpo, "pedido")?;
                // o pedido so vale uma vez, aceito ou nao
                let (pedido, criado) = self
                    .pedidos
                    .remove(id)
                    .ok_or_else(|| format!("pedido {id} desconhecido ou ja usado"))?;
                if agora() - criado >= VALIDADE_PEDIDO_SEG {
                    return Err(format!("pedido {id} expirado"));
                }
                let artefatos = self.artefatos().await?;
                let request = serde_json::from_value(pedido).map_err(|e| e.to_string())?;
                let prova = serde_json::from_value(corpo.get("prova").cloned().unwrap_or_default())
                    .map_err(|e| format!("prova: {e}"))?;
                let veredito = Verifier::verificar_detran(
                    &self.ledger,
                    &request,
                    &prova,
                    campo(corpo, "assinatura")?,
                    &artefatos.did,
                )
                .await?;
                let mut resposta = json!(veredito);
                if let Some(titular) = &veredito.titular {
                    resposta["hashDocumento"] =
                        json!(detran::hash_documento(&self.ledger, titular).await?);
                }
                Ok((200, resposta))
            }
            (Method::Get, caminho) if caminho.starts_with("/dids/") => {
                let did = &caminho["/dids/".len()..];
                let resolvido = self.ledger.resolve_did(did).await?;
                if resolvido.did_document.is_none() {
                    return Ok((
                        404,
                        json!({"erro": format!("DID {did} nao resolvido"), "resolucao": resolvido}),
                    ));
                }
                let hash = detran::hash_documento(&self.ledger, did).await?;
                Ok((
                    200,
                    json!({"did": did, "hashDocumento": hash, "documento": resolvido.did_document}),
                ))
            }
            _ => Ok((
                404,
                json!({"erro": format!("{metodo} {caminho} nao existe")}),
            )),
        }
    }
}

fn responder(request: Request, status: u16, corpo: &Value) {
    let response = Response::from_string(corpo.to_string())
        .with_status_code(StatusCode(status))
        .with_header(Header::from_bytes("Content-Type", "application/json").unwrap());
    let _ = request.respond(response);
}

fn main() {
    async_std::task::block_on(async {
        let ledger = BesuLedger::new().await.unwrap_or_else(|e| panic!("{e}"));
        let addr = std::env::var("SERVICO_ADDR").unwrap_or_else(|_| "127.0.0.1:8080".to_string());
        let server = Server::http(&addr).expect("nao foi possivel iniciar o HTTP");
        let mut servico = Servico {
            ledger,
            pedidos: HashMap::new(),
        };
        println!("Servico AnonCreds do Detran em http://{addr}");

        for mut request in server.incoming_requests() {
            let metodo = request.method().clone();
            let caminho = request
                .url()
                .split('?')
                .next()
                .unwrap_or_default()
                .to_string();
            let mut texto = String::new();
            if request.as_reader().read_to_string(&mut texto).is_err() {
                responder(request, 400, &json!({"erro": "corpo ilegivel"}));
                continue;
            }
            let corpo: Value = if texto.trim().is_empty() {
                Value::Null
            } else {
                match serde_json::from_str(&texto) {
                    Ok(v) => v,
                    Err(e) => {
                        responder(
                            request,
                            400,
                            &json!({"erro": format!("JSON invalido: {e}")}),
                        );
                        continue;
                    }
                }
            };
            let (status, resposta) = match servico.tratar(&metodo, &caminho, &corpo).await {
                Ok(r) => r,
                Err(erro) => (400, json!({"erro": erro})),
            };
            println!("{metodo} {caminho} -> {status}");
            responder(request, status, &resposta);
        }
    });
}
