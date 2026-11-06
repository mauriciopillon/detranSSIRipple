// Emissor do Detran como oraculo do DetranEmissor: atende uma solicitacao de
// emissao da nova CRLV (evento EmissaoSolicitada) revogando a CRLV anterior e
// emitindo a nova na carteira do comprador. O binario oraculo escuta o evento e
// grava o ack no contrato (confirmarEmissao ou recusarEmissao).
//
// Idempotente por pedido: a CRLV anterior ja revogada nao e revogada de novo e
// uma CRLV da placa ja emitida ao comprador depois da anterior e reaproveitada,
// entao reiniciar o oraculo no meio de um pedido nao emite duas vezes.

use crate::{
    carteira::Carteira,
    detran::{self, id_credencial, Emitida},
    ledger::BesuLedger,
};
use std::collections::BTreeMap;

pub const TIPO_CRLV: &str = "CRLV";

// dados do evento EmissaoSolicitada
#[derive(Debug, Clone)]
pub struct Solicitacao {
    pub pedido_id: String,
    pub placa: String,
    pub did_vendedor: String,
    pub did_comprador: String,
    pub crlv_anterior: String,
    pub cred_def_crlv: String,
    pub sequencia: u64,
}

// o que falta fazer para atender a solicitacao
#[derive(Debug, PartialEq)]
pub struct Plano {
    pub indice_anterior: u32,
    pub revogar: bool,
    // CRLV ja emitida ao comprador numa tentativa anterior
    pub nova: Option<u32>,
    // a nova CRLV mantem a validade do licenciamento da anterior
    pub validade: String,
}

#[derive(Debug, PartialEq)]
pub enum Erro {
    // a solicitacao nao pode ser atendida: vira recusarEmissao
    Recusa(String),
    // falha passageira (rede, arquivos): tenta de novo no proximo ciclo
    Falha(String),
}

// indice de "CRLV-<n>"
pub fn indice_crlv(id: &str) -> Result<u32, String> {
    id.strip_prefix("CRLV-")
        .and_then(|n| n.parse::<u32>().ok())
        .filter(|n| *n > 0)
        .ok_or_else(|| format!("id de CRLV invalido: {id}"))
}

// confere a solicitacao contra as CRLVs emitidas e monta o plano
pub fn planejar(
    cred_def_crlv: &str,
    emitidas: &[Emitida],
    s: &Solicitacao,
) -> Result<Plano, String> {
    if s.cred_def_crlv != cred_def_crlv {
        return Err(format!(
            "CredDef {} nao e a CredDef da CRLV do Detran",
            s.cred_def_crlv
        ));
    }
    let indice_anterior = indice_crlv(&s.crlv_anterior)?;
    let anterior = emitidas
        .iter()
        .find(|e| e.indice == indice_anterior)
        .ok_or_else(|| format!("{} nao foi emitida pelo Detran", s.crlv_anterior))?;
    if valor(anterior, "placa") != s.placa {
        return Err(format!(
            "{} e da placa {}, nao de {}",
            s.crlv_anterior,
            valor(anterior, "placa"),
            s.placa
        ));
    }
    if !valor(anterior, "did_titular").eq_ignore_ascii_case(&s.did_vendedor) {
        return Err(format!(
            "{} nao e do vendedor {}",
            s.crlv_anterior, s.did_vendedor
        ));
    }

    let nova = emitidas
        .iter()
        .filter(|e| e.indice > indice_anterior && !e.revogada)
        .find(|e| {
            valor(e, "placa") == s.placa
                && valor(e, "did_titular").eq_ignore_ascii_case(&s.did_comprador)
        })
        .map(|e| e.indice);

    Ok(Plano {
        indice_anterior,
        revogar: !anterior.revogada,
        nova,
        validade: valor(anterior, "validade").to_string(),
    })
}

fn valor<'a>(e: &'a Emitida, nome: &str) -> &'a str {
    e.valores.get(nome).map(String::as_str).unwrap_or_default()
}

// carteira do titular pelo DID (na poc as carteiras ficam no servico)
pub fn carteira_do_did(did: &str) -> Result<Carteira, String> {
    Carteira::listar()?
        .into_iter()
        .find(|c| c.did.eq_ignore_ascii_case(did))
        .ok_or_else(|| format!("nenhuma carteira com o DID {did}"))
}

// motivo que pode ir no ack do DetranEmissor (sem aspas, barra invertida nem
// caracteres de controle) e nao vazio
pub fn motivo_seguro(motivo: &str) -> String {
    let limpo: String = motivo
        .chars()
        .map(|c| match c {
            '"' => '\'',
            '\\' => '/',
            c if c.is_control() => ' ',
            c => c,
        })
        .collect();
    if limpo.trim().is_empty() {
        "falha na emissao".to_string()
    } else {
        limpo
    }
}

// revoga a CRLV anterior e emite a nova ao comprador; devolve o id da nova
pub async fn atender(ledger: &BesuLedger, s: &Solicitacao) -> Result<String, Erro> {
    let mut artefatos = detran::carregar().map_err(Erro::Falha)?;
    let art = artefatos
        .credencial(TIPO_CRLV)
        .ok_or_else(|| Erro::Falha("artefatos sem a CRLV".to_string()))?;
    let plano = planejar(&art.cred_def_id, &art.emitidas, s).map_err(Erro::Recusa)?;
    // a carteira e conferida antes de revogar: sem ela o pedido e recusado
    // com a CRLV anterior ainda valida
    let mut carteira = carteira_do_did(&s.did_comprador).map_err(Erro::Recusa)?;

    if plano.revogar {
        detran::revogar(ledger, &mut artefatos, TIPO_CRLV, plano.indice_anterior)
            .await
            .map_err(Erro::Falha)?;
    }
    let indice = match plano.nova {
        Some(indice) => indice,
        None => {
            let valores = BTreeMap::from([
                ("placa".to_string(), s.placa.clone()),
                ("validade".to_string(), plano.validade.clone()),
            ]);
            detran::emitir(&mut artefatos, TIPO_CRLV, &mut carteira, &valores)
                .map_err(Erro::Falha)?
        }
    };
    Ok(id_credencial(TIPO_CRLV, indice))
}

#[cfg(test)]
mod testes {
    use super::*;

    const CD: &str = "did:ethr:0xf17f/anoncreds/v0/CLAIM_DEF/did:ethr:0xf17f:CRLV:1.0/detran";
    const VEND: &str = "did:ethr:0xaaaa";
    const COMP: &str = "did:ethr:0xbbbb";

    fn emitida(indice: u32, titular: &str, placa: &str, revogada: bool) -> Emitida {
        Emitida {
            indice,
            carteira: format!("c{indice}"),
            valores: BTreeMap::from([
                ("did_titular".to_string(), titular.to_string()),
                ("placa".to_string(), placa.to_string()),
                ("validade".to_string(), "20271231".to_string()),
            ]),
            revogada,
        }
    }

    fn solicitacao(anterior: &str) -> Solicitacao {
        Solicitacao {
            pedido_id: "TRF-1".to_string(),
            placa: "ABC1D23".to_string(),
            did_vendedor: VEND.to_string(),
            did_comprador: COMP.to_string(),
            crlv_anterior: anterior.to_string(),
            cred_def_crlv: CD.to_string(),
            sequencia: 1,
        }
    }

    #[test]
    fn primeira_tentativa_revoga_e_emite() {
        let emitidas = [
            emitida(1, VEND, "ABC1D23", false),
            emitida(2, VEND, "XYZ9Z99", false),
        ];
        let plano = planejar(CD, &emitidas, &solicitacao("CRLV-1")).unwrap();
        assert_eq!(
            plano,
            Plano {
                indice_anterior: 1,
                revogar: true,
                nova: None,
                validade: "20271231".to_string()
            }
        );
    }

    #[test]
    fn retomada_nao_revoga_nem_emite_de_novo() {
        // DID em maiusculas no registro: a comparacao ignora a caixa
        let emitidas = [
            emitida(1, VEND, "ABC1D23", true),
            emitida(2, &COMP.to_uppercase(), "ABC1D23", false),
        ];
        let plano = planejar(CD, &emitidas, &solicitacao("CRLV-1")).unwrap();
        assert!(!plano.revogar);
        assert_eq!(plano.nova, Some(2));

        // revogada mas ainda sem a nova (queda entre revogar e emitir)
        let plano = planejar(CD, &emitidas[..1], &solicitacao("CRLV-1")).unwrap();
        assert!(!plano.revogar);
        assert_eq!(plano.nova, None);
    }

    #[test]
    fn crlv_do_comprador_anterior_a_venda_nao_conta() {
        // CRLV da mesma placa emitida ao comprador antes da anterior (dono antigo)
        let emitidas = [
            emitida(1, COMP, "ABC1D23", false),
            emitida(2, VEND, "ABC1D23", false),
        ];
        assert_eq!(
            planejar(CD, &emitidas, &solicitacao("CRLV-2"))
                .unwrap()
                .nova,
            None
        );
    }

    #[test]
    fn recusas() {
        let emitidas = [
            emitida(1, VEND, "ABC1D23", false),
            emitida(2, COMP, "XYZ9Z99", false),
        ];
        let casos = [
            (solicitacao("CRLV-9"), "nao foi emitida"),
            (solicitacao("CNH-1"), "id de CRLV invalido"),
            (solicitacao("CRLV-0"), "id de CRLV invalido"),
            (solicitacao("CRLV-2"), "e da placa XYZ9Z99"),
            (
                Solicitacao {
                    did_vendedor: COMP.to_string(),
                    ..solicitacao("CRLV-1")
                },
                "nao e do vendedor",
            ),
            (
                Solicitacao {
                    cred_def_crlv: "outra".to_string(),
                    ..solicitacao("CRLV-1")
                },
                "nao e a CredDef",
            ),
        ];
        for (s, esperado) in casos {
            let erro = planejar(CD, &emitidas, &s).unwrap_err();
            assert!(erro.contains(esperado), "{erro} nao contem {esperado}");
        }
    }

    #[test]
    fn motivo_sem_quebrar_o_json() {
        assert_eq!(motivo_seguro("a \"b\" c\\d\ne"), "a 'b' c/d e");
        assert_eq!(motivo_seguro(" "), "falha na emissao");
    }
}
