// Artefatos do Detran na indy_besu: DID, schemas CNH
// e CRLV, CredDefs com revogacao e um registro de revogacao por CredDef.

use crate::{issuer::Issuer, ledger::BesuLedger, trustee::Trustee};
use indy_besu_vdr::{
    Accumulator, AccumKey, DidDocAttribute, PublicKeyAttribute, PublicKeyPurpose, PublicKeyType,
    PublicKeys, RevocationRegistryDefinitionId, RevocationRegistryDefinitionValue,
    RevocationRegistryEntry, Role, DID,
};
use indy_credx::{
    tails::TailsFileWriter,
    types::{
        AttributeNames, CredentialDefinition, CredentialDefinitionConfig,
        CredentialDefinitionPrivate, CredentialKeyCorrectnessProof, DidValue, IssuanceType,
        RegistryType, RevocationRegistry, RevocationRegistryDefinition,
        RevocationRegistryDefinitionPrivate, Schema, SignatureType,
    },
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{env, fs, path::PathBuf};

// conta e DID legado do Detran (chaves de desenvolvimento)
const CHAVE_DETRAN: &str = "0xae6ae8e5ccbfb04590405997ee2d52d2b330726137b875053c36d94e974d162f";
const SEED_DETRAN: &str = "000000000000000000000000Detran01";

const VERSAO_SCHEMA: &str = "1.0";
const TAG_CRED_DEF: &str = "detran";
const TAG_REV_REG: &str = "r1";
// credenciais por registro de revogacao (tamanho do tails)
const MAX_CRED_NUM: u32 = 100;

// schemas do Detran: nome e atributos minimos (validade em AAAAMMDD)
pub const SCHEMAS: [(&str, [&str; 3]); 2] = [
    ("CNH", ["did_titular", "categoria", "validade"]),
    ("CRLV", ["did_titular", "placa", "validade"]),
];

// uma credencial do Detran: ids legados (indy-credx) e da indy_besu, objetos
// publicos e privados
#[derive(Serialize, Deserialize)]
pub struct ArtefatoCredencial {
    pub nome: String,
    pub schema_id_legado: String,
    pub schema_id: String,
    pub cred_def_id_legado: String,
    pub cred_def_id: String,
    pub rev_reg_id_legado: String,
    pub rev_reg_id: String,
    pub schema: Schema,
    pub cred_def: CredentialDefinition,
    pub cred_def_priv: CredentialDefinitionPrivate,
    pub correctness_proof: CredentialKeyCorrectnessProof,
    pub rev_reg_def: RevocationRegistryDefinition,
    pub rev_reg_def_priv: RevocationRegistryDefinitionPrivate,
    pub rev_reg: RevocationRegistry,
    // nome do arquivo tails em <dados>/tails (e o tailsLocation publicado)
    pub tails: String,
}

#[derive(Serialize, Deserialize)]
pub struct ArtefatosDetran {
    pub did: String,
    pub did_legado: String,
    pub conta: String,
    pub credenciais: Vec<ArtefatoCredencial>,
}

impl ArtefatosDetran {
    pub fn credencial(&self, nome: &str) -> Option<&ArtefatoCredencial> {
        self.credenciais.iter().find(|c| c.nome == nome)
    }
}

pub fn dados_dir() -> PathBuf {
    env::var("DETRAN_DADOS")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("dados"))
}

fn arquivo_artefatos() -> PathBuf {
    dados_dir().join("detran.json")
}

pub fn tails_dir() -> PathBuf {
    dados_dir().join("tails")
}

pub fn carregar() -> Result<ArtefatosDetran, String> {
    let path = arquivo_artefatos();
    let bz = fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_slice(&bz).map_err(|e| format!("{}: {e}", path.display()))
}

fn salvar(artefatos: &ArtefatosDetran) -> Result<PathBuf, String> {
    let path = arquivo_artefatos();
    fs::create_dir_all(dados_dir()).map_err(|e| e.to_string())?;
    let bz = serde_json::to_vec_pretty(artefatos).map_err(|e| e.to_string())?;
    fs::write(&path, bz).map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(path)
}

// emissor com a conta e o DID legado do Detran (DETRAN_PRIVATE_KEY e
// DETRAN_SEED trocam as chaves de desenvolvimento)
pub fn emissor() -> Issuer {
    let chave = env::var("DETRAN_PRIVATE_KEY").unwrap_or_else(|_| CHAVE_DETRAN.to_string());
    let seed = env::var("DETRAN_SEED").unwrap_or_else(|_| SEED_DETRAN.to_string());
    Issuer::setup_with_keys(Some(&chave), Some(&seed))
}

// true se os artefatos salvos estao publicados nesta rede
pub async fn publicados(ledger: &BesuLedger, artefatos: &ArtefatosDetran) -> bool {
    for c in &artefatos.credenciais {
        let id = indy_besu_vdr::CredentialDefinitionId::from(c.cred_def_id.as_str());
        if ledger.resolve_cred_def(&id).await.is_err() {
            return false;
        }
    }
    !artefatos.credenciais.is_empty()
}

// cria os artefatos, publica na indy_besu e salva em DETRAN_DADOS
pub async fn publicar(ledger: &BesuLedger) -> Result<ArtefatosDetran, String> {
    let trustee = Trustee::setup();
    let issuer = emissor();

    // tails de uma publicacao anterior (outra rede) nao servem mais
    if tails_dir().is_dir() {
        fs::remove_dir_all(tails_dir()).map_err(|e| e.to_string())?;
    }

    // DID: papel para publicar artefatos, mapeamento do DID legado e chave
    // ed25519 no documento
    trustee
        .assign_besu_role(ledger, &Role::Endorser, &issuer.account)
        .await;
    issuer.publish_did_mapping_to_besu(ledger).await;
    let chave = DidDocAttribute::PublicKey(PublicKeyAttribute {
        purpose: PublicKeyPurpose::VeriKey,
        type_: PublicKeyType::Ed25519VerificationKey2020,
        public_key_hex: None,
        public_key_base64: None,
        public_key_base58: Some(issuer.edkey.clone()),
        public_key_pem: None,
    });
    issuer.publish_did_attribute_to_besu(ledger, &chave).await;

    let mut credenciais = Vec::new();
    for (nome, atributos) in SCHEMAS {
        credenciais.push(publicar_credencial(ledger, &issuer, nome, &atributos).await?);
    }

    let artefatos = ArtefatosDetran {
        did: issuer.besu_did.clone(),
        did_legado: issuer.indy_did.clone(),
        conta: issuer.account.as_ref().to_string(),
        credenciais,
    };
    salvar(&artefatos)?;
    Ok(artefatos)
}

async fn publicar_credencial(
    ledger: &BesuLedger,
    issuer: &Issuer,
    nome: &str,
    atributos: &[&str],
) -> Result<ArtefatoCredencial, String> {
    let origem = DidValue(issuer.indy_did.clone());

    // objetos AnonCreds, criados localmente
    let schema = indy_credx::issuer::create_schema(
        &origem,
        nome,
        VERSAO_SCHEMA,
        AttributeNames::from(atributos.iter().map(|a| a.to_string()).collect::<Vec<_>>()),
        None,
    )
    .map_err(|e| e.to_string())?;
    let (cred_def, cred_def_priv, correctness_proof) =
        indy_credx::issuer::create_credential_definition(
            &origem,
            &schema,
            TAG_CRED_DEF,
            SignatureType::CL,
            CredentialDefinitionConfig::new(true),
        )
        .map_err(|e| e.to_string())?;
    fs::create_dir_all(tails_dir()).map_err(|e| e.to_string())?;
    let mut tails_writer = TailsFileWriter::new(Some(tails_dir().to_string_lossy().to_string()));
    let (rev_reg_def, rev_reg_def_priv, rev_reg, _) = indy_credx::issuer::create_revocation_registry(
        &origem,
        &cred_def,
        TAG_REV_REG,
        RegistryType::CL_ACCUM,
        IssuanceType::ISSUANCE_BY_DEFAULT,
        MAX_CRED_NUM,
        &mut tails_writer,
    )
    .map_err(|e| e.to_string())?;
    let RevocationRegistryDefinition::RevocationRegistryDefinitionV1(def) = &rev_reg_def;
    let tails = def.value.tails_hash.clone();

    // schema e CredDef na indy_besu, com os mapeamentos dos ids legados
    let schema_besu = indy_besu_vdr::Schema::from_indy_format(&schema, &issuer.besu_did)
        .map_err(|e| e.to_string())?;
    let schema_id = issuer.publish_schema_to_besu(ledger, &schema_besu).await;
    issuer
        .publish_id_mapping_to_besu(ledger, &schema.id().0, schema_id.as_ref())
        .await;

    let cred_def_besu = indy_besu_vdr::CredentialDefinition::from_indy_format(
        &cred_def,
        &issuer.besu_did,
        schema_id.as_ref(),
    )
    .map_err(|e| e.to_string())?;
    let cred_def_id = issuer.publish_cred_def_to_besu(ledger, &cred_def_besu).await;
    issuer
        .publish_id_mapping_to_besu(ledger, &cred_def.id().0, cred_def_id.as_ref())
        .await;

    // registro de revogacao no formato da indy_besu e entrada inicial com o
    // acumulador (emissao por padrao: todas as credenciais comecam ativas)
    let accum_key = json!(def.value.public_keys.accum_key);
    let rev_reg_besu = indy_besu_vdr::RevocationRegistryDefinition::new(
        DID::from(issuer.besu_did.as_str()),
        def.revoc_def_type.clone(),
        cred_def_id.clone(),
        TAG_REV_REG.to_string(),
        RevocationRegistryDefinitionValue {
            max_cred_num: def.value.max_cred_num,
            public_keys: PublicKeys {
                accum_key: AccumKey {
                    z: texto(&accum_key, "z")?,
                },
            },
            tails_hash: tails.clone(),
            tails_location: tails.clone(),
        },
    );
    let rev_reg_id = issuer.publish_rev_reg_def_to_besu(ledger, &rev_reg_besu).await;
    issuer
        .publish_id_mapping_to_besu(ledger, &def.id.0, rev_reg_id.as_ref())
        .await;
    issuer
        .publish_rev_reg_entry_to_besu(
            ledger,
            &RevocationRegistryEntry::new(
                rev_reg_id.clone(),
                DID::from(issuer.besu_did.as_str()),
                Accumulator::from(acumulador(&rev_reg)?.as_str()),
                None,
                None,
                None,
            ),
        )
        .await;

    Ok(ArtefatoCredencial {
        nome: nome.to_string(),
        schema_id_legado: schema.id().0.clone(),
        schema_id: schema_id.as_ref().to_string(),
        cred_def_id_legado: cred_def.id().0.clone(),
        cred_def_id: cred_def_id.as_ref().to_string(),
        rev_reg_id_legado: def.id.0.clone(),
        rev_reg_id: rev_reg_id.as_ref().to_string(),
        schema,
        cred_def,
        cred_def_priv,
        correctness_proof,
        rev_reg_def,
        rev_reg_def_priv,
        rev_reg,
        tails,
    })
}

// acumulador atual do registro de revogacao do indy-credx
pub fn acumulador(rev_reg: &RevocationRegistry) -> Result<String, String> {
    texto(&json!(rev_reg), "/value/accum")
}

fn texto(valor: &Value, caminho: &str) -> Result<String, String> {
    let ponteiro = if caminho.starts_with('/') {
        caminho.to_string()
    } else {
        format!("/{caminho}")
    };
    valor
        .pointer(&ponteiro)
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| format!("campo {caminho} ausente"))
}

// le da indy_besu cada artefato salvo e compara com os dados locais
pub async fn conferir(ledger: &BesuLedger, artefatos: &ArtefatosDetran) -> Result<Value, String> {
    let did = ledger.resolve_did(&artefatos.did).await?;
    let conta = indy_besu_vdr::Address::from(artefatos.conta.as_str());
    let papel = ledger.get_role(&conta).await?;
    let mapeado = ledger.get_did_mapping(&artefatos.did_legado).await?;

    let mut credenciais = Vec::new();
    for c in &artefatos.credenciais {
        let schema = ledger
            .resolve_schema(&indy_besu_vdr::SchemaId::from(c.schema_id.as_str()))
            .await?;
        let cred_def = ledger
            .resolve_cred_def(&indy_besu_vdr::CredentialDefinitionId::from(c.cred_def_id.as_str()))
            .await?;
        let rev_id = RevocationRegistryDefinitionId::from(c.rev_reg_id.as_str());
        let rev_reg_def = ledger.resolve_rev_reg_def(&rev_id).await?;
        let status = ledger.resolve_rev_status_list(&rev_id).await?;

        let revogadas = status.revocation_list.iter().filter(|s| **s != 0).count();
        credenciais.push(json!({
            "nome": c.nome,
            "schema": {
                "id": c.schema_id,
                "emissor": schema.issuer_id.as_ref(),
                "atributos": schema.attr_names,
            },
            "credDef": {
                "id": c.cred_def_id,
                "emissor": cred_def.issuer_id.as_ref(),
                "schema": cred_def.schema_id.as_ref(),
                "revogavel": cred_def.value.get("revocation").is_some(),
                "igualAoLocal": json!(cred_def.value) == json!(credx_valor(&c.cred_def)),
            },
            "registroRevogacao": {
                "id": c.rev_reg_id,
                "credDef": rev_reg_def.cred_def_id.as_ref(),
                "maxCredNum": rev_reg_def.value.max_cred_num,
                "tailsHash": rev_reg_def.value.tails_hash,
                "tailsLocal": tails_dir().join(&c.tails).is_file(),
                "revogadas": revogadas,
                "acumuladorIgualAoLocal": status.current_accumulator == acumulador(&c.rev_reg)?,
            },
            "mapeamentos": {
                "schema": mapeia(ledger, &c.schema_id_legado, &c.schema_id).await,
                "credDef": mapeia(ledger, &c.cred_def_id_legado, &c.cred_def_id).await,
                "registroRevogacao": mapeia(ledger, &c.rev_reg_id_legado, &c.rev_reg_id).await,
            },
        }));
    }

    Ok(json!({
        "did": artefatos.did,
        "papel": format!("{papel:?}"),
        "documento": did.did_document,
        "didLegado": artefatos.did_legado,
        "didLegadoMapeadoPara": mapeado,
        "credenciais": credenciais,
    }))
}

fn credx_valor(cred_def: &CredentialDefinition) -> Value {
    let CredentialDefinition::CredentialDefinitionV1(c) = cred_def;
    json!(c.value)
}

async fn mapeia(ledger: &BesuLedger, legado: &str, novo: &str) -> bool {
    matches!(ledger.get_resource_mapping(legado).await, Ok(id) if id.as_ref() == novo)
}
