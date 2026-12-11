// Servico AnonCreds do Detran em HTTP (JSON)
// Endereco em SERVICO_ADDR (padrao 127.0.0.1:8080; make up-servico usa
// 0.0.0.0:8080 para os containers dos chaincodes alcancarem o servico)
// Atende em SERVICO_THREADS threads (padrao 16), cada uma com a sua conexao com
// a indy_besu; pedidos em memoria sao comuns as threads.
//
//   GET  /saude
//   GET  /artefatos                   artefatos do Detran lidos da indy_besu
//   POST /artefatos                   publica (se a rede ainda nao tiver)
//   GET  /carteiras                   carteiras de teste e suas credenciais
//   GET  /carteiras/<nome ou did>     uma carteira (404 se nao existe)
//   POST /carteiras  {nome, recriar?}  recriar: troca uma carteira que sobrou de outra rede
//   GET  /emitidas
//   POST /emitir     {tipo, carteira, valores}
//   POST /revogar    {tipo, indice}
//   GET  /chave                       chave publica Ed25519 dos atestados
//   POST /pedidos    {papel: vendedor|comprador, placa}    -> {id, pedido}
//                    a placa vai no nome do pedido, que o titular assina
//   POST /provar     {carteira, pedido}  carteira de teste: prova + assinatura
//                    do pedido (nome e nonce) com a chave do DID
//   POST /verificar  {pedido: id, prova, assinatura}        pedido de uso unico;
//                    a mesma prova verificada de novo devolve a mesma resposta.
//                    Veredito aceito traz o atestado (veredito assinado, com
//                    papel e placa do pedido) que vai para o cc_transferencia
//   GET  /dids/<did>                  documento do DID, metadados (deactivated) e o hash
//   POST /pagar      {carteira, idPagamento, destino, valor}  -> {vp, hash, conta}
//                    a carteira assina o pagamento na XRPLEVM (RPC em XRPLEVM_RPC,
//                    padrao http://127.0.0.1:8545) e devolve a VP do pedido
//   GET  /carteiras/<nome>/saldo      -> {carteira, conta, saldo}  saldo em XRP na XRPLEVM
//   POST /financiar  {carteira, valor?}  -> {carteira, conta, hash, valor, saldo}
//                    XRP da conta alice do genesis (chave em XRPLEVM_FINANCIADOR)
//                    para a carteira; sem valor, completa ate 100000 XRP
//
// As carteiras de teste ficam no servico so na poc: numa carteira real, a
// prova e a assinatura sairiam do dispositivo do titular.

use detran_credenciais::{
    atestado,
    carteira::{agora, Carteira},
    detran::{self, id_credencial, ArtefatosDetran},
    ledger::{self, BesuLedger},
    oraculo, pagamento,
    pedidos::{self, Pedidos, Verificacao},
    verifier::{Veredito, Verifier},
};
use ed25519_dalek::SigningKey;
use futures::FutureExt;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::future::Future;
use std::panic::AssertUnwindSafe;
use std::sync::{Arc, Mutex, MutexGuard, RwLock};
use std::thread;
use std::time::{Duration, Instant};
use tiny_http::{Header, Method, Request, Response, Server, StatusCode};

// Falha da indy_besu que passa sozinha (ledger::transitorio) ou panic do VDR: o
// indy-besu-vdr (submodulo oficial) faz unwrap em erros de RPC, e o panic
// derrubaria o servico junto com os pedidos em memoria. Os dois viram erro; a
// rota tenta de novo e, se as tentativas acabarem, responde 503.
const INDISPONIVEL: &str = "indy_besu indisponivel";
const TENTATIVAS: u32 = 3;
const ESPERA_MS: u64 = 300;
// quanto uma verificacao espera outra do mesmo pedido (a outra ja inclui as
// novas tentativas)
const ESPERA_ANDAMENTO_SEG: u64 = 30;

async fn protegido<T>(consulta: impl Future<Output = Result<T, String>>) -> Result<T, String> {
    match AssertUnwindSafe(consulta).catch_unwind().await {
        Ok(resultado) => resultado,
        Err(panic) => {
            let motivo = panic
                .downcast_ref::<String>()
                .map(String::as_str)
                .or_else(|| panic.downcast_ref::<&str>().copied())
                .unwrap_or("panic");
            Err(format!("{INDISPONIVEL}: {motivo}"))
        }
    }
}

fn indisponivel(erro: &str) -> bool {
    erro.starts_with(INDISPONIVEL) || ledger::transitorio(erro)
}

// Avalia a consulta de novo enquanto a falha for da indy_besu, com espera
// crescente (300 ms, 600 ms)
macro_rules! com_retentativa {
    ($consulta:expr) => {{
        let mut tentativa: u32 = 1;
        loop {
            match protegido($consulta).await {
                Err(erro) if tentativa < TENTATIVAS && indisponivel(&erro) => {
                    eprintln!("indy_besu: tentativa {tentativa} falhou, de novo ({erro})");
                    async_std::task::sleep(Duration::from_millis(ESPERA_MS * tentativa as u64))
                        .await;
                    tentativa += 1;
                }
                resultado => break resultado,
            }
        }
    }};
}

// Estado das threads de atendimento. Cada thread tem a sua conexao com a
// indy_besu (Servico.ledger); o resto e comum.
#[derive(Default)]
struct Comum {
    pedidos: Mutex<Pedidos>,
    // rotas que gravam artefatos ou carteiras em disco: exclusivas (write);
    // as demais rodam juntas (read)
    escrita: RwLock<()>,
    // CredDefs ja conferidas na rede: a definicao publicada nao muda, entao a
    // consulta a indy_besu (uma por CredDef) sai so na primeira vez
    publicados: Mutex<Option<String>>,
    // um financiamento por vez: todos saem da mesma conta (nonce pendente)
    financiamento: async_std::sync::Mutex<()>,
}

struct Servico {
    ledger: BesuLedger,
    comum: Arc<Comum>,
    // assina os atestados (atestado::carregar_chave)
    chave: Arc<SigningKey>,
}

// trava sem envenenamento: um panic com a trava (ja tratado em protegido) nao
// pode deixar as outras threads sem os pedidos
fn travar<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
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
        let chave: Vec<&str> = artefatos
            .credenciais
            .iter()
            .map(|c| c.cred_def_id.as_str())
            .collect();
        let chave = chave.join(",");
        if travar(&self.comum.publicados).as_deref() == Some(chave.as_str()) {
            return Ok(artefatos);
        }
        if !detran::publicados(&self.ledger, &artefatos).await? {
            return Err("artefatos salvos nao estao nesta rede (POST /artefatos)".to_string());
        }
        *travar(&self.comum.publicados) = Some(chave);
        Ok(artefatos)
    }

    // verificacao do Detran: veredito, mais o hash do documento do titular
    async fn veredito(
        &self,
        pedido: &Value,
        prova: Value,
        assinatura: &str,
    ) -> Result<Value, String> {
        let artefatos = self.artefatos().await?;
        let request = serde_json::from_value(pedido.clone()).map_err(|e| e.to_string())?;
        let prova = serde_json::from_value(prova).map_err(|e| format!("prova: {e}"))?;
        let mut veredito =
            Verifier::verificar_detran(&self.ledger, &request, &prova, assinatura, &artefatos.did)
                .await?;
        // so na poc: a nova CRLV vai para a carteira do servico com o DID do
        // comprador; sem ela, a emissao depois do pagamento nao teria destino
        if let Some(titular) = &veredito.titular {
            if let Err(motivo) = oraculo::carteira_do_did(titular) {
                veredito = Veredito::recusa(motivo);
            }
        }
        let mut resposta = json!(veredito);
        if let Some(titular) = &veredito.titular {
            resposta["hashDocumento"] = json!(detran::hash_documento(&self.ledger, titular).await?);
        }
        Ok(resposta)
    }

    // tira o pedido dos emitidos para verificar (Nova) ou devolve o veredito
    // guardado (Repetida); se outra thread esta verificando o mesmo pedido,
    // espera o veredito dela. A trava nao fica com a thread durante a espera.
    async fn reservar(&self, id: &str, resumo: &str) -> Result<Verificacao, String> {
        let limite = Instant::now() + Duration::from_secs(ESPERA_ANDAMENTO_SEG);
        loop {
            let verificacao = travar(&self.comum.pedidos).verificar(id, resumo, agora())?;
            if !matches!(verificacao, Verificacao::EmAndamento) {
                return Ok(verificacao);
            }
            if Instant::now() >= limite {
                return Err(format!("{INDISPONIVEL}: pedido {id} ainda em verificacao"));
            }
            async_std::task::sleep(Duration::from_millis(20)).await;
        }
    }

    async fn tratar(&self, metodo: &Method, caminho: &str, corpo: &Value) -> Resposta {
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
            // uma carteira pelo nome ou pelo DID (indice DID -> carteira), sem ler
            // todas: o cadastro em lote e o pagamento pelo front liam a lista inteira
            (Method::Get, caminho) if caminho.starts_with("/carteiras/did:") => {
                let did = &caminho["/carteiras/".len()..];
                if !did
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, ':' | '-' | '_' | '.'))
                {
                    return Ok((400, json!({"erro": format!("DID invalido: {did}")})));
                }
                match Carteira::do_did(did)? {
                    Some(carteira) => Ok((200, carteira.resumo())),
                    None => Ok((
                        404,
                        json!({"erro": format!("nenhuma carteira com o DID {did}")}),
                    )),
                }
            }
            (Method::Get, caminho)
                if caminho.starts_with("/carteiras/") && caminho.ends_with("/saldo") =>
            {
                let nome = &caminho["/carteiras/".len()..caminho.len() - "/saldo".len()];
                let carteira = match carteira_existente(nome)? {
                    Ok(carteira) => carteira,
                    Err(resposta) => return Ok(resposta),
                };
                let conta = pagamento::conta_do_did(&carteira.did)?;
                let saldo = pagamento::saldo(&xrplevm_rpc(), &conta).await?;
                Ok((
                    200,
                    json!({"carteira": nome, "conta": conta, "saldo": pagamento::xrp(saldo)}),
                ))
            }
            (Method::Get, caminho) if caminho.starts_with("/carteiras/") => {
                let nome = &caminho["/carteiras/".len()..];
                if nome.is_empty()
                    || !nome
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
                {
                    return Ok((
                        400,
                        json!({"erro": format!("nome de carteira invalido: {nome}")}),
                    ));
                }
                if !Carteira::existe(nome) {
                    return Ok((404, json!({"erro": format!("carteira {nome} nao existe")})));
                }
                Ok((200, Carteira::carregar(nome)?.resumo()))
            }
            (Method::Post, "/carteiras") => {
                let nome = campo(corpo, "nome")?;
                let carteira = if corpo["recriar"].as_bool() == Some(true) {
                    Carteira::recriar(nome)?
                } else {
                    Carteira::nova(nome)?
                };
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
                                "reservada": e.reservada,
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
            (Method::Get, "/chave") => Ok((
                200,
                json!({"algoritmo": "ed25519", "versao": atestado::VERSAO,
                       "chave": atestado::chave_publica(&self.chave)}),
            )),
            (Method::Post, "/pedidos") => {
                let artefatos = self.artefatos().await?;
                let (papel, placa) = (campo(corpo, "papel")?, campo(corpo, "placa")?);
                let pedido = match papel {
                    "vendedor" => detran::pedido_vendedor(&artefatos, placa)?,
                    "comprador" => detran::pedido_comprador(&artefatos, placa)?,
                    outro => {
                        return Err(format!(
                            "papel {outro} desconhecido (vendedor ou comprador)"
                        ))
                    }
                };
                let id = pedido["nonce"].as_str().unwrap_or_default().to_string();
                // papel e placa ficam no servico: o atestado usa estes, nao os do cliente
                let guardado = json!({"pedido": pedido, "papel": papel, "placa": placa});
                travar(&self.comum.pedidos).emitir(&id, guardado, agora());
                Ok((201, json!({"id": id, "pedido": pedido})))
            }
            (Method::Post, "/provar") => {
                let carteira = Carteira::carregar(campo(corpo, "carteira")?)?;
                let pedido = corpo.get("pedido").ok_or("campo pedido obrigatorio")?;
                let mensagem = Verifier::mensagem_do_titular(pedido)?;
                let (prova, usadas) = carteira.provar(&self.ledger, pedido).await?;
                Ok((
                    200,
                    json!({"prova": prova, "assinatura": carteira.assinar(&mensagem)?, "usadas": usadas}),
                ))
            }
            (Method::Post, "/verificar") => {
                let id = campo(corpo, "pedido")?;
                let assinatura = campo(corpo, "assinatura")?;
                let prova_json = corpo.get("prova").cloned().unwrap_or_default();
                let resumo = pedidos::resumo(&prova_json, assinatura);
                let (guardado, criado) = match self.reservar(id, &resumo).await? {
                    Verificacao::Nova { pedido, criado } => (pedido, criado),
                    Verificacao::Repetida(resposta) => return Ok((200, resposta)),
                    Verificacao::EmAndamento => unreachable!("reservar espera o andamento"),
                };
                // o pedido ja saiu dos emitidos: as novas tentativas ficam aqui
                // dentro, e sem veredito ele volta (devolver)
                let veredito = com_retentativa!(self.veredito(
                    &guardado["pedido"],
                    prova_json.clone(),
                    assinatura
                ));
                match veredito {
                    Ok(mut resposta) => {
                        if resposta["valida"] == json!(true) {
                            resposta["atestado"] = atestado::atestar(
                                &self.chave,
                                guardado["papel"].as_str().unwrap_or_default(),
                                guardado["placa"].as_str().unwrap_or_default(),
                                id,
                                &resposta,
                                agora(),
                            );
                        }
                        travar(&self.comum.pedidos).registrar(
                            id,
                            &resumo,
                            resposta.clone(),
                            agora(),
                        );
                        Ok((200, resposta))
                    }
                    Err(e) => {
                        travar(&self.comum.pedidos).devolver(id, guardado, criado);
                        Err(e)
                    }
                }
            }
            (Method::Post, "/pagar") => {
                let carteira = Carteira::carregar(campo(corpo, "carteira")?)?;
                let pago = pagamento::assinar(
                    &xrplevm_rpc(),
                    &carteira.chave,
                    campo(corpo, "idPagamento")?,
                    campo(corpo, "destino")?,
                    campo(corpo, "valor")?,
                    None,
                )
                .await?;
                Ok((
                    200,
                    json!({"vp": pago.vp, "hash": pago.hash, "conta": pago.conta}),
                ))
            }
            (Method::Post, "/financiar") => {
                let chave = std::env::var("XRPLEVM_FINANCIADOR")
                    .ok()
                    .filter(|c| !c.is_empty())
                    .ok_or("financiamento desligado: XRPLEVM_FINANCIADOR (chave da alice) nao definida no servico")?;
                let nome = campo(corpo, "carteira")?;
                let carteira = match carteira_existente(nome)? {
                    Ok(carteira) => carteira,
                    Err(resposta) => return Ok(resposta),
                };
                let conta = pagamento::conta_do_did(&carteira.did)?;
                let rpc = xrplevm_rpc();
                let _um_por_vez = self.comum.financiamento.lock().await;
                let atual = pagamento::saldo(&rpc, &conta).await?;
                // sem valor: o que falta para o saldo alvo
                let valor = match &corpo["valor"] {
                    Value::Null => {
                        pagamento::axrp(pagamento::SALDO_ALVO_XRP)?.saturating_sub(atual)
                    }
                    Value::String(v) if v.trim().is_empty() => {
                        pagamento::axrp(pagamento::SALDO_ALVO_XRP)?.saturating_sub(atual)
                    }
                    Value::String(v) => pagamento::axrp(v.trim())?,
                    Value::Number(n) => pagamento::axrp(&n.to_string())?,
                    outro => return Err(format!("valor {outro} invalido: XRP em texto ou numero")),
                };
                if valor.is_zero() {
                    return Ok((
                        200,
                        json!({
                            "carteira": nome, "conta": conta, "hash": null, "valor": "0",
                            "saldo": pagamento::xrp(atual),
                            "mensagem": format!("{nome} ja tem {} XRP", pagamento::xrp(atual)),
                        }),
                    ));
                }
                let hash = pagamento::financiar(&rpc, &chave, &conta, valor).await?;
                let saldo = pagamento::saldo(&rpc, &conta).await?;
                Ok((
                    200,
                    json!({
                        "carteira": nome, "conta": conta, "hash": hash,
                        "valor": pagamento::xrp(valor), "saldo": pagamento::xrp(saldo),
                    }),
                ))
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
                    json!({
                        "did": did,
                        "hashDocumento": hash,
                        "documento": resolvido.did_document,
                        "metadados": resolvido.did_document_metadata,
                    }),
                ))
            }
            _ => Ok((
                404,
                json!({"erro": format!("{metodo} {caminho} nao existe")}),
            )),
        }
    }
}

// RPC EVM da XRPLEVM (pagamento, saldo e financiamento)
fn xrplevm_rpc() -> String {
    std::env::var("XRPLEVM_RPC").unwrap_or_else(|_| "http://127.0.0.1:8545".to_string())
}

// carteira pelo nome; nome invalido (400) ou inexistente (404) vira a resposta
fn carteira_existente(nome: &str) -> Result<Result<Carteira, (u16, Value)>, String> {
    if nome.is_empty()
        || !nome
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Ok(Err((
            400,
            json!({"erro": format!("nome de carteira invalido: {nome}")}),
        )));
    }
    if !Carteira::existe(nome) {
        return Ok(Err((
            404,
            json!({"erro": format!("carteira {nome} nao existe")}),
        )));
    }
    Ok(Ok(Carteira::carregar(nome)?))
}

fn responder(request: Request, status: u16, corpo: &Value) {
    let response = Response::from_string(corpo.to_string())
        .with_status_code(StatusCode(status))
        .with_header(Header::from_bytes("Content-Type", "application/json").unwrap());
    let _ = request.respond(response);
}

// rotas que gravam artefatos ou carteiras em disco
fn grava(metodo: &Method, caminho: &str) -> bool {
    *metodo == Method::Post
        && matches!(
            caminho,
            "/emitir" | "/revogar" | "/artefatos" | "/carteiras"
        )
}

impl Servico {
    async fn atender(&self, mut request: Request) {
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
            return;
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
                    return;
                }
            }
        };
        let resultado = if grava(&metodo, &caminho) {
            let _so_esta = self
                .comum
                .escrita
                .write()
                .unwrap_or_else(|e| e.into_inner());
            // e entre processos: o oraculo tambem grava o detran.json e as carteiras
            match detran::travar() {
                Ok(_trava) => protegido(self.tratar(&metodo, &caminho, &corpo)).await,
                Err(e) => Ok((500, json!({"erro": format!("trava do detran.json: {e}")}))),
            }
        } else {
            let _junto = self.comum.escrita.read().unwrap_or_else(|e| e.into_inner());
            // so as rotas que podem ser repetidas sem efeito novo tentam de
            // novo inteiras; o /verificar tenta de novo so o veredito
            let repetivel =
                metodo == Method::Get || matches!(caminho.as_str(), "/pedidos" | "/provar");
            if repetivel {
                com_retentativa!(self.tratar(&metodo, &caminho, &corpo))
            } else {
                protegido(self.tratar(&metodo, &caminho, &corpo)).await
            }
        };
        let (status, resposta) = match resultado {
            Ok(r) => r,
            Err(erro) if indisponivel(&erro) => (503, json!({"erro": erro})),
            Err(erro) => (400, json!({"erro": erro})),
        };
        println!("{metodo} {caminho} -> {status}");
        responder(request, status, &resposta);
    }
}

// threads de atendimento (SERVICO_THREADS, padrao 16): a verificacao das provas
// e CPU, e uma thread so limitava o servico a um nucleo
fn threads() -> usize {
    std::env::var("SERVICO_THREADS")
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|&n| n > 0)
        .unwrap_or(16)
}

fn main() {
    let addr = std::env::var("SERVICO_ADDR").unwrap_or_else(|_| "127.0.0.1:8080".to_string());
    let server = Arc::new(Server::http(&addr).expect("nao foi possivel iniciar o HTTP"));
    let comum = Arc::new(Comum::default());
    let chave = Arc::new(atestado::carregar_chave().unwrap_or_else(|e| {
        eprintln!("chave dos atestados: {e}");
        std::process::exit(1)
    }));
    let n = threads();
    let atendentes: Vec<_> = (0..n)
        .map(|i| {
            let server = Arc::clone(&server);
            let comum = Arc::clone(&comum);
            let chave = Arc::clone(&chave);
            thread::Builder::new()
                .name(format!("atendente-{i}"))
                .spawn(move || {
                    async_std::task::block_on(async {
                        // sem a indy_besu na subida o processo sai (e o
                        // container reinicia), como com uma thread
                        let ledger = BesuLedger::new().await.unwrap_or_else(|e| {
                            eprintln!("{e}");
                            std::process::exit(1)
                        });
                        let servico = Servico {
                            ledger,
                            comum,
                            chave,
                        };
                        for request in server.incoming_requests() {
                            servico.atender(request).await;
                        }
                    })
                })
                .expect("nao foi possivel criar a thread de atendimento")
        })
        .collect();
    println!(
        "Servico AnonCreds do Detran em http://{addr} ({n} threads, atestados com a chave {})",
        atestado::chave_publica(&chave)
    );
    for atendente in atendentes {
        let _ = atendente.join();
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use std::cell::Cell;

    // consulta que falha (panic ou erro) nas primeiras `falhas` chamadas
    fn consulta(
        chamadas: &Cell<u32>,
        falhas: u32,
        com_panic: bool,
    ) -> impl Future<Output = Result<u32, String>> {
        chamadas.set(chamadas.get() + 1);
        let n = chamadas.get();
        async move {
            if n > falhas {
                return Ok(n);
            }
            if com_panic {
                panic!("called `Result::unwrap()` on an `Err` value: ClientUnexpectedError");
            }
            Err("CredDef x: Ledger Client: Unexpected error occurred: -32603".to_string())
        }
    }

    #[test]
    fn panic_do_vdr_vira_erro_e_tenta_de_novo() {
        let chamadas = Cell::new(0);
        let r = async_std::task::block_on(async { com_retentativa!(consulta(&chamadas, 2, true)) });
        assert_eq!(r, Ok(3));
        assert_eq!(chamadas.get(), 3);
    }

    #[test]
    fn falha_transitoria_esgota_as_tentativas() {
        let chamadas = Cell::new(0);
        let r =
            async_std::task::block_on(async { com_retentativa!(consulta(&chamadas, 9, false)) });
        assert!(indisponivel(&r.unwrap_err()));
        assert_eq!(chamadas.get(), TENTATIVAS);
    }

    #[test]
    fn erro_da_rede_nao_repete() {
        let chamadas = Cell::new(0);
        let r: Result<u32, String> = async_std::task::block_on(async {
            com_retentativa!({
                chamadas.set(chamadas.get() + 1);
                async { Err("pedido x desconhecido ou expirado".to_string()) }
            })
        });
        assert!(!indisponivel(&r.unwrap_err()));
        assert_eq!(chamadas.get(), 1);
    }

    #[test]
    fn panic_sem_repeticao_vira_503() {
        let chamadas = Cell::new(0);
        let r = async_std::task::block_on(protegido(consulta(&chamadas, 1, true)));
        assert!(r.unwrap_err().starts_with(INDISPONIVEL));
    }
}
