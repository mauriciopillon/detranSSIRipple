// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{
    ledger::BesuLedger,
    wallet::{BesuWallet, IndyWallet},
};
use indy_besu_vdr::{Address, DidDocAttribute, ResourceIdentifier, DID};
use indy_credx::types::{
    AttributeNames, AttributeValues, Credential, CredentialDefinition, CredentialDefinitionConfig,
    CredentialDefinitionId, CredentialDefinitionPrivate, CredentialKeyCorrectnessProof,
    CredentialOffer, CredentialRequest, CredentialValues, DidValue, Schema, SchemaId,
    SignatureType,
};
use std::collections::HashMap;

pub struct Issuer {
    pub indy_wallet: IndyWallet,
    pub besu_wallet: BesuWallet,
    pub indy_did: String,
    pub besu_did: String,
    pub edkey: String,
    pub account: Address,
    pub secpkey: String,
    pub schema_attributes: Vec<String>,
    pub credential_values: HashMap<String, AttributeValues>,
    cred_def_priv: Option<CredentialDefinitionPrivate>,
    correctness_proof: Option<CredentialKeyCorrectnessProof>,
}

impl Issuer {
    const CRED_DEF_TAG: &'static str = "1.0.0";

    pub fn setup() -> Issuer {
        Self::setup_with_besu_private_key(None)
    }

    pub fn setup_with_besu_private_key(private_key: Option<&str>) -> Issuer {
        Self::setup_with_keys(private_key, None)
    }

    // emissor com conta e DID legado fixos
    pub fn setup_with_keys(private_key: Option<&str>, indy_seed: Option<&str>) -> Issuer {
        let indy_wallet = IndyWallet::new(indy_seed);
        let besu_wallet = BesuWallet::new(private_key);

        let indy_did = indy_wallet.did.clone();
        let edkey = indy_wallet.edkey.clone();
        let account = besu_wallet.account.clone();
        let secpkey = besu_wallet.secpkey.clone();
        let besu_did = DID::build("ethr", None, account.as_ref());

        // atributos e valores de teste da poc (encodings fixos: T20 troca)
        let schema_attributes = vec!["name".to_string(), "age".to_string()];

        let mut credential_values: HashMap<String, AttributeValues> = HashMap::new();
        credential_values.insert(
            "name".to_string(),
            AttributeValues {
                raw: "Alex".to_string(),
                encoded: "1139481716457488690172217916278103335".to_string(),
            },
        );
        credential_values.insert(
            "age".to_string(),
            AttributeValues {
                raw: "28".to_string(),
                encoded: "28".to_string(),
            },
        );

        Issuer {
            indy_wallet,
            besu_wallet,
            indy_did,
            besu_did: besu_did.to_string(),
            edkey,
            account,
            secpkey,
            cred_def_priv: None,
            correctness_proof: None,
            schema_attributes,
            credential_values,
        }
    }

    pub fn create_schema_with_name(&self, name: &str, version: &str) -> (SchemaId, Schema) {
        let schema = indy_credx::issuer::create_schema(
            &DidValue(self.indy_did.to_string()),
            name,
            version,
            AttributeNames::from(self.schema_attributes.clone()),
            None,
        )
        .unwrap();
        (schema.id().clone(), schema)
    }

    pub fn create_cred_def_from_schema(
        &mut self,
        schema: &Schema,
    ) -> (CredentialDefinitionId, CredentialDefinition) {
        let (cred_def, cred_def_priv, cred_def_proof) =
            indy_credx::issuer::create_credential_definition(
                &DidValue(self.indy_did.to_string()),
                schema,
                Self::CRED_DEF_TAG,
                SignatureType::CL,
                CredentialDefinitionConfig::new(false),
            )
            .unwrap();

        self.cred_def_priv = Some(cred_def_priv);
        self.correctness_proof = Some(cred_def_proof);

        (cred_def.id().clone(), cred_def)
    }

    pub fn create_credential_offer(
        &self,
        schema_id: &SchemaId,
        cred_def: &CredentialDefinition,
    ) -> CredentialOffer {
        let correctness_proof = self
            .correctness_proof
            .as_ref()
            .expect("missing correctness_proof");
        indy_credx::issuer::create_credential_offer(schema_id, cred_def, correctness_proof).unwrap()
    }

    pub fn sign_credential(
        &self,
        cred_def: &CredentialDefinition,
        cred_offer: &CredentialOffer,
        cred_req: &CredentialRequest,
    ) -> Credential {
        let cred_def_priv = self.cred_def_priv.as_ref().expect("missing cred_def_priv");
        let (credential, _, _) = indy_credx::issuer::create_credential(
            cred_def,
            cred_def_priv,
            cred_offer,
            cred_req,
            CredentialValues(self.credential_values.clone()),
            None,
        )
        .unwrap();
        credential
    }

    pub async fn publish_did_attribute_to_besu(
        &self,
        ledger: &BesuLedger,
        attribute: &DidDocAttribute,
    ) {
        ledger
            .publish_did_attribute(&self.account, &self.besu_did, attribute, &self.besu_wallet)
            .await
    }

    // a assinatura ed25519 do DID legado nao e conferida pelo contrato (a poc
    // grava uma fixa)
    pub async fn publish_did_mapping_to_besu(&self, ledger: &BesuLedger) {
        ledger
            .publish_did_mapping(
                &self.account,
                &self.besu_did,
                &self.indy_did,
                &self.edkey,
                &[1, 2, 3, 4, 5, 6, 7, 8, 9],
                &self.besu_wallet,
            )
            .await
    }

    pub async fn publish_schema_to_besu(
        &self,
        ledger: &BesuLedger,
        schema: &indy_besu_vdr::Schema,
    ) -> indy_besu_vdr::SchemaId {
        ledger
            .publish_schema(&self.account, schema, &self.besu_wallet)
            .await
    }

    pub async fn publish_schema_id_mapping_to_besu(
        &self,
        ledger: &BesuLedger,
        legacy_schema_id: &SchemaId,
        new_schema_id: &indy_besu_vdr::SchemaId,
    ) {
        ledger
            .publish_resource_mapping(
                &self.account,
                &indy_besu_vdr::DID::from(self.besu_did.as_str()),
                &indy_data_types::did::DidValue(self.indy_did.to_string()),
                &ResourceIdentifier::from(legacy_schema_id.0.as_str()),
                &ResourceIdentifier::from(new_schema_id.as_ref()),
                &self.besu_wallet,
            )
            .await
    }

    pub async fn publish_cred_def_to_besu(
        &self,
        ledger: &BesuLedger,
        cred_def: &indy_besu_vdr::CredentialDefinition,
    ) -> indy_besu_vdr::CredentialDefinitionId {
        ledger
            .publish_cred_def(&self.account, cred_def, &self.besu_wallet)
            .await
    }

    pub async fn publish_rev_reg_def_to_besu(
        &self,
        ledger: &BesuLedger,
        rev_reg_def: &indy_besu_vdr::RevocationRegistryDefinition,
    ) -> indy_besu_vdr::RevocationRegistryDefinitionId {
        ledger
            .publish_rev_reg_def(&self.account, rev_reg_def, &self.besu_wallet)
            .await
    }

    pub async fn publish_rev_reg_entry_to_besu(
        &self,
        ledger: &BesuLedger,
        entry: &indy_besu_vdr::RevocationRegistryEntry,
    ) {
        ledger
            .publish_rev_reg_entry(&self.account, entry, &self.besu_wallet)
            .await
    }

    // mapeamento generico id legado -> id da indy_besu (schema, CredDef ou
    // registro de revogacao)
    pub async fn publish_id_mapping_to_besu(&self, ledger: &BesuLedger, legacy_id: &str, new_id: &str) {
        ledger
            .publish_resource_mapping(
                &self.account,
                &indy_besu_vdr::DID::from(self.besu_did.as_str()),
                &indy_data_types::did::DidValue(self.indy_did.to_string()),
                &ResourceIdentifier::from(legacy_id),
                &ResourceIdentifier::from(new_id),
                &self.besu_wallet,
            )
            .await
    }

    pub async fn publish_cred_def_id_mapping_to_besu(
        &self,
        ledger: &BesuLedger,
        legacy_cred_def_id: &CredentialDefinitionId,
        new_cred_def_id: &indy_besu_vdr::CredentialDefinitionId,
    ) {
        ledger
            .publish_resource_mapping(
                &self.account,
                &indy_besu_vdr::DID::from(self.besu_did.as_str()),
                &indy_data_types::did::DidValue(self.indy_did.to_string()),
                &ResourceIdentifier::from(legacy_cred_def_id.0.as_str()),
                &ResourceIdentifier::from(new_cred_def_id.as_ref()),
                &self.besu_wallet,
            )
            .await
    }
}
