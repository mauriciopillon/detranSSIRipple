// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::ledger::BesuLedger;
use indy_credx::types::{
    CredentialDefinition, CredentialDefinitionId, Presentation, PresentationRequest, Schema,
    SchemaId,
};
use serde_json::json;
use std::collections::HashMap;

pub struct Verifier;

impl Verifier {
    // pedido de prova da poc: revela o atributo name (nonce fixo: T21 troca)
    pub fn request() -> PresentationRequest {
        serde_json::from_value(json!({
           "nonce":"123432421212",
           "name":"proof_req_1",
           "version":"0.1",
           "requested_attributes": {
                "attr1_referent": {
                    "name": "name"
                }
           },
           "requested_predicates": {}
        }))
        .unwrap()
    }

    // verifica a prova com os schemas e CredDefs de todos os identifiers,
    // lidos da indy_besu
    pub async fn verify(
        ledger: &BesuLedger,
        proof_request: &PresentationRequest,
        proof: &Presentation,
    ) -> Result<bool, String> {
        if proof.identifiers.is_empty() {
            return Ok(false);
        }

        let mut schemas: HashMap<SchemaId, Schema> = HashMap::new();
        let mut cred_defs: HashMap<CredentialDefinitionId, CredentialDefinition> = HashMap::new();
        for id in &proof.identifiers {
            if !schemas.contains_key(&id.schema_id) {
                let schema = ledger.get_schema(&id.schema_id).await?;
                schemas.insert(id.schema_id.clone(), schema);
            }
            if !cred_defs.contains_key(&id.cred_def_id) {
                let cred_def = ledger.get_cred_def(&id.cred_def_id).await?;
                cred_defs.insert(id.cred_def_id.clone(), cred_def);
            }
        }

        Self::verify_with(proof_request, proof, &schemas, &cred_defs)
    }

    pub fn verify_with(
        proof_request: &PresentationRequest,
        proof: &Presentation,
        schemas: &HashMap<SchemaId, Schema>,
        cred_defs: &HashMap<CredentialDefinitionId, CredentialDefinition>,
    ) -> Result<bool, String> {
        let schema_refs: HashMap<SchemaId, &Schema> =
            schemas.iter().map(|(id, schema)| (id.clone(), schema)).collect();
        let cred_def_refs: HashMap<CredentialDefinitionId, &CredentialDefinition> = cred_defs
            .iter()
            .map(|(id, cred_def)| (id.clone(), cred_def))
            .collect();

        indy_credx::verifier::verify_presentation(
            proof,
            proof_request,
            &schema_refs,
            &cred_def_refs,
            None,
            None,
        )
        .map_err(|e| e.to_string())
    }
}
