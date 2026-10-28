// Dados de teste da poc do Joao na indy_besu: emite uma credencial para o
// vendedor e outra para o comprador, publica DID, schema, CredDef e os
// mapeamentos legados, e grava as duas VPs com o pedido de prova.
// Uso: register_test_data [saida.json]   (padrao: vp-request.json)

use detran_credenciais::{
    holder::Holder, issuer::Issuer, ledger::BesuLedger, trustee::Trustee, verifier::Verifier,
};
use indy_besu_vdr::{
    CredentialDefinition, DidDocAttribute, PublicKeyAttribute, PublicKeyPurpose, PublicKeyType,
    Role, Schema,
};
use serde_json::json;
use std::time::{SystemTime, UNIX_EPOCH};

#[async_std::main]
async fn main() {
    let saida = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "vp-request.json".to_string());
    let ledger = BesuLedger::new().await.unwrap_or_else(|e| panic!("{e}"));

    let trustee = Trustee::setup();
    // conta do emissor (chave de desenvolvimento): nao pode ser a do relayer,
    // que faz os deploys do IBC; o nonce dela fixa os enderecos dos contratos
    let issuer_private_key = std::env::var("BESU_ISSUER_PRIVATE_KEY").unwrap_or_else(|_| {
        "0x8f2a55949038a9610f50fb23b5883af3b4ecb3c3bb792cbcefbd1542c692be63".to_string()
    });
    let mut issuer = Issuer::setup_with_besu_private_key(Some(&issuer_private_key));
    let mut seller = Holder::setup();
    let mut buyer = Holder::setup();

    let run_id = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("relogio do sistema anterior ao Unix epoch")
        .as_nanos()
        .to_string();

    // objetos AnonCreds criados localmente
    let schema_name = format!("test_credential_{run_id}");
    let (schema_id, schema) = issuer.create_schema_with_name(&schema_name, "1.0.0");
    let (cred_def_id, cred_def) = issuer.create_cred_def_from_schema(&schema);

    // emissao: os dois holders usam a mesma CredDef
    let offer = issuer.create_credential_offer(&schema_id, &cred_def);

    let seller_req = seller.create_credential_request_with_cred_def(&offer, &cred_def);
    let mut seller_cred = issuer.sign_credential(&cred_def, &offer, &seller_req);
    seller.store_credential_with_cred_def(&mut seller_cred, &cred_def);

    let buyer_req = buyer.create_credential_request_with_cred_def(&offer, &cred_def);
    let mut buyer_cred = issuer.sign_credential(&cred_def, &offer, &buyer_req);
    buyer.store_credential_with_cred_def(&mut buyer_cred, &cred_def);

    // material publico na indy_besu: papel, DID, schema, CredDef e mapeamentos
    println!("Emissor {} ({})", issuer.besu_did, issuer.indy_did);
    trustee
        .assign_besu_role(&ledger, &Role::Trustee, &issuer.account)
        .await;
    issuer.publish_did_mapping_to_besu(&ledger).await;

    let key = DidDocAttribute::PublicKey(PublicKeyAttribute {
        purpose: PublicKeyPurpose::VeriKey,
        type_: PublicKeyType::Ed25519VerificationKey2020,
        public_key_hex: None,
        public_key_base64: None,
        public_key_base58: Some(issuer.edkey.clone()),
        public_key_pem: None,
    });
    issuer.publish_did_attribute_to_besu(&ledger, &key).await;

    let besu_schema = Schema::from_indy_format(&schema, &issuer.besu_did).expect("schema invalido");
    let new_schema_id = issuer.publish_schema_to_besu(&ledger, &besu_schema).await;
    issuer
        .publish_schema_id_mapping_to_besu(&ledger, &schema_id, &new_schema_id)
        .await;
    println!("Schema {} -> {}", schema_id.0, new_schema_id.as_ref());

    let besu_cred_def =
        CredentialDefinition::from_indy_format(&cred_def, &issuer.besu_did, new_schema_id.as_ref())
            .expect("credential definition invalida");
    let new_cred_def_id = issuer
        .publish_cred_def_to_besu(&ledger, &besu_cred_def)
        .await;
    issuer
        .publish_cred_def_id_mapping_to_besu(&ledger, &cred_def_id, &new_cred_def_id)
        .await;
    println!("CredDef {} -> {}", cred_def_id.0, new_cred_def_id.as_ref());

    // VPs geradas com o schema e a CredDef lidos da indy_besu
    let proof_request = Verifier::request();
    let seller_vp = seller
        .make_proof(&ledger, &proof_request, &seller_cred)
        .await
        .unwrap_or_else(|e| panic!("{e}"));
    let buyer_vp = buyer
        .make_proof(&ledger, &proof_request, &buyer_cred)
        .await
        .unwrap_or_else(|e| panic!("{e}"));

    let output = json!({
        "request_id": format!("trade-test-{run_id}"),
        "proof_request": proof_request,
        "seller_vp": seller_vp,
        "buyer_vp": buyer_vp
    });

    std::fs::write(
        &saida,
        serde_json::to_vec_pretty(&output).expect("nao foi possivel serializar as VPs"),
    )
    .unwrap_or_else(|e| panic!("nao foi possivel salvar {saida}: {e}"));

    println!("VPs gravadas em {saida}");
}
