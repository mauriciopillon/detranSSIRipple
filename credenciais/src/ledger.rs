// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{revogacao, wallet::BesuWallet};
use indy_besu_vdr::{
    credential_definition_registry::{
        build_create_credential_definition_transaction, resolve_credential_definition,
    },
    did_ethr_registry::build_did_set_attribute_transaction,
    did_resolver::resolve_did,
    legacy_mapping_registry::{
        build_create_did_mapping_transaction, build_create_resource_mapping_transaction,
        build_get_did_mapping_transaction, build_get_resource_mapping_transaction,
        parse_did_mapping_result, parse_resource_mapping_result,
    },
    revocation_registry::{
        build_create_revocation_registry_definition_transaction,
        build_create_revocation_registry_entry_transaction, resolve_revocation_registry_definition,
        resolve_revocation_registry_status_list,
    },
    role_control::{
        build_assign_role_transaction, build_get_role_transaction, parse_get_role_result,
    },
    schema_registry::{build_create_schema_transaction, resolve_schema},
    Address, ContractConfig, DidDocAttribute, DidDocumentWithMeta, Ed25519Signature, LedgerClient,
    LegacyDid, LegacyVerkey, ResourceIdentifier, RevocationRegistryDefinition,
    RevocationRegistryDefinitionId, RevocationRegistryEntry, RevocationStatusList, Role, Status,
    Transaction, Validity, DID,
};
use indy_credx::types::{CredentialDefinition, Schema};
use serde::Deserialize;
use std::{collections::HashMap, env, fs, path::PathBuf};

// contratos usados pelo crate, com as chaves do config da rede
const CONTRATOS: [&str; 6] = [
    "roleControl",
    "ethereumDidRegistry",
    "schemaRegistry",
    "credDefRegistry",
    "legacyMappingRegistry",
    "revocationRegistry",
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BesuConfig {
    chain_id: u64,
    node_address: String,
    contracts: HashMap<String, BesuContractConfig>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BesuContractConfig {
    address: String,
    spec_path: String,
}

// config da rede: INDY_CONFIG ou credenciais/config/indy_besu.json
fn config_path() -> PathBuf {
    env::var("INDY_CONFIG")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("config/indy_besu.json"))
}

// raiz do indy-besu, onde ficam os ABIs
fn indy_besu_dir() -> PathBuf {
    env::var("INDY_BESU_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../src_codes/indy-besu")
        })
}

// Erro do cliente RPC que costuma passar sozinho: no fora do ar ou eth_call em
// corrida com a importacao de bloco na Besu (Bonsai, -32603 "Internal error").
// Os demais erros sao resposta da rede (nao publicado, revertido, dado invalido).
pub fn transitorio(erro: &str) -> bool {
    erro.contains("Ledger Client: Unexpected error occurred")
        || erro.contains("Ledger Client: Node is unreachable")
}

pub struct BesuLedger {
    pub client: LedgerClient,
}

impl BesuLedger {
    // conecta na indy_besu (INDY_RPC troca o nodeAddress do config)
    pub async fn new() -> Result<BesuLedger, String> {
        let path = config_path();
        let file = fs::File::open(&path).map_err(|e| format!("config {}: {e}", path.display()))?;
        let config: BesuConfig =
            serde_json::from_reader(file).map_err(|e| format!("config {}: {e}", path.display()))?;
        let node_address = env::var("INDY_RPC").unwrap_or(config.node_address);

        let raiz = indy_besu_dir();
        let mut contratos = Vec::new();
        for nome in CONTRATOS {
            let contrato = config
                .contracts
                .get(nome)
                .ok_or_else(|| format!("config sem o contrato {nome}"))?;
            let spec = raiz.join(&contrato.spec_path);
            if !spec.is_file() {
                return Err(format!(
                    "ABI de {nome} nao encontrado em {} (make build-indy-contracts)",
                    spec.display()
                ));
            }
            contratos.push(ContractConfig {
                address: contrato.address.clone(),
                spec_path: Some(spec.to_string_lossy().to_string()),
                spec: None,
            });
        }

        let client = LedgerClient::new(config.chain_id, &node_address, &contratos, None, None)
            .map_err(|e| e.to_string())?;
        let status = client.ping().await.map_err(|e| e.to_string())?;
        if let Status::Err { .. } = status.status {
            return Err(format!("indy_besu fora do ar em {node_address}"));
        }

        Ok(BesuLedger { client })
    }

    pub async fn assign_role(
        &self,
        account: &Address,
        role: &Role,
        to: &Address,
        wallet: &BesuWallet,
    ) {
        let mut transaction = build_assign_role_transaction(&self.client, account, role, to)
            .await
            .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
    }

    pub async fn publish_did_attribute(
        &self,
        account: &Address,
        did: &str,
        attribute: &DidDocAttribute,
        wallet: &BesuWallet,
    ) {
        let did = indy_besu_vdr::DID::from(did);
        let mut transaction = build_did_set_attribute_transaction(
            &self.client,
            account,
            &did,
            attribute,
            &Validity::from(10000),
        )
        .await
        .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
    }

    pub async fn publish_did_mapping(
        &self,
        account: &Address,
        did: &str,
        legacy_did: &str,
        legacy_verkey: &str,
        legacy_signature: &[u8],
        wallet: &BesuWallet,
    ) {
        let mut transaction = build_create_did_mapping_transaction(
            &self.client,
            account,
            &indy_besu_vdr::DID::from(did),
            &LegacyDid::from(legacy_did),
            &LegacyVerkey::from(legacy_verkey),
            &Ed25519Signature::from(legacy_signature),
        )
        .await
        .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
    }

    pub async fn publish_schema(
        &self,
        account: &Address,
        schema: &indy_besu_vdr::Schema,
        wallet: &BesuWallet,
    ) -> indy_besu_vdr::SchemaId {
        let mut transaction = build_create_schema_transaction(&self.client, account, schema)
            .await
            .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
        schema.id()
    }

    pub async fn publish_resource_mapping(
        &self,
        account: &Address,
        did: &indy_besu_vdr::DID,
        legacy_did: &indy_data_types::did::DidValue,
        legacy_id: &ResourceIdentifier,
        new_id: &ResourceIdentifier,
        wallet: &BesuWallet,
    ) {
        let mut transaction = build_create_resource_mapping_transaction(
            &self.client,
            account,
            did,
            &LegacyDid::from(legacy_did.0.as_str()),
            legacy_id,
            new_id,
        )
        .await
        .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
    }

    pub async fn publish_cred_def(
        &self,
        account: &Address,
        cred_def: &indy_besu_vdr::CredentialDefinition,
        wallet: &BesuWallet,
    ) -> indy_besu_vdr::CredentialDefinitionId {
        let mut transaction =
            build_create_credential_definition_transaction(&self.client, account, cred_def)
                .await
                .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
        cred_def.id()
    }

    pub async fn publish_rev_reg_def(
        &self,
        account: &Address,
        rev_reg_def: &RevocationRegistryDefinition,
        wallet: &BesuWallet,
    ) -> RevocationRegistryDefinitionId {
        let mut transaction = build_create_revocation_registry_definition_transaction(
            &self.client,
            account,
            rev_reg_def,
        )
        .await
        .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
        rev_reg_def.id()
    }

    // a entrada leva o acumulador atual (e o anterior, se ja houver um na rede)
    pub async fn publish_rev_reg_entry(
        &self,
        account: &Address,
        entry: &RevocationRegistryEntry,
        wallet: &BesuWallet,
    ) {
        let mut transaction =
            build_create_revocation_registry_entry_transaction(&self.client, account, entry)
                .await
                .unwrap();
        self.sign_and_submit_transaction(&mut transaction, wallet, account)
            .await;
    }

    async fn sign_and_submit_transaction(
        &self,
        transaction: &mut Transaction,
        wallet: &BesuWallet,
        account: &Address,
    ) {
        let signature = wallet
            .signer
            .sign(&transaction.get_signing_bytes().unwrap(), account.as_ref())
            .unwrap();
        transaction.set_signature(signature);
        let hash = self.client.submit_transaction(transaction).await.unwrap();
        let _receipt = self.client.get_receipt(&hash).await.unwrap();
    }

    // schema pelo id legado (indy-credx): id da indy_besu pelo mapeamento
    pub async fn get_schema(&self, id: &str) -> Result<Schema, String> {
        let schema_id = self.get_resource_mapping(id).await?;
        let schema = resolve_schema(
            &self.client,
            &indy_besu_vdr::SchemaId::from(schema_id.as_ref()),
        )
        .await
        .map_err(|e| format!("schema {id}: {e}"))?;
        Ok((&schema).into())
    }

    // CredDef pelo id legado (indy-credx): id da indy_besu pelo mapeamento
    pub async fn get_cred_def(&self, id: &str) -> Result<CredentialDefinition, String> {
        let cred_def_id = self.get_resource_mapping(id).await?;
        let cred_def = resolve_credential_definition(
            &self.client,
            &indy_besu_vdr::CredentialDefinitionId::from(cred_def_id.as_ref()),
        )
        .await
        .map_err(|e| format!("CredDef {id}: {e}"))?;
        Ok((&cred_def).into())
    }

    // leituras diretas nos registros, pelos ids da indy_besu

    pub async fn resolve_schema(
        &self,
        id: &indy_besu_vdr::SchemaId,
    ) -> Result<indy_besu_vdr::Schema, String> {
        resolve_schema(&self.client, id)
            .await
            .map_err(|e| format!("schema {}: {e}", id.as_ref()))
    }

    pub async fn resolve_cred_def(
        &self,
        id: &indy_besu_vdr::CredentialDefinitionId,
    ) -> Result<indy_besu_vdr::CredentialDefinition, String> {
        resolve_credential_definition(&self.client, id)
            .await
            .map_err(|e| format!("CredDef {}: {e}", id.as_ref()))
    }

    pub async fn resolve_rev_reg_def(
        &self,
        id: &RevocationRegistryDefinitionId,
    ) -> Result<RevocationRegistryDefinition, String> {
        resolve_revocation_registry_definition(&self.client, id)
            .await
            .map_err(|e| format!("registro de revogacao {}: {e}", id.as_ref()))
    }

    // lista de revogacao mais recente pelo id da indy_besu; None se o registro
    // ainda nao tem nenhuma entrada
    pub async fn status_revogacao(
        &self,
        rev_reg_id: &str,
    ) -> Result<Option<RevocationStatusList>, String> {
        match resolve_revocation_registry_status_list(
            &self.client,
            &RevocationRegistryDefinitionId::from(rev_reg_id),
            u64::MAX,
        )
        .await
        {
            Ok(lista) => Ok(Some(lista)),
            Err(indy_besu_vdr::VdrError::InvalidRevocationRegistryStatusList(_)) => Ok(None),
            Err(e) => Err(format!("lista de revogacao {rev_reg_id}: {e}")),
        }
    }

    // lista de revogacao (0 = ativa, 1 = revogada) e acumulador mais recentes
    pub async fn resolve_rev_status_list(
        &self,
        id: &RevocationRegistryDefinitionId,
    ) -> Result<RevocationStatusList, String> {
        resolve_revocation_registry_status_list(&self.client, id, u64::MAX)
            .await
            .map_err(|e| format!("lista de revogacao {}: {e}", id.as_ref()))
    }

    // o VDR devolve falha de RPC como "notFound" com o erro na mensagem: essa
    // vira Err, para nao ser lida como DID sem documento
    pub async fn resolve_did(&self, did: &str) -> Result<DidDocumentWithMeta, String> {
        let resolvido = resolve_did(&self.client, &DID::from(did), None)
            .await
            .map_err(|e| format!("DID {did}: {e}"))?;
        match &resolvido.did_resolution_metadata.message {
            Some(msg) if resolvido.did_document.is_none() && transitorio(msg) => {
                Err(format!("DID {did}: {msg}"))
            }
            _ => Ok(resolvido),
        }
    }

    pub async fn get_role(&self, account: &Address) -> Result<Role, String> {
        let transaction = build_get_role_transaction(&self.client, account)
            .await
            .map_err(|e| e.to_string())?;
        let response = self
            .client
            .submit_transaction(&transaction)
            .await
            .map_err(|e| e.to_string())?;
        parse_get_role_result(&self.client, &response).map_err(|e| e.to_string())
    }

    // did:ethr mapeado para o DID legado
    pub async fn get_did_mapping(&self, legacy_did: &str) -> Result<String, String> {
        let transaction =
            build_get_did_mapping_transaction(&self.client, &LegacyDid::from(legacy_did))
                .await
                .map_err(|e| e.to_string())?;
        let response = self
            .client
            .submit_transaction(&transaction)
            .await
            .map_err(|e| e.to_string())?;
        parse_did_mapping_result(&self.client, &response)
            .map(|did| did.as_ref().to_string())
            .map_err(|e| format!("mapeamento do DID {legacy_did}: {e}"))
    }

    // definicao do registro de revogacao pelo id legado, no formato do indy-credx
    pub async fn get_rev_reg_def(
        &self,
        rev_reg_id: &str,
        cred_def_id: &str,
    ) -> Result<indy_credx::types::RevocationRegistryDefinition, String> {
        let id = self.get_resource_mapping(rev_reg_id).await?;
        let def = self
            .resolve_rev_reg_def(&RevocationRegistryDefinitionId::from(id.as_ref()))
            .await?;
        revogacao::definicao_credx(&def, rev_reg_id, cred_def_id)
    }

    // lista de revogacao pelo id legado, na ultima entrada ate `ate` (Unix, s)
    pub async fn get_rev_status(
        &self,
        rev_reg_id: &str,
        ate: u64,
    ) -> Result<RevocationStatusList, String> {
        let id = self.get_resource_mapping(rev_reg_id).await?;
        resolve_revocation_registry_status_list(
            &self.client,
            &RevocationRegistryDefinitionId::from(id.as_ref()),
            ate,
        )
        .await
        .map_err(|e| format!("lista de revogacao {rev_reg_id}: {e}"))
    }

    pub async fn get_resource_mapping(
        &self,
        id: &str,
    ) -> Result<indy_besu_vdr::ResourceIdentifier, String> {
        let transaction =
            build_get_resource_mapping_transaction(&self.client, &ResourceIdentifier::from(id))
                .await
                .map_err(|e| e.to_string())?;
        let response = self
            .client
            .submit_transaction(&transaction)
            .await
            .map_err(|e| e.to_string())?;
        parse_resource_mapping_result(&self.client, &response)
            .map_err(|e| format!("mapeamento de {id}: {e}"))
    }
}
