// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{ledger::BesuLedger, wallet::IndyWallet};
use indy_credx::types::{
    Credential, CredentialDefinition, CredentialDefinitionId, CredentialOffer, CredentialRequest,
    CredentialRequestMetadata, DidValue, LinkSecret, PresentCredentials, Presentation,
    PresentationRequest, RevocationRegistryDefinition, Schema, SchemaId,
};
use std::collections::HashMap;

pub struct Holder {
    pub indy_wallet: IndyWallet,
    pub indy_did: String,
    pub master_secret: LinkSecret,
    pub master_secret_name: String,
    cred_request_meta: Option<CredentialRequestMetadata>,
}

impl Holder {
    const NAME: &'static str = "holder";

    pub fn setup() -> Holder {
        let indy_wallet = IndyWallet::new(None);
        let master_secret = indy_credx::prover::create_link_secret().unwrap();
        let indy_did = indy_wallet.did.clone();
        Holder {
            indy_wallet,
            indy_did,
            master_secret,
            master_secret_name: Self::NAME.to_string(),
            cred_request_meta: None,
        }
    }

    pub fn create_credential_request_with_cred_def(
        &mut self,
        cred_offer: &CredentialOffer,
        cred_def: &CredentialDefinition,
    ) -> CredentialRequest {
        let (cred_req, cred_request_meta) = indy_credx::prover::create_credential_request(
            &DidValue(self.indy_did.to_string()),
            cred_def,
            &self.master_secret,
            &self.master_secret_name,
            cred_offer,
        )
        .unwrap();
        self.cred_request_meta = Some(cred_request_meta);
        cred_req
    }

    pub fn store_credential_with_cred_def(
        &self,
        credential: &mut Credential,
        cred_def: &CredentialDefinition,
    ) {
        self.store_credential_with_rev_reg(credential, cred_def, None)
    }

    // credencial revogavel: confere tambem a parte de revogacao
    pub fn store_credential_with_rev_reg(
        &self,
        credential: &mut Credential,
        cred_def: &CredentialDefinition,
        rev_reg_def: Option<&RevocationRegistryDefinition>,
    ) {
        let cred_request_meta = self
            .cred_request_meta
            .as_ref()
            .expect("missing cred_request_meta");
        indy_credx::prover::process_credential(
            credential,
            cred_request_meta,
            &self.master_secret,
            cred_def,
            rev_reg_def,
        )
        .unwrap();
    }

    // prova com o schema e a CredDef lidos da indy_besu
    pub async fn make_proof(
        &self,
        ledger: &BesuLedger,
        proof_request: &PresentationRequest,
        credential: &Credential,
    ) -> Result<Presentation, String> {
        let schema = ledger.get_schema(&credential.schema_id).await?;
        let cred_def = ledger.get_cred_def(&credential.cred_def_id).await?;
        Ok(self.make_proof_with(proof_request, credential, &schema, &cred_def))
    }

    // revela o atributo pedido em attr1_referent (pedido de prova da poc)
    pub fn make_proof_with(
        &self,
        proof_request: &PresentationRequest,
        credential: &Credential,
        schema: &Schema,
        cred_def: &CredentialDefinition,
    ) -> Presentation {
        let mut schemas: HashMap<SchemaId, &Schema> = HashMap::new();
        schemas.insert(credential.schema_id.clone(), schema);

        let mut cred_defs: HashMap<CredentialDefinitionId, &CredentialDefinition> = HashMap::new();
        cred_defs.insert(credential.cred_def_id.clone(), cred_def);

        let mut credentials = PresentCredentials::new();
        credentials
            .add_credential(credential, None, None)
            .add_requested_attribute("attr1_referent", true);

        indy_credx::prover::create_presentation(
            proof_request,
            credentials,
            None,
            &self.master_secret,
            &schemas,
            &cred_defs,
        )
        .unwrap()
    }
}
