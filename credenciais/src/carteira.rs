// Carteiras de teste: DID did:ethr (com a chave), link secret e as
// credenciais recebidas, em <dados>/carteiras/<nome>.json. Gera as provas para
// um pedido de prova, com a prova de nao revogacao lida da indy_besu.

use crate::{
    assinatura,
    detran::{dados_dir, gravar_atomico, id_credencial, tails_dir},
    ledger::BesuLedger,
    revogacao,
    wallet::{BesuWallet, IndyWallet},
};
use indy_besu_vdr::DID;
use indy_credx::{
    tails::TailsFileReader,
    types::{
        Credential, CredentialDefinition, CredentialDefinitionId, CredentialRevocationState,
        LinkSecret, PresentCredentials, Presentation, PresentationRequest, Schema, SchemaId,
    },
};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    sync::Mutex,
    time::{SystemTime, UNIX_EPOCH},
};

#[derive(Serialize, Deserialize)]
pub struct CredencialGuardada {
    // CNH ou CRLV
    pub tipo: String,
    // indice no registro de revogacao
    pub indice: u32,
    pub credencial: Credential,
}

#[derive(Serialize)]
pub struct CredencialUsada {
    pub id: String,
    pub tipo: String,
    pub indice: u32,
}

#[derive(Serialize, Deserialize)]
pub struct Carteira {
    pub nome: String,
    pub did: String,
    // chave privada da conta do did:ethr (desenvolvimento: guardada em claro)
    pub chave: String,
    // DID no formato do indy-credx, usado so no pedido de credencial
    pub did_legado: String,
    pub link_secret: LinkSecret,
    #[serde(default)]
    pub credenciais: Vec<CredencialGuardada>,
}

fn pasta() -> PathBuf {
    dados_dir().join("carteiras")
}

fn arquivo(nome: &str) -> PathBuf {
    pasta().join(format!("{nome}.json"))
}

fn ler(path: &Path) -> Result<Carteira, String> {
    let bz = fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_slice(&bz).map_err(|e| format!("{}: {e}", path.display()))
}

// nomes das carteiras de uma pasta, em ordem
fn nomes_em(dir: &Path) -> Result<Vec<String>, String> {
    if !dir.is_dir() {
        return Ok(Vec::new());
    }
    let mut nomes: Vec<String> = fs::read_dir(dir)
        .map_err(|e| e.to_string())?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter_map(|n| n.strip_suffix(".json").map(str::to_string))
        .collect();
    nomes.sort();
    Ok(nomes)
}

// Indice DID -> nome das carteiras de uma pasta, para achar a carteira de um
// titular sem ler e desserializar todas (cada uma guarda as credenciais
// inteiras). A carteira achada pelo indice e conferida ao carregar (o DID tem
// de bater); se o DID falta ou nao bate (carteira nova, recriada ou apagada), o
// indice e refeito lendo so o DID de cada arquivo. Vale a mesma regra da busca
// em todas: a primeira carteira, por nome, com o DID.
struct Indice {
    dir: PathBuf,
    nomes: HashMap<String, String>,
    refeito: u32,
}

#[derive(Deserialize)]
struct SoDid {
    did: String,
}

impl Indice {
    fn refazer(&mut self) -> Result<(), String> {
        let mut nomes = HashMap::new();
        for nome in nomes_em(&self.dir)? {
            let path = self.dir.join(format!("{nome}.json"));
            let bz = fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
            let c: SoDid =
                serde_json::from_slice(&bz).map_err(|e| format!("{}: {e}", path.display()))?;
            nomes.entry(c.did.to_ascii_lowercase()).or_insert(nome);
        }
        self.nomes = nomes;
        self.refeito += 1;
        Ok(())
    }
}

// um indice por processo (servico e oraculo), da pasta de carteiras atual
static INDICE: Mutex<Option<Indice>> = Mutex::new(None);

// nome da carteira do DID no indice da pasta; refazer: le os DIDs de novo antes
fn nome_no_indice(
    indice: &Mutex<Option<Indice>>,
    dir: &Path,
    did: &str,
    refazer: bool,
) -> Result<Option<String>, String> {
    let mut guarda = indice.lock().unwrap_or_else(|e| e.into_inner());
    let atual = match guarda.take() {
        Some(i) if i.dir == dir => i,
        _ => Indice {
            dir: dir.to_path_buf(),
            nomes: HashMap::new(),
            refeito: 0,
        },
    };
    let i = guarda.insert(atual);
    if refazer {
        i.refazer()?;
    }
    Ok(i.nomes.get(&did.to_ascii_lowercase()).cloned())
}

// carteira com o DID (sem diferenciar maiusculas), ou None. A carteira e lida
// fora da trava do indice
fn buscar_em(
    indice: &Mutex<Option<Indice>>,
    dir: &Path,
    did: &str,
) -> Result<Option<Carteira>, String> {
    let carregar = |nome: &str| {
        ler(&dir.join(format!("{nome}.json")))
            .ok()
            .filter(|c| c.did.eq_ignore_ascii_case(did))
    };
    if let Some(c) = nome_no_indice(indice, dir, did, false)?
        .as_deref()
        .and_then(carregar)
    {
        return Ok(Some(c));
    }
    Ok(nome_no_indice(indice, dir, did, true)?
        .as_deref()
        .and_then(carregar))
}

pub fn agora() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("relogio do sistema anterior ao Unix epoch")
        .as_secs()
}

impl Carteira {
    // carteira nova com um did:ethr novo
    pub fn nova(nome: &str) -> Result<Carteira, String> {
        if arquivo(nome).exists() {
            return Err(format!(
                "carteira {nome} ja existe em {}",
                arquivo(nome).display()
            ));
        }
        let mut chave = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut chave);
        let chave: String = chave.iter().map(|b| format!("{b:02x}")).collect();
        let conta = BesuWallet::new(Some(&chave)).account;
        let carteira = Carteira {
            nome: nome.to_string(),
            did: DID::build("ethr", None, conta.as_ref())
                .as_ref()
                .to_string(),
            chave: format!("0x{chave}"),
            did_legado: IndyWallet::new(None).did,
            link_secret: indy_credx::prover::create_link_secret().map_err(|e| e.to_string())?,
            credenciais: Vec::new(),
        };
        carteira.salvar()?;
        Ok(carteira)
    }

    // carteira nova no lugar de uma que sobrou de outra rede (com credenciais que
    // nao valem nesta): apaga a anterior, se houver, e cria outra com o mesmo nome
    pub fn recriar(nome: &str) -> Result<Carteira, String> {
        let path = arquivo(nome);
        if path.exists() {
            fs::remove_file(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        }
        Carteira::nova(nome)
    }

    // todas as carteiras de <dados>/carteiras, por nome
    pub fn listar() -> Result<Vec<Carteira>, String> {
        nomes_em(&pasta())?
            .iter()
            .map(|n| Carteira::carregar(n))
            .collect()
    }

    // carteira do titular pelo DID, pelo indice (sem ler todas)
    pub fn do_did(did: &str) -> Result<Option<Carteira>, String> {
        buscar_em(&INDICE, &pasta(), did)
    }

    pub fn existe(nome: &str) -> bool {
        arquivo(nome).exists()
    }

    pub fn carregar(nome: &str) -> Result<Carteira, String> {
        let path = arquivo(nome);
        let bz = fs::read(&path)
            .map_err(|e| format!("{}: {e} (carteira nova {nome}?)", path.display()))?;
        serde_json::from_slice(&bz).map_err(|e| format!("{}: {e}", path.display()))
    }

    pub fn salvar(&self) -> Result<(), String> {
        let path = arquivo(&self.nome);
        fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
        let bz = serde_json::to_vec_pretty(self).map_err(|e| e.to_string())?;
        gravar_atomico(&path, &bz)
    }

    // credenciais guardadas sem a assinatura: tipo, indice e valores
    pub fn resumo(&self) -> Value {
        let credenciais: Vec<Value> = self
            .credenciais
            .iter()
            .map(|c| {
                let valores: BTreeMap<&String, &String> = c
                    .credencial
                    .values
                    .0
                    .iter()
                    .map(|(k, v)| (k, &v.raw))
                    .collect();
                serde_json::json!({
                    "id": id_credencial(&c.tipo, c.indice),
                    "tipo": c.tipo,
                    "indice": c.indice,
                    "valores": valores,
                })
            })
            .collect();
        // conta na XRPLEVM: o endereco do did:ethr
        let conta = crate::pagamento::conta_do_did(&self.did).ok();
        serde_json::json!({"nome": self.nome, "did": self.did, "conta": conta, "credenciais": credenciais})
    }

    // prova para o pedido: cada item usa a primeira credencial que atende as
    // restricoes (e o predicado); a nao revogacao usa a lista mais recente.
    // Devolve tambem as credenciais usadas (so a carteira sabe quais foram).
    pub async fn provar(
        &self,
        ledger: &BesuLedger,
        pedido: &Value,
    ) -> Result<(Presentation, Vec<CredencialUsada>), String> {
        let request: PresentationRequest =
            serde_json::from_value(pedido.clone()).map_err(|e| format!("pedido de prova: {e}"))?;

        // prova de nao revogacao: estado na ultima entrada ate o fim do intervalo
        let ate = pedido
            .pointer("/non_revoked/to")
            .and_then(Value::as_u64)
            .unwrap_or_else(agora);
        let pede_revogacao = pedido.get("non_revoked").is_some_and(|v| !v.is_null());
        let mut revogadas = HashSet::new();
        if pede_revogacao {
            for i in 0..self.credenciais.len() {
                if self.revogada(ledger, i, ate).await? {
                    revogadas.insert(i);
                }
            }
        }

        // credencial escolhida para cada item: indice na carteira -> itens
        let mut usos: BTreeMap<usize, (Vec<String>, Vec<String>)> = BTreeMap::new();
        for (referente, item) in objeto(pedido, "requested_attributes") {
            let i = self
                .escolher(item, None, &revogadas)
                .ok_or_else(|| sem_credencial(referente))?;
            usos.entry(i).or_default().0.push(referente.clone());
        }
        for (referente, item) in objeto(pedido, "requested_predicates") {
            let i = self
                .escolher(item, Some(item), &revogadas)
                .ok_or_else(|| sem_credencial(referente))?;
            usos.entry(i).or_default().1.push(referente.clone());
        }

        let mut estados: HashMap<usize, (u64, CredentialRevocationState)> = HashMap::new();
        if pede_revogacao {
            for &i in usos.keys() {
                if let Some(estado) = self.estado_de_revogacao(ledger, i, ate).await? {
                    estados.insert(i, estado);
                }
            }
        }

        let mut schemas: HashMap<SchemaId, Schema> = HashMap::new();
        let mut cred_defs: HashMap<CredentialDefinitionId, CredentialDefinition> = HashMap::new();
        for &i in usos.keys() {
            let c = &self.credenciais[i].credencial;
            if !schemas.contains_key(&c.schema_id) {
                schemas.insert(c.schema_id.clone(), ledger.get_schema(&c.schema_id).await?);
            }
            if !cred_defs.contains_key(&c.cred_def_id) {
                cred_defs.insert(
                    c.cred_def_id.clone(),
                    ledger.get_cred_def(&c.cred_def_id).await?,
                );
            }
        }

        let mut present = PresentCredentials::new();
        for (i, (atributos, predicados)) in &usos {
            let estado = estados.get(i);
            let mut add = present.add_credential(
                &self.credenciais[*i].credencial,
                estado.map(|(t, _)| *t),
                estado.map(|(_, s)| s),
            );
            for referente in atributos {
                add.add_requested_attribute(referente.clone(), true);
            }
            for referente in predicados {
                add.add_requested_predicate(referente.clone());
            }
        }

        let schema_refs: HashMap<SchemaId, &Schema> =
            schemas.iter().map(|(k, v)| (k.clone(), v)).collect();
        let cred_def_refs: HashMap<CredentialDefinitionId, &CredentialDefinition> =
            cred_defs.iter().map(|(k, v)| (k.clone(), v)).collect();
        let prova = indy_credx::prover::create_presentation(
            &request,
            present,
            None,
            &self.link_secret,
            &schema_refs,
            &cred_def_refs,
        )
        .map_err(|e| format!("prova: {e}"))?;
        let usadas = usos
            .keys()
            .map(|&i| CredencialUsada {
                id: id_credencial(&self.credenciais[i].tipo, self.credenciais[i].indice),
                tipo: self.credenciais[i].tipo.clone(),
                indice: self.credenciais[i].indice,
            })
            .collect();
        Ok((prova, usadas))
    }

    // assinatura do pedido (Verifier::mensagem_do_titular) com a chave do DID
    // da carteira: prova de controle do DID e consentimento do titular
    pub fn assinar(&self, mensagem: &str) -> Result<String, String> {
        assinatura::assinar(&self.chave, mensagem)
    }

    // indice da primeira credencial nao revogada que atende as restricoes do item
    fn escolher(
        &self,
        item: &Value,
        predicado: Option<&Value>,
        revogadas: &HashSet<usize>,
    ) -> Option<usize> {
        let restricoes = item.get("restrictions").and_then(Value::as_array);
        self.credenciais.iter().enumerate().position(|(i, c)| {
            if revogadas.contains(&i) {
                return false;
            }
            let atende = match restricoes {
                Some(lista) => lista.iter().any(|r| atende_restricao(&c.credencial, r)),
                None => true,
            };
            let nomes = nomes_do_item(item);
            let tem_atributos = nomes.iter().all(|n| c.credencial.values.0.contains_key(n));
            atende && tem_atributos && predicado.map_or(true, |p| satisfaz(&c.credencial, p))
        })
    }

    // true se a credencial aparece revogada na lista da rede ate `ate`
    async fn revogada(&self, ledger: &BesuLedger, i: usize, ate: u64) -> Result<bool, String> {
        let guardada = &self.credenciais[i];
        let Some(rev_reg_id) = &guardada.credencial.rev_reg_id else {
            return Ok(false);
        };
        let lista = ledger.get_rev_status(&rev_reg_id.0, ate).await?;
        let posicao = revogacao::indice_na_rede(guardada.indice) as usize;
        Ok(lista.revocation_list.get(posicao).is_some_and(|s| *s != 0))
    }

    // estado de revogacao da credencial, ou None se ela nao e revogavel
    async fn estado_de_revogacao(
        &self,
        ledger: &BesuLedger,
        i: usize,
        ate: u64,
    ) -> Result<Option<(u64, CredentialRevocationState)>, String> {
        let guardada = &self.credenciais[i];
        let c = &guardada.credencial;
        let Some(rev_reg_id) = &c.rev_reg_id else {
            return Ok(None);
        };
        let lista = ledger.get_rev_status(&rev_reg_id.0, ate).await?;
        let def = ledger
            .get_rev_reg_def(&rev_reg_id.0, &c.cred_def_id.0)
            .await?;
        let delta = revogacao::delta_credx(&lista)?;
        let indy_credx::types::RevocationRegistryDefinition::RevocationRegistryDefinitionV1(v1) =
            &def;
        // tails publicado pelo Detran (na poc, lido da pasta de dados)
        let tails = TailsFileReader::new(tails_dir().join(&v1.value.tails_location));
        let estado = indy_credx::prover::create_or_update_revocation_state(
            tails,
            &def,
            &delta,
            guardada.indice,
            lista.timestamp,
            None,
        )
        .map_err(|e| format!("estado de revogacao: {e}"))?;
        Ok(Some((lista.timestamp, estado)))
    }
}

fn objeto<'a>(pedido: &'a Value, campo: &str) -> Vec<(&'a String, &'a Value)> {
    pedido
        .get(campo)
        .and_then(Value::as_object)
        .map(|m| m.iter().collect())
        .unwrap_or_default()
}

fn sem_credencial(referente: &str) -> String {
    format!(
        "nenhuma credencial valida e nao revogada da carteira atende ao item {referente} do pedido"
    )
}

fn nomes_do_item(item: &Value) -> Vec<String> {
    if let Some(nome) = item.get("name").and_then(Value::as_str) {
        return vec![nome.to_string()];
    }
    item.get("names")
        .and_then(Value::as_array)
        .map(|l| {
            l.iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

// restricoes aceitas: cred_def_id e attr::<nome>::value (todas precisam valer)
fn atende_restricao(c: &Credential, restricao: &Value) -> bool {
    let Some(campos) = restricao.as_object() else {
        return false;
    };
    campos.iter().all(|(chave, valor)| {
        let esperado = valor.as_str().unwrap_or_default();
        if chave == "cred_def_id" {
            return c.cred_def_id.0 == esperado;
        }
        match chave
            .strip_prefix("attr::")
            .and_then(|r| r.strip_suffix("::value"))
        {
            Some(nome) => c.values.0.get(nome).is_some_and(|v| v.raw == esperado),
            None => false,
        }
    })
}

fn satisfaz(c: &Credential, predicado: &Value) -> bool {
    let nome = predicado
        .get("name")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let alvo = predicado
        .get("p_value")
        .and_then(Value::as_i64)
        .unwrap_or_default();
    let Some(valor) = c.values.0.get(nome).and_then(|v| v.raw.parse::<i64>().ok()) else {
        return false;
    };
    match predicado.get("p_type").and_then(Value::as_str) {
        Some(">=") => valor >= alvo,
        Some(">") => valor > alvo,
        Some("<=") => valor <= alvo,
        Some("<") => valor < alvo,
        _ => false,
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use std::env;

    fn gravar(dir: &Path, nome: &str, did: &str) {
        let c = Carteira {
            nome: nome.to_string(),
            did: did.to_string(),
            chave: String::new(),
            did_legado: String::new(),
            link_secret: indy_credx::prover::create_link_secret().unwrap(),
            credenciais: Vec::new(),
        };
        let bz = serde_json::to_vec(&c).unwrap();
        gravar_atomico(&dir.join(format!("{nome}.json")), &bz).unwrap();
    }

    fn achar(indice: &Mutex<Option<Indice>>, dir: &Path, did: &str) -> Option<String> {
        buscar_em(indice, dir, did).unwrap().map(|c| c.nome)
    }

    fn refeito(indice: &Mutex<Option<Indice>>) -> u32 {
        indice.lock().unwrap().as_ref().map_or(0, |i| i.refeito)
    }

    #[test]
    fn indice_acha_pelo_did_e_se_refaz_quando_as_carteiras_mudam() {
        let dir = env::temp_dir().join(format!("detran-indice-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        gravar(&dir, "b", "did:ethr:0xBB");
        gravar(&dir, "a", "did:ethr:0xAA");
        gravar(&dir, "c", "did:ethr:0xaa");
        let indice = Mutex::new(None);

        // primeira carteira por nome, sem diferenciar maiusculas
        assert_eq!(achar(&indice, &dir, "did:ethr:0xaA").as_deref(), Some("a"));
        assert_eq!(achar(&indice, &dir, "did:ethr:0xbb").as_deref(), Some("b"));
        assert_eq!(refeito(&indice), 1);

        // DID sem carteira
        assert_eq!(achar(&indice, &dir, "did:ethr:0xCC"), None);
        assert_eq!(refeito(&indice), 2);

        // carteira recriada com outro DID: o antigo deixa de achar, o novo acha
        gravar(&dir, "b", "did:ethr:0xDD");
        assert_eq!(achar(&indice, &dir, "did:ethr:0xBB"), None);
        assert_eq!(achar(&indice, &dir, "did:ethr:0xDD").as_deref(), Some("b"));

        // carteira nova e carteira apagada
        gravar(&dir, "e", "did:ethr:0xEE");
        assert_eq!(achar(&indice, &dir, "did:ethr:0xEE").as_deref(), Some("e"));
        fs::remove_file(dir.join("a.json")).unwrap();
        assert_eq!(achar(&indice, &dir, "did:ethr:0xAA").as_deref(), Some("c"));

        // acertos seguidos nao releem a pasta
        let antes = refeito(&indice);
        for _ in 0..5 {
            assert_eq!(achar(&indice, &dir, "did:ethr:0xEE").as_deref(), Some("e"));
        }
        assert_eq!(refeito(&indice), antes);

        // outra pasta: indice novo
        let outra = dir.join("outra");
        fs::create_dir_all(&outra).unwrap();
        gravar(&outra, "x", "did:ethr:0xEE");
        assert_eq!(
            achar(&indice, &outra, "did:ethr:0xEE").as_deref(),
            Some("x")
        );
        let _ = fs::remove_dir_all(&dir);
    }
}
