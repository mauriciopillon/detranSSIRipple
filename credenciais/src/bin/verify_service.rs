// Verificador AnonCreds da poc do Joao em HTTP: POST /verify com o pedido de
// prova e as VPs do vendedor e do comprador; schema e CredDef lidos da
// indy_besu. Endereco em VERIFY_ADDR (padrao 127.0.0.1:8080).

use detran_credenciais::{ledger::BesuLedger, verifier::Verifier};
use indy_credx::types::{Presentation, PresentationRequest};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tiny_http::{Header, Request, Response, Server, StatusCode};

#[derive(Deserialize)]
struct Pedido {
    request_id: String,
    proof_request: Value,
    seller_vp: Value,
    buyer_vp: Value,
}

#[derive(Serialize)]
struct Resultado {
    request_id: String,
    seller_valid: bool,
    buyer_valid: bool,
    valid: bool,
}

async fn verify(
    ledger: &BesuLedger,
    proof_request_json: &Value,
    presentation_json: &Value,
) -> Result<bool, String> {
    let proof_request: PresentationRequest =
        serde_json::from_value(proof_request_json.clone()).map_err(|e| e.to_string())?;
    let presentation: Presentation =
        serde_json::from_value(presentation_json.clone()).map_err(|e| e.to_string())?;
    Verifier::verify(ledger, &proof_request, &presentation).await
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
        let addr = std::env::var("VERIFY_ADDR").unwrap_or_else(|_| "127.0.0.1:8080".to_string());
        let server = Server::http(&addr).expect("nao foi possivel iniciar o HTTP");

        println!("Verificador AnonCreds em http://{addr}/verify");

        for mut request in server.incoming_requests() {
            if request.method().as_str() != "POST" || request.url() != "/verify" {
                responder(request, 404, &json!({"erro": "use POST /verify"}));
                continue;
            }

            let mut body = String::new();
            if request.as_reader().read_to_string(&mut body).is_err() {
                responder(request, 400, &json!({"erro": "corpo ilegivel"}));
                continue;
            }

            let input: Pedido = match serde_json::from_str(&body) {
                Ok(value) => value,
                Err(e) => {
                    responder(request, 400, &json!({"erro": e.to_string()}));
                    continue;
                }
            };

            let seller = verify(&ledger, &input.proof_request, &input.seller_vp).await;
            let buyer = verify(&ledger, &input.proof_request, &input.buyer_vp).await;
            let (seller_valid, buyer_valid) = match (seller, buyer) {
                (Ok(s), Ok(b)) => (s, b),
                (Err(e), _) | (_, Err(e)) => {
                    eprintln!("Falha ao verificar {}: {e}", input.request_id);
                    responder(
                        request,
                        500,
                        &json!({"request_id": input.request_id, "erro": e}),
                    );
                    continue;
                }
            };

            let result = Resultado {
                request_id: input.request_id,
                seller_valid,
                buyer_valid,
                valid: seller_valid && buyer_valid,
            };
            responder(request, 200, &json!(result));
        }
    });
}
