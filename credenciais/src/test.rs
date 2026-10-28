// Testes sem rede: emissao, prova e verificacao com o indy-credx, e conversao
// dos objetos para o formato da indy_besu.

use crate::{holder::Holder, issuer::Issuer, verifier::Verifier};
use indy_credx::types::{Credential, CredentialDefinition, Presentation, Schema};
use serde_json::json;
use std::collections::HashMap;

struct Emitido {
    issuer: Issuer,
    holder: Holder,
    schema: Schema,
    cred_def: CredentialDefinition,
    credential: Credential,
}

fn emitir() -> Emitido {
    let mut issuer = Issuer::setup();
    let mut holder = Holder::setup();
    let (schema_id, schema) = issuer.create_schema_with_name("teste", "1.0.0");
    let (_, cred_def) = issuer.create_cred_def_from_schema(&schema);
    let offer = issuer.create_credential_offer(&schema_id, &cred_def);
    let req = holder.create_credential_request_with_cred_def(&offer, &cred_def);
    let mut credential = issuer.sign_credential(&cred_def, &offer, &req);
    holder.store_credential_with_cred_def(&mut credential, &cred_def);
    Emitido {
        issuer,
        holder,
        schema,
        cred_def,
        credential,
    }
}

fn verificar(e: &Emitido, request: &indy_credx::types::PresentationRequest, prova: &Presentation) -> Result<bool, String> {
    let schemas = HashMap::from([(e.credential.schema_id.clone(), e.schema.clone())]);
    let cred_defs = HashMap::from([(
        e.credential.cred_def_id.clone(),
        serde_json::from_value(json!(e.cred_def)).unwrap(),
    )]);
    Verifier::verify_with(request, prova, &schemas, &cred_defs)
}

#[test]
fn prova_de_credencial_emitida_e_valida() {
    let e = emitir();
    let request = Verifier::request();
    let prova = e.holder.make_proof_with(&request, &e.credential, &e.schema, &e.cred_def);
    assert_eq!(verificar(&e, &request, &prova), Ok(true));
    let revelado = &prova.requested_proof.revealed_attrs["attr1_referent"];
    assert_eq!(revelado.raw, "Alex");
}

#[test]
fn prova_nao_vale_para_outro_pedido() {
    let e = emitir();
    let request = Verifier::request();
    let prova = e.holder.make_proof_with(&request, &e.credential, &e.schema, &e.cred_def);
    let mut outro = json!(request);
    outro["nonce"] = json!("999999999999");
    let outro = serde_json::from_value(outro).unwrap();
    assert_ne!(verificar(&e, &outro, &prova), Ok(true));
}

#[test]
fn objetos_convertidos_para_a_indy_besu() {
    let e = emitir();
    let schema = indy_besu_vdr::Schema::from_indy_format(&e.schema, &e.issuer.besu_did).unwrap();
    assert!(schema.id().as_ref().starts_with(&e.issuer.besu_did));
    let cred_def = indy_besu_vdr::CredentialDefinition::from_indy_format(
        &e.cred_def,
        &e.issuer.besu_did,
        schema.id().as_ref(),
    )
    .unwrap();
    assert!(cred_def.id().as_ref().starts_with(&e.issuer.besu_did));
    assert!(e.issuer.besu_did.starts_with("did:ethr:0x"));
}

#[test]
fn cred_def_revogavel_e_registro_de_revogacao() {
    use crate::detran::acumulador;
    use indy_credx::{
        tails::TailsFileWriter,
        types::{
            AttributeNames, CredentialDefinitionConfig, DidValue, IssuanceType, RegistryType,
            SignatureType,
        },
    };

    let origem = DidValue(Issuer::setup().indy_did);
    let schema = indy_credx::issuer::create_schema(
        &origem,
        "CRLV",
        "1.0",
        AttributeNames::from(vec!["did_titular".to_string(), "placa".to_string(), "validade".to_string()]),
        None,
    )
    .unwrap();
    let (cred_def, _, _) = indy_credx::issuer::create_credential_definition(
        &origem,
        &schema,
        "detran",
        SignatureType::CL,
        CredentialDefinitionConfig::new(true),
    )
    .unwrap();
    assert!(json!(cred_def)["value"]["revocation"].is_object());

    let dir = std::env::temp_dir().join(format!("tails-teste-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut tails = TailsFileWriter::new(Some(dir.to_string_lossy().to_string()));
    let (rev_reg_def, _, rev_reg, _) = indy_credx::issuer::create_revocation_registry(
        &origem,
        &cred_def,
        "r1",
        RegistryType::CL_ACCUM,
        IssuanceType::ISSUANCE_BY_DEFAULT,
        10,
        &mut tails,
    )
    .unwrap();
    let def = json!(rev_reg_def);
    let hash = def["value"]["tailsHash"].as_str().unwrap();
    assert!(dir.join(hash).is_file());
    assert!(!acumulador(&rev_reg).unwrap().is_empty());
    std::fs::remove_dir_all(&dir).unwrap();
}
