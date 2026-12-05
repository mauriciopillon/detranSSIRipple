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

fn verificar(
    e: &Emitido,
    request: &indy_credx::types::PresentationRequest,
    prova: &Presentation,
) -> Result<bool, String> {
    let schemas = HashMap::from([(e.credential.schema_id.clone(), e.schema.clone())]);
    let cred_defs = HashMap::from([(
        e.credential.cred_def_id.clone(),
        serde_json::from_value(json!(e.cred_def)).unwrap(),
    )]);
    Verifier::verify_with(
        request,
        prova,
        &schemas,
        &cred_defs,
        &HashMap::new(),
        &HashMap::new(),
    )
}

#[test]
fn prova_de_credencial_emitida_e_valida() {
    let e = emitir();
    let request = Verifier::request();
    let prova = e
        .holder
        .make_proof_with(&request, &e.credential, &e.schema, &e.cred_def);
    assert_eq!(verificar(&e, &request, &prova), Ok(true));
    let revelado = &prova.requested_proof.revealed_attrs["attr1_referent"];
    assert_eq!(revelado.raw, "Alex");
}

#[test]
fn prova_nao_vale_para_outro_pedido() {
    let e = emitir();
    let request = Verifier::request();
    let prova = e
        .holder
        .make_proof_with(&request, &e.credential, &e.schema, &e.cred_def);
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
        AttributeNames::from(vec![
            "did_titular".to_string(),
            "placa".to_string(),
            "validade".to_string(),
        ]),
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

// credencial revogavel emitida localmente: prova de nao revogacao aceita com o
// acumulador da emissao e recusada com o acumulador depois da revogacao
#[test]
fn nao_revogacao_aceita_e_recusada_depois_da_revogacao() {
    use crate::revogacao;
    use indy_besu_vdr::{RevocationRegistryDefinitionId, RevocationStatusList, DID};
    use indy_credx::{
        tails::{TailsFileReader, TailsFileWriter},
        types::{
            AttributeNames, AttributeValues, CredentialDefinitionConfig,
            CredentialRevocationConfig, CredentialValues, DidValue, IssuanceType,
            PresentCredentials, RegistryType, SignatureType,
        },
        utils::encode_credential_attribute,
    };
    use std::collections::HashSet;

    let issuer = Issuer::setup();
    let origem = DidValue(issuer.indy_did.clone());
    let schema = indy_credx::issuer::create_schema(
        &origem,
        "CRLV",
        "1.0",
        AttributeNames::from(vec!["placa".to_string()]),
        None,
    )
    .unwrap();
    let (cred_def, cred_def_priv, proof) = indy_credx::issuer::create_credential_definition(
        &origem,
        &schema,
        "detran",
        SignatureType::CL,
        CredentialDefinitionConfig::new(true),
    )
    .unwrap();
    let dir = std::env::temp_dir().join(format!("tails-revogacao-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut tails = TailsFileWriter::new(Some(dir.to_string_lossy().to_string()));
    let (rev_def, rev_priv, rev_reg, _) = indy_credx::issuer::create_revocation_registry(
        &origem,
        &cred_def,
        "r1",
        RegistryType::CL_ACCUM,
        IssuanceType::ISSUANCE_BY_DEFAULT,
        10,
        &mut tails,
    )
    .unwrap();

    let mut holder = Holder::setup();
    let offer =
        indy_credx::issuer::create_credential_offer(schema.id(), &cred_def, &proof).unwrap();
    let req = holder.create_credential_request_with_cred_def(&offer, &cred_def);
    let valores = HashMap::from([(
        "placa".to_string(),
        AttributeValues {
            raw: "ABC1D23".to_string(),
            encoded: encode_credential_attribute("ABC1D23").unwrap(),
        },
    )]);
    let (mut credential, _, _) = indy_credx::issuer::create_credential(
        &cred_def,
        &cred_def_priv,
        &offer,
        &req,
        CredentialValues(valores),
        Some(CredentialRevocationConfig {
            reg_def: &rev_def,
            reg_def_private: &rev_priv,
            registry: &rev_reg,
            registry_idx: 1,
            registry_used: &HashSet::new(),
        }),
    )
    .unwrap();
    holder.store_credential_with_rev_reg(&mut credential, &cred_def, Some(&rev_def));

    // estado do titular a partir da lista como a rede guarda (nenhuma revogada)
    let lista = RevocationStatusList {
        issuer_id: DID::from("did:ethr:0x0"),
        rev_reg_def_id: RevocationRegistryDefinitionId::from("r1"),
        revocation_list: vec![0; 10],
        current_accumulator: crate::detran::acumulador(&rev_reg).unwrap(),
        timestamp: 100,
    };
    let delta = revogacao::delta_credx(&lista).unwrap();
    let hash = json!(rev_def)["value"]["tailsHash"]
        .as_str()
        .unwrap()
        .to_string();
    let estado = indy_credx::prover::create_or_update_revocation_state(
        TailsFileReader::new(dir.join(&hash)),
        &rev_def,
        &delta,
        1,
        100,
        None,
    )
    .unwrap();

    let request = serde_json::from_value(json!({
        "nonce": "1234567890", "name": "t", "version": "1.0",
        "requested_attributes": {"crlv": {"names": ["placa"]}},
        "requested_predicates": {},
        "non_revoked": {"to": 200}
    }))
    .unwrap();
    let mut present = PresentCredentials::new();
    present
        .add_credential(&credential, Some(100), Some(&estado))
        .add_requested_attribute("crlv", true);
    let prova = indy_credx::prover::create_presentation(
        &request,
        present,
        None,
        &holder.master_secret,
        &HashMap::from([(credential.schema_id.clone(), &schema)]),
        &HashMap::from([(credential.cred_def_id.clone(), &cred_def)]),
    )
    .unwrap();

    let rev_id = credential.rev_reg_id.clone().unwrap();
    let schemas = HashMap::from([(credential.schema_id.clone(), schema.clone())]);
    let cred_defs = HashMap::from([(
        credential.cred_def_id.clone(),
        serde_json::from_value(json!(cred_def)).unwrap(),
    )]);
    let rev_defs = HashMap::from([(
        rev_id.clone(),
        serde_json::from_value(json!(rev_def)).unwrap(),
    )]);
    let com = |registro| HashMap::from([(rev_id.clone(), HashMap::from([(100u64, registro)]))]);

    let antes = com(revogacao::registro_credx(&lista.current_accumulator).unwrap());
    assert_eq!(
        Verifier::verify_with(&request, &prova, &schemas, &cred_defs, &rev_defs, &antes),
        Ok(true)
    );

    let (revogado, _) =
        indy_credx::issuer::revoke_credential(&cred_def, &rev_def, &rev_priv, &rev_reg, 1).unwrap();
    let depois = com(revogado);
    assert_ne!(
        Verifier::verify_with(&request, &prova, &schemas, &cred_defs, &rev_defs, &depois),
        Ok(true)
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn delta_da_lista_da_rede() {
    use indy_besu_vdr::{RevocationRegistryDefinitionId, RevocationStatusList, DID};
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
        AttributeNames::from(vec!["placa".to_string()]),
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
    let dir = std::env::temp_dir().join(format!("tails-delta-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut tails = TailsFileWriter::new(Some(dir.to_string_lossy().to_string()));
    let (_, _, rev_reg, _) = indy_credx::issuer::create_revocation_registry(
        &origem,
        &cred_def,
        "r1",
        RegistryType::CL_ACCUM,
        IssuanceType::ISSUANCE_BY_DEFAULT,
        5,
        &mut tails,
    )
    .unwrap();
    std::fs::remove_dir_all(&dir).unwrap();

    let lista = RevocationStatusList {
        issuer_id: DID::from("did:ethr:0x0"),
        rev_reg_def_id: RevocationRegistryDefinitionId::from("r1"),
        // posicoes 0 e 3 revogadas na rede = indices 1 e 4 no indy-credx
        revocation_list: vec![1, 0, 0, 1, 0],
        current_accumulator: crate::detran::acumulador(&rev_reg).unwrap(),
        timestamp: 1,
    };
    let delta = json!(crate::revogacao::delta_credx(&lista).unwrap());
    let mut revogadas: Vec<u64> = delta["value"]["revoked"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_u64().unwrap())
        .collect();
    revogadas.sort();
    assert_eq!(revogadas, vec![1, 4]);
    assert_eq!(crate::revogacao::indice_na_rede(4), 3);
}

// assinatura EIP-191 igual a do cast wallet sign (mesma chave e mensagem) e
// recuperacao do did:ethr de quem assinou
#[test]
fn assinatura_do_nonce_com_a_chave_do_did() {
    use crate::assinatura::{assinar, signatario};
    let chave = "0x8f2a55949038a9610f50fb23b5883af3b4ecb3c3bb792cbcefbd1542c692be63";
    let nonce = "639042126041287657351896";
    let assinatura = assinar(chave, nonce).unwrap();
    assert_eq!(
        assinatura,
        "0xdf7404d79a8f66e2a83754f57426732eca30248e1bc353609f6718004388b82621fa7b0a4b507ed3ba67b6fb863aea333bfef7adb096bf2bb38fde67d45a7f5a1b"
    );
    assert_eq!(
        signatario(nonce, &assinatura).unwrap(),
        "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73"
    );
    assert_ne!(
        signatario("outro nonce", &assinatura).unwrap(),
        "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73"
    );
}

// verificacao idempotente: a mesma prova devolve a mesma resposta, outra prova
// para o mesmo pedido e recusada, e uma falha sem veredito devolve o pedido
#[test]
fn verificacao_idempotente() {
    use crate::pedidos::{resumo, Pedidos, Verificacao, VALIDADE_PEDIDO_SEG, VALIDADE_VEREDITO_SEG};

    let mut pedidos = Pedidos::default();
    let pedido = json!({"nonce": "1"});
    let prova = json!({"proof": {"b": 2, "a": 1}});
    let r = resumo(&prova, "0xassinatura");
    // as chaves fora de ordem dao o mesmo resumo; outra assinatura, outro
    assert_eq!(r, resumo(&json!({"proof": {"a": 1, "b": 2}}), "0xassinatura"));
    assert_ne!(r, resumo(&prova, "0xoutra"));

    pedidos.emitir("1", pedido.clone(), 100);
    let resposta = json!({"valida": true, "titular": "did:ethr:0xa1"});
    match pedidos.verificar("1", &r, 110).unwrap() {
        Verificacao::Nova { pedido: p, .. } => assert_eq!(p, pedido),
        outra => panic!("primeira verificacao deveria ser nova: {outra:?}"),
    }
    // outra thread com o mesmo pedido antes do veredito: espera
    assert!(matches!(pedidos.verificar("1", &r, 115).unwrap(), Verificacao::EmAndamento));
    pedidos.registrar("1", &r, resposta.clone(), 120);

    // mesma prova: mesma resposta, quantas vezes for
    for _ in 0..2 {
        match pedidos.verificar("1", &r, 130).unwrap() {
            Verificacao::Repetida(guardada) => assert_eq!(guardada, resposta),
            outra => panic!("deveria devolver o veredito guardado: {outra:?}"),
        }
    }
    // outra prova para o mesmo pedido
    let outra = resumo(&json!({"proof": {"a": 9}}), "0xassinatura");
    assert!(pedidos.verificar("1", &outra, 130).unwrap_err().contains("outra prova"));
    // o veredito vence
    assert!(pedidos
        .verificar("1", &r, 120 + VALIDADE_VEREDITO_SEG)
        .unwrap_err()
        .contains("desconhecido"));

    // falha sem veredito: o pedido volta e pode ser verificado de novo
    pedidos.emitir("2", json!({"nonce": "2"}), 200);
    let Verificacao::Nova { pedido: p, criado } = pedidos.verificar("2", &r, 210).unwrap() else {
        panic!("esperava a primeira verificacao")
    };
    assert!(matches!(pedidos.verificar("2", &r, 215).unwrap(), Verificacao::EmAndamento));
    pedidos.devolver("2", p, criado);
    assert!(matches!(pedidos.verificar("2", &r, 220).unwrap(), Verificacao::Nova { .. }));

    // pedido nao verificado expira
    pedidos.emitir("3", json!({"nonce": "3"}), 300);
    assert!(pedidos.verificar("3", &r, 300 + VALIDADE_PEDIDO_SEG).is_err());
}

// DID que nao resolve ou desativado e recusado na AuthN/Z: a emissao da nova
// CRLV, depois do pagamento, exige os DIDs ativos
#[test]
fn did_inativo() {
    use crate::verifier::motivo_did_inativo;
    let did = "did:ethr:0x627306090abab3a6e1400e9345bc60c78a8bef57";
    let resolvido = |v: serde_json::Value| -> indy_besu_vdr::DidDocumentWithMeta {
        serde_json::from_value(v).unwrap()
    };
    let documento = json!({"@context": "https://www.w3.org/ns/did/v1", "id": did, "verificationMethod": []});

    let ativo = resolvido(json!({
        "didDocument": documento,
        "didDocumentMetadata": {"deactivated": false},
        "didResolutionMetadata": {}
    }));
    assert_eq!(motivo_did_inativo(did, &ativo), None);

    let desativado = resolvido(json!({
        "didDocument": documento,
        "didDocumentMetadata": {"deactivated": true},
        "didResolutionMetadata": {}
    }));
    assert!(motivo_did_inativo(did, &desativado).unwrap().contains("desativado"));

    let invalido = resolvido(json!({
        "didDocumentMetadata": {},
        "didResolutionMetadata": {"error": "invalidDid"}
    }));
    assert!(motivo_did_inativo(did, &invalido).unwrap().contains("nao resolvido"));

    let sem_documento = resolvido(json!({"didDocumentMetadata": {}, "didResolutionMetadata": {}}));
    assert!(motivo_did_inativo(did, &sem_documento).unwrap().contains("sem documento"));
}

#[test]
fn falha_de_rpc_da_indy_besu_e_transitoria() {
    use crate::ledger::transitorio;
    assert!(transitorio(
        "DID did:ethr:0x1: Ledger Client: Unexpected error occurred: {\"code\":-32603,\"message\":\"Internal error\"}"
    ));
    assert!(transitorio("CredDef x: Ledger Client: Node is unreachable"));
    assert!(!transitorio("CredDef x: Contract: Invalid response data: not found"));
    assert!(!transitorio("pedido x desconhecido ou expirado"));
}

// o titular assina o nome do pedido (papel e placa) com o nonce: a mesma
// assinatura nao vale para outro veiculo nem para o nonce sozinho
#[test]
fn titular_assina_papel_placa_e_nonce() {
    use crate::assinatura::{assinar, signatario};
    let pedido = json!({"name": "transferencia-comprador ABC1D23", "nonce": "42"});
    let mensagem = Verifier::mensagem_do_titular(&pedido).unwrap();
    assert_eq!(mensagem, "Detran: transferencia-comprador ABC1D23\nnonce: 42");
    let outra = json!({"name": "transferencia-comprador XYZ9Z99", "nonce": "42"});
    assert_ne!(mensagem, Verifier::mensagem_do_titular(&outra).unwrap());

    let chave = "0x8f2a55949038a9610f50fb23b5883af3b4ecb3c3bb792cbcefbd1542c692be63";
    let did = "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73";
    let assinatura = assinar(chave, &mensagem).unwrap();
    assert_eq!(signatario(&mensagem, &assinatura).unwrap(), did);
    assert_ne!(signatario("42", &assinatura).unwrap(), did);
    assert!(Verifier::mensagem_do_titular(&json!({"nonce": "42"})).is_err());
}

// atestado: assinatura sobre o rotulo e os bytes exatos dos dados; qualquer
// alteracao (dados, assinatura ou chave) e recusada
#[test]
fn atestado_assinado_e_conferido() {
    use crate::atestado::{atestar, chave_publica, conferir, VALIDADE_SEG, VERSAO};
    use ed25519_dalek::SigningKey;

    let chave = SigningKey::from_bytes(&[7u8; 32]);
    let resposta = json!({
        "valida": true, "titular": "did:ethr:0xaa",
        "revelados": {"cnh": {"did_titular": "did:ethr:0xaa"}},
        "credDefs": [{"id": "cd", "hash": "0x01", "emissor": "did:ethr:0xdetran"}],
        "hashDocumento": "0x02",
    });
    let a = atestar(&chave, "comprador", "ABC1D23", "42", &resposta, 1000);
    let dados = conferir(&chave_publica(&chave), &a).unwrap();
    assert_eq!(dados["versao"], VERSAO);
    assert_eq!(dados["papel"], "comprador");
    assert_eq!(dados["placa"], "ABC1D23");
    assert_eq!(dados["nonce"], "42");
    assert_eq!(dados["titular"], resposta["titular"]);
    assert_eq!(dados["credDefs"], resposta["credDefs"]);
    assert_eq!(dados["expiraEm"], json!(1000 + VALIDADE_SEG));

    let mut adulterado = a.clone();
    adulterado["dados"] = json!(a["dados"].as_str().unwrap().replace("ABC1D23", "XYZ9Z99"));
    assert!(conferir(&chave_publica(&chave), &adulterado).is_err());
    // mesmo JSON com outra formatacao: outros bytes, assinatura nao confere
    let mut reformatado = a.clone();
    reformatado["dados"] = json!(serde_json::to_string_pretty(&dados).unwrap());
    assert!(conferir(&chave_publica(&chave), &reformatado).is_err());
    let outra = SigningKey::from_bytes(&[8u8; 32]);
    assert!(conferir(&chave_publica(&outra), &a).is_err());
}
