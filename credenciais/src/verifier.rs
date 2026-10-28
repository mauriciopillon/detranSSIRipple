// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{ledger::BesuLedger, revogacao};
use indy_credx::{
    types::{
        CredentialDefinition, CredentialDefinitionId, Presentation, PresentationRequest,
        RevocationRegistry, RevocationRegistryDefinition, RevocationRegistryId, Schema, SchemaId,
    },
    utils::encode_credential_attribute,
};
use serde::Serialize;
use serde_json::json;
use std::collections::{BTreeMap, HashMap};

pub struct Verifier;

// resultado da verificacao: motivo da recusa e valores revelados por item
#[derive(Serialize)]
pub struct Veredito {
    pub valida: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub motivo: Option<String>,
    pub revelados: BTreeMap<String, BTreeMap<String, String>>,
}

impl Veredito {
    fn recusa(motivo: String) -> Veredito {
        Veredito {
            valida: false,
            motivo: Some(motivo),
            revelados: BTreeMap::new(),
        }
    }
}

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

    pub async fn verify(
        ledger: &BesuLedger,
        proof_request: &PresentationRequest,
        proof: &Presentation,
    ) -> Result<bool, String> {
        Ok(Self::verificar(ledger, proof_request, proof).await?.valida)
    }

    // verifica a prova com os schemas, CredDefs e registros de revogacao de
    // todos os identifiers, lidos da indy_besu. Erro so quando a rede falha;
    // prova recusada volta com o motivo.
    pub async fn verificar(
        ledger: &BesuLedger,
        proof_request: &PresentationRequest,
        proof: &Presentation,
    ) -> Result<Veredito, String> {
        if proof.identifiers.is_empty() {
            return Ok(Veredito::recusa("prova sem credenciais".to_string()));
        }
        // o indy-credx confere o encoded com a prova, mas nao o raw revelado
        let revelados = match Self::revelados(proof) {
            Ok(revelados) => revelados,
            Err(motivo) => return Ok(Veredito::recusa(motivo)),
        };

        let mut schemas: HashMap<SchemaId, Schema> = HashMap::new();
        let mut cred_defs: HashMap<CredentialDefinitionId, CredentialDefinition> = HashMap::new();
        let mut rev_defs: HashMap<RevocationRegistryId, RevocationRegistryDefinition> =
            HashMap::new();
        let mut rev_regs: HashMap<RevocationRegistryId, HashMap<u64, RevocationRegistry>> =
            HashMap::new();
        for id in &proof.identifiers {
            if !schemas.contains_key(&id.schema_id) {
                let schema = ledger.get_schema(&id.schema_id).await?;
                schemas.insert(id.schema_id.clone(), schema);
            }
            if !cred_defs.contains_key(&id.cred_def_id) {
                let cred_def = ledger.get_cred_def(&id.cred_def_id).await?;
                cred_defs.insert(id.cred_def_id.clone(), cred_def);
            }
            let (Some(rev_id), Some(momento)) = (&id.rev_reg_id, id.timestamp) else {
                continue;
            };
            // a prova precisa usar o estado mais recente do registro: uma
            // revogacao posterior a prova a invalida
            let atual = ledger.get_rev_status(&rev_id.0, u64::MAX).await?;
            if momento < atual.timestamp {
                return Ok(Veredito::recusa(format!(
                    "estado de revogacao desatualizado em {} (prova de {momento}, ultima entrada {})",
                    rev_id.0, atual.timestamp
                )));
            }
            if !rev_defs.contains_key(rev_id) {
                let def = ledger.get_rev_reg_def(&rev_id.0, &id.cred_def_id.0).await?;
                rev_defs.insert(rev_id.clone(), def);
            }
            let lista = ledger.get_rev_status(&rev_id.0, momento).await?;
            rev_regs.entry(rev_id.clone()).or_default().insert(
                momento,
                revogacao::registro_credx(&lista.current_accumulator)?,
            );
        }

        match Self::verify_with(
            proof_request,
            proof,
            &schemas,
            &cred_defs,
            &rev_defs,
            &rev_regs,
        ) {
            Ok(true) => Ok(Veredito {
                valida: true,
                motivo: None,
                revelados,
            }),
            Ok(false) => Ok(Veredito::recusa("prova criptografica invalida".to_string())),
            Err(e) => Ok(Veredito::recusa(e)),
        }
    }

    pub fn verify_with(
        proof_request: &PresentationRequest,
        proof: &Presentation,
        schemas: &HashMap<SchemaId, Schema>,
        cred_defs: &HashMap<CredentialDefinitionId, CredentialDefinition>,
        rev_defs: &HashMap<RevocationRegistryId, RevocationRegistryDefinition>,
        rev_regs: &HashMap<RevocationRegistryId, HashMap<u64, RevocationRegistry>>,
    ) -> Result<bool, String> {
        let schema_refs: HashMap<SchemaId, &Schema> = schemas
            .iter()
            .map(|(id, schema)| (id.clone(), schema))
            .collect();
        let cred_def_refs: HashMap<CredentialDefinitionId, &CredentialDefinition> = cred_defs
            .iter()
            .map(|(id, cred_def)| (id.clone(), cred_def))
            .collect();
        let rev_def_refs: HashMap<RevocationRegistryId, &RevocationRegistryDefinition> =
            rev_defs.iter().map(|(id, def)| (id.clone(), def)).collect();
        let rev_reg_refs: HashMap<RevocationRegistryId, HashMap<u64, &RevocationRegistry>> =
            rev_regs
                .iter()
                .map(|(id, por_momento)| {
                    (
                        id.clone(),
                        por_momento.iter().map(|(t, r)| (*t, r)).collect(),
                    )
                })
                .collect();

        indy_credx::verifier::verify_presentation(
            proof,
            proof_request,
            &schema_refs,
            &cred_def_refs,
            (!rev_def_refs.is_empty()).then_some(&rev_def_refs),
            (!rev_reg_refs.is_empty()).then_some(&rev_reg_refs),
        )
        .map_err(|e| e.to_string())
    }

    // valores revelados por item do pedido, conferindo cada raw com o encoded
    fn revelados(
        proof: &Presentation,
    ) -> Result<BTreeMap<String, BTreeMap<String, String>>, String> {
        let confere = |item: &str, nome: &str, raw: &str, encoded: &str| {
            let esperado = encode_credential_attribute(raw).map_err(|e| e.to_string())?;
            if esperado != encoded {
                return Err(format!(
                    "valor revelado de {nome} em {item} nao corresponde ao assinado"
                ));
            }
            Ok(())
        };
        let mut revelados: BTreeMap<String, BTreeMap<String, String>> = BTreeMap::new();
        for (item, info) in &proof.requested_proof.revealed_attrs {
            confere(item, item, &info.raw, &info.encoded)?;
            revelados
                .entry(item.clone())
                .or_default()
                .insert(item.clone(), info.raw.clone());
        }
        for (item, grupo) in &proof.requested_proof.revealed_attr_groups {
            for (nome, valor) in &grupo.values {
                confere(item, nome, &valor.raw, &valor.encoded)?;
                revelados
                    .entry(item.clone())
                    .or_default()
                    .insert(nome.clone(), valor.raw.clone());
            }
        }
        Ok(revelados)
    }
}
