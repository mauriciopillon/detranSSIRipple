// Conversao da revogacao entre a indy_besu (VDR, ids did:ethr, indices a
// partir de 0) e o indy-credx (ids legados, indices a partir de 1).
//
// O registro usa emissao por padrao: toda credencial nasce ativa e a rede so
// guarda as revogadas e o acumulador de cada entrada.

use indy_besu_vdr::{RevocationRegistryDefinition as DefVdr, RevocationStatusList};
use indy_credx::{
    anoncreds_clsignatures::{
        RevocationRegistry as RegistroCl, RevocationRegistryDelta as DeltaCl,
    },
    types::{RevocationRegistry, RevocationRegistryDefinition, RevocationRegistryDelta},
};
use serde_json::json;
use std::collections::HashSet;

// indice da credencial no indy-credx (1..=max) -> posicao na lista da rede
pub fn indice_na_rede(indice: u32) -> u32 {
    indice - 1
}

// definicao do registro no formato do indy-credx, com os ids legados
pub fn definicao_credx(
    def: &DefVdr,
    rev_reg_id_legado: &str,
    cred_def_id_legado: &str,
) -> Result<RevocationRegistryDefinition, String> {
    serde_json::from_value(json!({
        "ver": "1.0",
        "id": rev_reg_id_legado,
        "revocDefType": def.revoc_def_type,
        "tag": def.tag,
        "credDefId": cred_def_id_legado,
        "value": {
            "issuanceType": "ISSUANCE_BY_DEFAULT",
            "maxCredNum": def.value.max_cred_num,
            "publicKeys": {"accumKey": {"z": def.value.public_keys.accum_key.z}},
            "tailsHash": def.value.tails_hash,
            "tailsLocation": def.value.tails_location,
        },
    }))
    .map_err(|e| format!("definicao do registro de revogacao: {e}"))
}

// registro (acumulador) no formato do indy-credx
pub fn registro_credx(acumulador: &str) -> Result<RevocationRegistry, String> {
    serde_json::from_value(json!({"ver": "1.0", "value": {"accum": acumulador}}))
        .map_err(|e| format!("acumulador: {e}"))
}

// delta desde o inicio do registro: acumulador atual e todas as revogadas
pub fn delta_credx(lista: &RevocationStatusList) -> Result<RevocationRegistryDelta, String> {
    let registro: RegistroCl = serde_json::from_value(json!({"accum": lista.current_accumulator}))
        .map_err(|e| format!("acumulador: {e}"))?;
    let revogadas: HashSet<u32> = lista
        .revocation_list
        .iter()
        .enumerate()
        .filter(|(_, estado)| **estado != 0)
        .map(|(i, _)| i as u32 + 1)
        .collect();
    let delta = DeltaCl::from_parts(None, &registro, &HashSet::new(), &revogadas);
    serde_json::from_value(json!({"ver": "1.0", "value": delta}))
        .map_err(|e| format!("delta de revogacao: {e}"))
}
