// Artefatos do Detran na indy_besu: DID, schemas CNH
// e CRLV, CredDefs com revogacao e um registro de revogacao por CredDef.

use crate::{
    carteira::{agora, Carteira, CredencialGuardada},
    issuer::Issuer,
    ledger::BesuLedger,
    revogacao,
    trustee::Trustee,
};
use indy_besu_vdr::{
    AccumKey, Accumulator, DidDocAttribute, PublicKeyAttribute, PublicKeyPurpose, PublicKeyType,
    PublicKeys, RevocationRegistryDefinitionId, RevocationRegistryDefinitionValue,
    RevocationRegistryEntry, Role, DID,
};
use indy_credx::{
    tails::TailsFileWriter,
    types::{
        AttributeNames, AttributeValues, CredentialDefinition, CredentialDefinitionConfig,
        CredentialDefinitionPrivate, CredentialKeyCorrectnessProof, CredentialRevocationConfig,
        CredentialValues, DidValue, IssuanceType, RegistryType, RevocationRegistry,
        RevocationRegistryDefinition, RevocationRegistryDefinitionPrivate, Schema, SignatureType,
    },
    utils::encode_credential_attribute,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    env, fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

// conta e DID legado do Detran (chaves de desenvolvimento)
const CHAVE_DETRAN: &str = "0xae6ae8e5ccbfb04590405997ee2d52d2b330726137b875053c36d94e974d162f";
const SEED_DETRAN: &str = "000000000000000000000000Detran01";

const VERSAO_SCHEMA: &str = "1.0";
const TAG_CRED_DEF: &str = "detran";
const TAG_REV_REG: &str = "r1";
// credenciais por registro de revogacao (tamanho do tails, ~257 KB); vale para
// registros novos, o ja publicado guarda a capacidade com que foi criado
const MAX_CRED_NUM: u32 = 1000;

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
    #[serde(default)]
    pub emitidas: Vec<Emitida>,
}

// credencial emitida pelo Detran (o indice e a posicao no registro de revogacao)
// id da credencial no servico: <tipo>-<indice>, ex. CRLV-3
pub fn id_credencial(tipo: &str, indice: u32) -> String {
    format!("{tipo}-{indice}")
}

#[derive(Serialize, Deserialize)]
pub struct Emitida {
    pub indice: u32,
    pub carteira: String,
    pub valores: BTreeMap<String, String>,
    #[serde(default)]
    pub revogada: bool,
    // indice reservado ao titular, credencial ainda nao entregue na carteira
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub reservada: bool,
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

    fn credencial_mut(&mut self, nome: &str) -> Result<&mut ArtefatoCredencial, String> {
        self.credenciais
            .iter_mut()
            .find(|c| c.nome == nome)
            .ok_or_else(|| format!("credencial {nome} desconhecida (CNH ou CRLV)"))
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

// grava num temporario da mesma pasta e troca pelo rename: quem le ao mesmo
// tempo (servico e oraculo) ve o arquivo antigo ou o novo, nunca pela metade
pub fn gravar_atomico(path: &Path, bz: &[u8]) -> Result<(), String> {
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let nome = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| format!("{}: caminho sem nome", path.display()))?;
    let tmp = path.with_file_name(format!(
        "{nome}.{}-{}.tmp",
        std::process::id(),
        SEQ.fetch_add(1, Ordering::Relaxed)
    ));
    fs::write(&tmp, bz).map_err(|e| format!("{}: {e}", tmp.display()))?;
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("{}: {e}", path.display())
    })
}

// Trava entre processos (servico, oraculo e a CLI) para ler, alterar e gravar
// o detran.json e as carteiras: sem ela, uma gravacao apaga a do outro (ex.:
// uma CRLV emitida pelo servico durante a entrega do oraculo). Quem altera le o
// estado depois de travar; a trava solta ao sair do escopo ou se o processo cair.
pub struct Trava(#[allow(dead_code)] fs::File);

pub fn travar() -> Result<Trava, String> {
    travar_em(&dados_dir())
}

fn travar_em(dir: &Path) -> Result<Trava, String> {
    fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let path = dir.join("detran.lock");
    let arquivo = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    arquivo
        .lock()
        .map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(Trava(arquivo))
}

pub fn carregar() -> Result<ArtefatosDetran, String> {
    let path = arquivo_artefatos();
    let bz = fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_slice(&bz).map_err(|e| format!("{}: {e}", path.display()))
}

pub fn salvar(artefatos: &ArtefatosDetran) -> Result<PathBuf, String> {
    let path = arquivo_artefatos();
    fs::create_dir_all(dados_dir()).map_err(|e| e.to_string())?;
    let bz = serde_json::to_vec_pretty(artefatos).map_err(|e| e.to_string())?;
    gravar_atomico(&path, &bz)?;
    Ok(path)
}

// chave privada da conta do Detran (DETRAN_PRIVATE_KEY troca a de desenvolvimento)
pub fn chave_detran() -> String {
    env::var("DETRAN_PRIVATE_KEY").unwrap_or_else(|_| CHAVE_DETRAN.to_string())
}

// emissor com a conta e o DID legado do Detran (DETRAN_PRIVATE_KEY e
// DETRAN_SEED trocam as chaves de desenvolvimento)
pub fn emissor() -> Issuer {
    let chave = chave_detran();
    let seed = env::var("DETRAN_SEED").unwrap_or_else(|_| SEED_DETRAN.to_string());
    Issuer::setup_with_keys(Some(&chave), Some(&seed))
}

// true se os artefatos salvos estao publicados nesta rede; Err se a indy_besu
// falhou na consulta (erro transitorio), para nao confundir com "nao publicados"
pub async fn publicados(ledger: &BesuLedger, artefatos: &ArtefatosDetran) -> Result<bool, String> {
    for c in &artefatos.credenciais {
        let id = indy_besu_vdr::CredentialDefinitionId::from(c.cred_def_id.as_str());
        match ledger.resolve_cred_def(&id).await {
            Ok(_) => {}
            Err(e) if crate::ledger::transitorio(&e) => return Err(e),
            Err(_) => return Ok(false),
        }
    }
    Ok(!artefatos.credenciais.is_empty())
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
    let (rev_reg_def, rev_reg_def_priv, rev_reg, _) =
        indy_credx::issuer::create_revocation_registry(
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
    let cred_def_id = issuer
        .publish_cred_def_to_besu(ledger, &cred_def_besu)
        .await;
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
    let rev_reg_id = issuer
        .publish_rev_reg_def_to_besu(ledger, &rev_reg_besu)
        .await;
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
        emitidas: Vec::new(),
    })
}

// emite a credencial `tipo` para a carteira, com did_titular = DID da carteira
// e os demais atributos em `valores`. Na poc as duas pontas rodam juntas:
// oferta, pedido e credencial nao passam por um canal entre Detran e titular.
pub fn emitir(
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
    carteira: &mut Carteira,
    valores: &BTreeMap<String, String>,
) -> Result<u32, String> {
    let indice = reservar(artefatos, tipo, carteira, valores)?;
    entregar(artefatos, tipo, indice, carteira)?;
    Ok(indice)
}

// confere os atributos e reserva o proximo indice do registro ao titular, sem
// criar a credencial (entregar cria e guarda na carteira)
pub fn reservar(
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
    carteira: &Carteira,
    valores: &BTreeMap<String, String>,
) -> Result<u32, String> {
    let art = artefatos.credencial_mut(tipo)?;
    let atributos = SCHEMAS
        .iter()
        .find(|(nome, _)| *nome == tipo)
        .map(|(_, a)| a)
        .unwrap();
    let esperados: Vec<&str> = atributos
        .iter()
        .copied()
        .filter(|a| *a != "did_titular")
        .collect();
    let informados: Vec<&str> = valores.keys().map(String::as_str).collect();
    if esperados.iter().any(|a| !valores.contains_key(*a)) || informados.len() != esperados.len() {
        return Err(format!("{tipo} pede os atributos {}", esperados.join(", ")));
    }
    let validade = &valores["validade"];
    if validade.len() != 8 || validade.parse::<u32>().is_err() {
        return Err(format!("validade {validade} fora do formato AAAAMMDD"));
    }

    let indice = art.emitidas.len() as u32 + 1;
    let RevocationRegistryDefinition::RevocationRegistryDefinitionV1(def) = &art.rev_reg_def;
    let capacidade = def.value.max_cred_num;
    if indice > capacidade {
        return Err(format!(
            "registro de revogacao de {tipo} cheio ({capacidade})"
        ));
    }

    let mut brutos = valores.clone();
    brutos.insert("did_titular".to_string(), carteira.did.clone());
    art.emitidas.push(Emitida {
        indice,
        carteira: carteira.nome.clone(),
        valores: brutos,
        revogada: false,
        reservada: true,
    });
    salvar(artefatos)?;
    Ok(indice)
}

// cria a credencial reservada no `indice` e guarda na carteira do titular;
// idempotente (ja entregue ou ja na carteira so marca como entregue)
pub fn entregar(
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
    indice: u32,
    carteira: &mut Carteira,
) -> Result<(), String> {
    let art = artefatos.credencial_mut(tipo)?;
    let pos = art
        .emitidas
        .iter()
        .position(|e| e.indice == indice)
        .ok_or_else(|| format!("{tipo} {indice} nao foi reservada"))?;
    if !art.emitidas[pos].reservada {
        return Ok(());
    }
    if art.emitidas[pos].carteira != carteira.nome {
        return Err(format!(
            "{tipo} {indice} e da carteira {}, nao de {}",
            art.emitidas[pos].carteira, carteira.nome
        ));
    }

    let na_carteira = carteira
        .credenciais
        .iter()
        .any(|c| c.tipo == tipo && c.indice == indice);
    if !na_carteira {
        let offer = indy_credx::issuer::create_credential_offer(
            art.schema.id(),
            &art.cred_def,
            &art.correctness_proof,
        )
        .map_err(|e| e.to_string())?;
        let (request, metadata) = indy_credx::prover::create_credential_request(
            &DidValue(carteira.did_legado.clone()),
            &art.cred_def,
            &carteira.link_secret,
            "carteira",
            &offer,
        )
        .map_err(|e| e.to_string())?;

        let mut codificados = HashMap::new();
        for (nome, raw) in &art.emitidas[pos].valores {
            let encoded = encode_credential_attribute(raw).map_err(|e| e.to_string())?;
            codificados.insert(
                nome.clone(),
                AttributeValues {
                    raw: raw.clone(),
                    encoded,
                },
            );
        }

        let usados: HashSet<u32> = art
            .emitidas
            .iter()
            .map(|e| e.indice)
            .filter(|i| *i != indice)
            .collect();
        let (mut credencial, registro, _) = indy_credx::issuer::create_credential(
            &art.cred_def,
            &art.cred_def_priv,
            &offer,
            &request,
            CredentialValues(codificados),
            Some(CredentialRevocationConfig {
                reg_def: &art.rev_reg_def,
                reg_def_private: &art.rev_reg_def_priv,
                registry: &art.rev_reg,
                registry_idx: indice,
                registry_used: &usados,
            }),
        )
        .map_err(|e| e.to_string())?;
        // emissao por padrao: emitir nao muda o acumulador publicado
        if let Some(registro) = registro {
            if acumulador(&registro)? != acumulador(&art.rev_reg)? {
                return Err("a emissao mudou o acumulador do registro".to_string());
            }
        }
        indy_credx::prover::process_credential(
            &mut credencial,
            &metadata,
            &carteira.link_secret,
            &art.cred_def,
            Some(&art.rev_reg_def),
        )
        .map_err(|e| e.to_string())?;

        // a carteira primeiro: se cair antes de marcar, a proxima chamada so marca
        carteira.credenciais.push(CredencialGuardada {
            tipo: tipo.to_string(),
            indice,
            credencial,
        });
        carteira.salvar()?;
    }
    art.emitidas[pos].reservada = false;
    salvar(artefatos)?;
    Ok(())
}

// revoga a credencial `indice` de `tipo`: novo acumulador local e entrada na
// indy_besu com o acumulador anterior e o indice revogado
pub async fn revogar(
    ledger: &BesuLedger,
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
    indice: u32,
) -> Result<(), String> {
    let (novo, entrada) = entrada_revogacao(artefatos, tipo, &[indice])?;
    emissor()
        .publish_rev_reg_entry_to_besu(ledger, &entrada)
        .await;
    concluir_revogacao(artefatos, tipo, &[indice], &novo)
}

// novo acumulador e entrada da indy_besu que revoga os `indices` de uma vez (o
// acumulador anterior e o local, que tem de ser o da rede)
fn entrada_revogacao(
    artefatos: &ArtefatosDetran,
    tipo: &str,
    indices: &[u32],
) -> Result<(String, RevocationRegistryEntry), String> {
    let art = artefatos
        .credencial(tipo)
        .ok_or_else(|| format!("credencial {tipo} desconhecida (CNH ou CRLV)"))?;
    if indices.is_empty() {
        return Err(format!("nenhuma {tipo} a revogar"));
    }
    let mut registro = art.rev_reg.clone();
    for (n, indice) in indices.iter().enumerate() {
        if indices[..n].contains(indice) {
            return Err(format!("{tipo} {indice} repetida na revogacao"));
        }
        let emitida = art
            .emitidas
            .iter()
            .find(|e| e.indice == *indice)
            .ok_or_else(|| format!("{tipo} {indice} nao foi emitida"))?;
        if emitida.revogada {
            return Err(format!("{tipo} {indice} ja revogada"));
        }
        (registro, _) = indy_credx::issuer::revoke_credential(
            &art.cred_def,
            &art.rev_reg_def,
            &art.rev_reg_def_priv,
            &registro,
            *indice,
        )
        .map_err(|e| e.to_string())?;
    }
    let novo = acumulador(&registro)?;
    let entrada = RevocationRegistryEntry::new(
        RevocationRegistryDefinitionId::from(art.rev_reg_id.as_str()),
        DID::from(artefatos.did.as_str()),
        Accumulator::from(novo.as_str()),
        Some(Accumulator::from(acumulador(&art.rev_reg)?.as_str())),
        None,
        Some(
            indices
                .iter()
                .map(|i| revogacao::indice_na_rede(*i))
                .collect(),
        ),
    );
    Ok((novo, entrada))
}

// grava a revogacao ja publicada: novo acumulador e credenciais revogadas
pub fn concluir_revogacao(
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
    indices: &[u32],
    novo_acumulador: &str,
) -> Result<(), String> {
    let art = artefatos.credencial_mut(tipo)?;
    art.rev_reg = revogacao::registro_credx(novo_acumulador)?;
    for e in art.emitidas.iter_mut() {
        if indices.contains(&e.indice) {
            e.revogada = true;
        }
    }
    salvar(artefatos)?;
    Ok(())
}

// entrada de revogacao assinada pelo DID do Detran, para outro contrato (o
// DetranEmissor) publicar com createRevocationRegistryEntrySigned
#[derive(Debug, Clone)]
pub struct RevogacaoAssinada {
    pub indices: Vec<u32>,
    // dono do DID do Detran (0x...)
    pub identidade: String,
    pub v: u8,
    pub r: Vec<u8>,
    pub s: Vec<u8>,
    // keccak256 do id do registro de revogacao
    pub id_registro: Vec<u8>,
    pub emissor_id: String,
    // entrada (JSON) como o registro recebe
    pub entrada: Vec<u8>,
    // acumulador depois da revogacao, gravado quando a transacao confirmar
    pub novo_acumulador: String,
}

// monta e assina a entrada que revoga os `indices` (uma entrada para o lote);
// os dados de endosso do VDR conferem o acumulador anterior contra a rede e dao
// o hash a assinar
pub async fn revogacao_assinada(
    ledger: &BesuLedger,
    artefatos: &ArtefatosDetran,
    tipo: &str,
    indices: &[u32],
) -> Result<RevogacaoAssinada, String> {
    let (novo_acumulador, entrada) = entrada_revogacao(artefatos, tipo, indices)?;
    let dados =
        indy_besu_vdr::revocation_registry::build_create_revocation_registry_entry_endorsing_data(
            &ledger.client,
            &entrada,
        )
        .await
        .map_err(|e| format!("entrada de revogacao de {tipo} {indices:?}: {e}"))?;

    let detran = emissor();
    if !dados
        .from
        .as_ref()
        .eq_ignore_ascii_case(detran.account.as_ref())
    {
        return Err(format!(
            "o DID {} nao e da conta do Detran {}",
            artefatos.did,
            detran.account.as_ref()
        ));
    }
    let hash = dados.get_signing_bytes().map_err(|e| e.to_string())?;
    let assinatura = detran
        .besu_wallet
        .signer
        .sign(&hash, detran.account.as_ref())
        .map_err(|e| e.to_string())?;

    use indy_besu_vdr::ContractParam as P;
    let (id_registro, emissor_id, bytes) = match dados.params.as_slice() {
        [P::FixedBytes(id), P::String(emissor), P::Bytes(entrada)] => {
            (id.clone(), emissor.clone(), entrada.clone())
        }
        outros => return Err(format!("dados de endosso inesperados: {outros:?}")),
    };
    Ok(RevogacaoAssinada {
        indices: indices.to_vec(),
        identidade: dados.from.as_ref().to_string(),
        v: assinatura.recovery_id as u8 + 27,
        r: assinatura.signature[..32].to_vec(),
        s: assinatura.signature[32..].to_vec(),
        id_registro,
        emissor_id,
        entrada: bytes,
        novo_acumulador,
    })
}

// acerta o acumulador e as revogadas locais com a rede (a rede manda): cobre a
// queda entre uma revogacao publicada e a gravacao local. true se mudou algo
pub async fn sincronizar_revogacao(
    ledger: &BesuLedger,
    artefatos: &mut ArtefatosDetran,
    tipo: &str,
) -> Result<bool, String> {
    let rev_reg_id = artefatos
        .credencial(tipo)
        .ok_or_else(|| format!("credencial {tipo} desconhecida (CNH ou CRLV)"))?
        .rev_reg_id
        .clone();
    // registro sem nenhuma entrada na rede: nada revogado
    let Some(lista) = ledger.status_revogacao(&rev_reg_id).await? else {
        return Ok(false);
    };
    let art = artefatos.credencial_mut(tipo)?;
    let mut mudou = false;
    if acumulador(&art.rev_reg)? != lista.current_accumulator {
        art.rev_reg = revogacao::registro_credx(&lista.current_accumulator)?;
        mudou = true;
    }
    for e in art.emitidas.iter_mut() {
        let revogada = lista
            .revocation_list
            .get(revogacao::indice_na_rede(e.indice) as usize)
            .is_some_and(|estado| *estado != 0);
        if e.revogada != revogada {
            e.revogada = revogada;
            mudou = true;
        }
    }
    if mudou {
        salvar(artefatos)?;
    }
    Ok(mudou)
}

// keccak256 do documento do DID resolvido na indy_besu (JSON sem espacos)
pub async fn hash_documento(ledger: &BesuLedger, did: &str) -> Result<String, String> {
    let resolvido = ledger.resolve_did(did).await?;
    let documento = resolvido
        .did_document
        .ok_or_else(|| format!("DID {did} sem documento"))?;
    let bz = serde_json::to_vec(&documento).map_err(|e| e.to_string())?;
    Ok(format!(
        "0x{}",
        crate::assinatura::hex(&crate::assinatura::keccak(&bz))
    ))
}

// data de hoje em AAAAMMDD (UTC), ou HOJE se definido
pub fn hoje() -> u32 {
    if let Some(h) = env::var("HOJE").ok().and_then(|h| h.parse().ok()) {
        return h;
    }
    // dias desde 1970-01-01 -> data civil (algoritmo de H. Hinnant)
    let z = (agora() / 86_400) as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let dia = doy - (153 * mp + 2) / 5 + 1;
    let mes = if mp < 10 { mp + 3 } else { mp - 9 };
    let ano = yoe + era * 400 + i64::from(mes <= 2);
    (ano * 10_000 + mes * 100 + dia) as u32
}

// pedido de prova do vendedor: CNH e CRLV da placa, as duas do Detran,
// validas hoje e nao revogadas; revela o DID das duas e a placa
pub fn pedido_vendedor(artefatos: &ArtefatosDetran, placa: &str) -> Result<Value, String> {
    let placa = placa_do_pedido(placa)?;
    let cnh = restricao(artefatos, "CNH", None)?;
    let crlv = restricao(artefatos, "CRLV", Some(placa))?;
    pedido(
        &format!("transferencia-vendedor {placa}"),
        json!({
            "cnh": {"names": ["did_titular"], "restrictions": [cnh]},
            "crlv": {"names": ["did_titular", "placa"], "restrictions": [crlv]},
        }),
        json!({
            "cnh_validade": validade(&cnh),
            "crlv_validade": validade(&crlv),
        }),
    )
}

// pedido de prova do comprador: CNH do Detran valida hoje e nao revogada. A
// placa vai no nome do pedido: o comprador assina o nome com o nonce
// (Verifier::mensagem_do_titular), entao a prova vale so para este veiculo
pub fn pedido_comprador(artefatos: &ArtefatosDetran, placa: &str) -> Result<Value, String> {
    let placa = placa_do_pedido(placa)?;
    let cnh = restricao(artefatos, "CNH", None)?;
    pedido(
        &format!("transferencia-comprador {placa}"),
        json!({"cnh": {"names": ["did_titular"], "restrictions": [cnh]}}),
        json!({"cnh_validade": validade(&cnh)}),
    )
}

// placa sem espacos nem separadores: vai no nome do pedido e no veredito
fn placa_do_pedido(placa: &str) -> Result<&str, String> {
    if placa.is_empty() || placa.len() > 16 || !placa.chars().all(|c| c.is_ascii_alphanumeric()) {
        return Err(format!("placa invalida: {placa:?}"));
    }
    Ok(placa)
}

fn restricao(
    artefatos: &ArtefatosDetran,
    tipo: &str,
    placa: Option<&str>,
) -> Result<Value, String> {
    let art = artefatos
        .credencial(tipo)
        .ok_or_else(|| format!("credencial {tipo} desconhecida"))?;
    let mut r = json!({"cred_def_id": art.cred_def_id_legado});
    if let Some(placa) = placa {
        r["attr::placa::value"] = json!(placa);
    }
    Ok(r)
}

fn validade(restricao: &Value) -> Value {
    json!({"name": "validade", "p_type": ">=", "p_value": hoje(), "restrictions": [restricao]})
}

// nonce novo a cada pedido; nao revogada ate agora
fn pedido(nome: &str, atributos: Value, predicados: Value) -> Result<Value, String> {
    let nonce = indy_credx::verifier::generate_nonce().map_err(|e| e.to_string())?;
    Ok(json!({
        "name": nome,
        "version": "1.0",
        "nonce": nonce,
        "requested_attributes": atributos,
        "requested_predicates": predicados,
        "non_revoked": {"to": agora()},
    }))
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
            .resolve_cred_def(&indy_besu_vdr::CredentialDefinitionId::from(
                c.cred_def_id.as_str(),
            ))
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

#[cfg(test)]
mod testes {
    use super::*;
    use std::{thread, time::Duration};

    // varias threads (cada uma com o seu arquivo aberto, como processos
    // diferentes) fazem ler-alterar-gravar num contador: com a trava nenhuma
    // gravacao se perde
    #[test]
    fn trava_serializa_ler_alterar_gravar() {
        let dir = env::temp_dir().join(format!("detran-trava-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let contador = dir.join("contador.json");
        gravar_atomico(&contador, b"0").unwrap();
        let threads: Vec<_> = (0..8)
            .map(|_| {
                let (dir, contador) = (dir.clone(), contador.clone());
                thread::spawn(move || {
                    for _ in 0..5 {
                        let _trava = travar_em(&dir).unwrap();
                        let n: u32 = serde_json::from_slice(&fs::read(&contador).unwrap()).unwrap();
                        thread::sleep(Duration::from_millis(2));
                        gravar_atomico(&contador, (n + 1).to_string().as_bytes()).unwrap();
                    }
                })
            })
            .collect();
        for t in threads {
            t.join().unwrap();
        }
        let n: u32 = serde_json::from_slice(&fs::read(&contador).unwrap()).unwrap();
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(n, 40);
    }
}
