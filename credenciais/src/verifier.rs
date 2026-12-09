// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{assinatura, ledger::BesuLedger, revogacao};
use indy_credx::{
    types::{
        CredentialDefinition, CredentialDefinitionId, Presentation, PresentationRequest,
        RevocationRegistry, RevocationRegistryDefinition, RevocationRegistryId, Schema, SchemaId,
    },
    utils::encode_credential_attribute,
};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};

pub struct Verifier;

// resultado da verificacao: motivo da recusa e valores revelados por item; na
// verificacao do Detran, tambem o titular (quem assinou o nonce) e as CredDefs
#[derive(Serialize)]
pub struct Veredito {
    pub valida: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub motivo: Option<String>,
    // recusa so porque o registro de revogacao ganhou uma entrada depois da
    // prova: o cliente pode refazer a prova com o estado novo
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub desatualizada: bool,
    pub revelados: BTreeMap<String, BTreeMap<String, String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub titular: Option<String>,
    #[serde(rename = "credDefs", skip_serializing_if = "Vec::is_empty")]
    pub cred_defs: Vec<CredDefVerificada>,
}

// CredDef usada na prova: id na indy_besu, keccak256 do id (a chave no
// CredentialDefinitionRegistry) e o DID emissor
#[derive(Serialize)]
pub struct CredDefVerificada {
    pub id: String,
    pub hash: String,
    pub emissor: String,
}

// motivo da recusa se o DID nao resolve ou esta desativado na indy_besu. A
// nova CRLV e emitida depois do pagamento e o DetranEmissor exige os DIDs
// ativos, entao isso e conferido antes, na AuthN/Z
pub fn motivo_did_inativo(did: &str, resolvido: &indy_besu_vdr::DidDocumentWithMeta) -> Option<String> {
    if let Some(erro) = &resolvido.did_resolution_metadata.error {
        return Some(format!("DID {did} nao resolvido ({erro:?})"));
    }
    if resolvido.did_document_metadata.deactivated == Some(true) {
        return Some(format!("DID desativado: {did}"));
    }
    if resolvido.did_document.is_none() {
        return Some(format!("DID {did} sem documento"));
    }
    None
}

impl Veredito {
    pub fn recusa(motivo: String) -> Veredito {
        Veredito {
            valida: false,
            motivo: Some(motivo),
            desatualizada: false,
            revelados: BTreeMap::new(),
            titular: None,
            cred_defs: Vec::new(),
        }
    }
}

impl Verifier {
    // pedido de prova de teste da poc: revela o atributo name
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
                return Ok(Veredito {
                    desatualizada: true,
                    ..Veredito::recusa(format!(
                        "estado de revogacao desatualizado em {} (prova de {momento}, ultima entrada {})",
                        rev_id.0, atual.timestamp
                    ))
                });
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
                desatualizada: false,
                revelados,
                titular: None,
                cred_defs: Vec::new(),
            }),
            Ok(false) => Ok(Veredito::recusa("prova criptografica invalida".to_string())),
            Err(e) => Ok(Veredito::recusa(e)),
        }
    }

    // mensagem que o titular assina (EIP-191): o nome do pedido (papel e placa)
    // e o nonce. Numa carteira real, e o texto mostrado antes de assinar.
    pub fn mensagem_do_titular(pedido: &Value) -> Result<String, String> {
        let campo = |nome: &str| {
            pedido[nome]
                .as_str()
                .filter(|v| !v.is_empty())
                .ok_or_else(|| format!("pedido de prova sem {nome}"))
        };
        Ok(format!("Detran: {}\nnonce: {}", campo("name")?, campo("nonce")?))
    }

    // verificacao do Detran: a prova AnonCreds, a assinatura do titular sobre
    // o pedido (todo did_titular revelado tem de ser de quem assinou) e as
    // CredDefs, que precisam ser do DID do Detran
    pub async fn verificar_detran(
        ledger: &BesuLedger,
        proof_request: &PresentationRequest,
        proof: &Presentation,
        assinatura_do_titular: &str,
        did_detran: &str,
    ) -> Result<Veredito, String> {
        let mut veredito = Self::verificar(ledger, proof_request, proof).await?;
        if !veredito.valida {
            return Ok(veredito);
        }

        let mensagem = Self::mensagem_do_titular(&json!(proof_request))?;
        let titular = match assinatura::signatario(&mensagem, assinatura_do_titular) {
            Ok(did) => did,
            Err(e) => return Ok(Veredito::recusa(e)),
        };
        let dids: Vec<&String> = veredito
            .revelados
            .values()
            .filter_map(|item| item.get("did_titular"))
            .collect();
        if dids.is_empty() {
            return Ok(Veredito::recusa(
                "a prova nao revela did_titular".to_string(),
            ));
        }
        if let Some(outro) = dids.iter().find(|d| d.to_lowercase() != titular) {
            return Ok(Veredito::recusa(format!(
                "pedido assinado por {titular}, mas a credencial e de {outro}"
            )));
        }
        let resolvido = ledger.resolve_did(&titular).await?;
        if let Some(motivo) = motivo_did_inativo(&titular, &resolvido) {
            return Ok(Veredito::recusa(motivo));
        }

        let mut cred_defs: Vec<CredDefVerificada> = Vec::new();
        for id in &proof.identifiers {
            let novo = ledger.get_resource_mapping(&id.cred_def_id.0).await?;
            if cred_defs.iter().any(|c| c.id == novo.as_ref()) {
                continue;
            }
            let cred_def = ledger
                .resolve_cred_def(&indy_besu_vdr::CredentialDefinitionId::from(novo.as_ref()))
                .await?;
            if cred_def.issuer_id.as_ref() != did_detran {
                return Ok(Veredito::recusa(format!(
                    "CredDef {} emitida por {}, nao pelo Detran",
                    novo.as_ref(),
                    cred_def.issuer_id.as_ref()
                )));
            }
            cred_defs.push(CredDefVerificada {
                id: novo.as_ref().to_string(),
                hash: format!(
                    "0x{}",
                    assinatura::hex(&assinatura::keccak(novo.as_ref().as_bytes()))
                ),
                emissor: cred_def.issuer_id.as_ref().to_string(),
            });
        }

        veredito.titular = Some(titular);
        veredito.cred_defs = cred_defs;
        Ok(veredito)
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
