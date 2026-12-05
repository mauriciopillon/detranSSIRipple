// Emissor do Detran como oraculo do DetranEmissor: atende as solicitacoes de
// emissao da nova CRLV (evento EmissaoSolicitada) em lote. preparar_lote reserva
// o indice da nova CRLV de cada comprador e assina uma entrada que revoga todas
// as anteriores; o binario oraculo manda tudo ao contrato numa transacao so
// (confirmarEmissoes, que publica a revogacao e grava um ack por pedido) e,
// confirmada a transacao, concluir_lote grava a revogacao local e entrega as
// novas CRLVs nas carteiras. Assim nunca ha duas CRLVs validas da placa nem ack
// sem a anterior revogada.
//
// O pagamento ja foi feito, entao nada e recusado: toda falha vira nova
// tentativa daquele pedido (Fila), com espera crescente, e o que depende do
// Detran (dados inconsistentes, carteira faltando) gera aviso no log.
//
// Idempotente por pedido: a CRLV anterior ja revogada nao e revogada de novo e a
// CRLV da placa ja reservada (ou emitida) ao comprador depois da anterior e
// reaproveitada, entao tentar de novo (sozinho ou em outro lote) ou reiniciar o
// oraculo no meio de um pedido nao revoga nem emite duas vezes. A CRLV reservada
// de um pedido ja confirmado (queda depois da transacao) e entregue em
// entregar_reservada.

use crate::{
    carteira::Carteira,
    detran::{self, id_credencial, ArtefatosDetran, Emitida, RevogacaoAssinada},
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
    // CRLV ja reservada (ou emitida) ao comprador numa tentativa anterior
    pub nova: Option<u32>,
    // a nova CRLV mantem a validade do licenciamento da anterior
    pub validade: String,
}

// as duas tentam de novo; so muda o aviso
#[derive(Debug, PartialEq)]
pub enum Erro {
    // precisa do Detran (solicitacao que nao bate com as CRLVs emitidas,
    // carteira do comprador faltando): avisa ja na primeira tentativa
    Impedimento(String),
    // falha passageira (rede, arquivos)
    Falha(String),
}

impl Erro {
    pub fn texto(&self) -> &str {
        match self {
            Erro::Impedimento(e) | Erro::Falha(e) => e,
        }
    }
}

// a partir de quantas tentativas uma falha passageira vira aviso ao Detran
pub const AVISO_TENTATIVAS: u32 = 5;

// espera antes da tentativa seguinte: base, 2*base, 4*base... ate o maximo
pub fn espera(tentativas: u32, base: u64, maximo: u64) -> u64 {
    let fator = 1u64 << tentativas.saturating_sub(1).min(32);
    base.saturating_mul(fator).min(maximo).max(base.min(maximo))
}

// pedidos aguardando emissao, cada um com as proprias tentativas: um pedido que
// falha nao segura os outros
#[derive(Debug)]
pub struct Fila {
    base: u64,
    maximo: u64,
    itens: BTreeMap<String, Pendente>,
}

#[derive(Debug)]
struct Pendente {
    solicitacao: Solicitacao,
    tentativas: u32,
    proxima: u64,
}

impl Fila {
    pub fn nova(base: u64, maximo: u64) -> Fila {
        Fila {
            base,
            maximo,
            itens: BTreeMap::new(),
        }
    }

    // inclui para tentar ja; um pedido que ja esta na fila fica como esta
    pub fn incluir(&mut self, s: Solicitacao, agora: u64) {
        self.itens.entry(s.pedido_id.clone()).or_insert(Pendente {
            solicitacao: s,
            tentativas: 0,
            proxima: agora,
        });
    }

    // solicitacoes cuja vez chegou
    pub fn prontas(&self, agora: u64) -> Vec<Solicitacao> {
        self.itens
            .values()
            .filter(|p| p.proxima <= agora)
            .map(|p| p.solicitacao.clone())
            .collect()
    }

    // atendida (ou ja atendida no contrato): sai da fila
    pub fn concluir(&mut self, pedido_id: &str) {
        self.itens.remove(pedido_id);
    }

    // reagenda depois de uma falha; devolve as tentativas feitas e a espera
    pub fn falhou(&mut self, pedido_id: &str, agora: u64) -> Option<(u32, u64)> {
        let p = self.itens.get_mut(pedido_id)?;
        p.tentativas += 1;
        let espera = espera(p.tentativas, self.base, self.maximo);
        p.proxima = agora + espera;
        Some((p.tentativas, espera))
    }

    pub fn tamanho(&self) -> usize {
        self.itens.len()
    }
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

// pedido do lote pronto para a transacao de confirmacao
#[derive(Debug, Clone)]
pub struct Item {
    pub solicitacao: Solicitacao,
    // indice reservado ao comprador (id CRLV-<indice> no ack)
    pub indice: u32,
    pub id_crlv: String,
    // a CRLV anterior entra na revogacao do lote (false: ja estava revogada)
    pub revoga: bool,
}

// pedidos confirmados numa transacao so
#[derive(Debug)]
pub struct Lote {
    pub itens: Vec<Item>,
    // uma entrada com todas as anteriores a revogar; None se todas ja estavam
    // revogadas (confirmarEmissoesSemRevogar)
    pub revogacao: Option<RevogacaoAssinada>,
}

// confere as solicitacoes, reserva as novas CRLVs e assina uma entrada que
// revoga todas as anteriores; nada sai da maquina do Detran ate a transacao.
// A solicitacao que nao pode entrar volta com o erro e tenta de novo sozinha,
// sem segurar as outras. `sincronizar` acerta antes o acumulador local com a
// rede (ao subir e depois de uma falha): a leitura percorre todas as entradas do
// registro, e no caminho normal o local ja esta certo (o VDR recusa a entrada se
// o acumulador anterior nao for o da rede)
pub async fn preparar_lote(
    ledger: &BesuLedger,
    solicitacoes: &[Solicitacao],
    sincronizar: bool,
) -> Result<(Lote, Vec<(Solicitacao, Erro)>), Erro> {
    let mut artefatos = detran::carregar().map_err(Erro::Falha)?;
    if sincronizar
        && detran::sincronizar_revogacao(ledger, &mut artefatos, TIPO_CRLV)
            .await
            .map_err(Erro::Falha)?
    {
        eprintln!("[oraculo] acumulador e revogadas da CRLV acertados com a indy_besu");
    }
    let mut itens = Vec::new();
    let mut fora = Vec::new();
    let mut anteriores = Vec::new();
    for s in solicitacoes {
        match preparar_item(&mut artefatos, s, &anteriores) {
            Ok((item, anterior)) => {
                if item.revoga {
                    anteriores.push(anterior);
                }
                itens.push(item);
            }
            Err(e) => fora.push((s.clone(), e)),
        }
    }
    let revogacao = if anteriores.is_empty() {
        None
    } else {
        Some(
            detran::revogacao_assinada(ledger, &artefatos, TIPO_CRLV, &anteriores)
                .await
                .map_err(Erro::Falha)?,
        )
    };
    Ok((Lote { itens, revogacao }, fora))
}

// um pedido do lote: plano, carteira do comprador e reserva (ou a reserva de
// uma tentativa anterior); devolve tambem o indice da CRLV anterior
fn preparar_item(
    artefatos: &mut ArtefatosDetran,
    s: &Solicitacao,
    anteriores: &[u32],
) -> Result<(Item, u32), Erro> {
    let art = artefatos
        .credencial(TIPO_CRLV)
        .ok_or_else(|| Erro::Falha("artefatos sem a CRLV".to_string()))?;
    let plano = planejar(&art.cred_def_id, &art.emitidas, s).map_err(Erro::Impedimento)?;
    if anteriores.contains(&plano.indice_anterior) {
        return Err(Erro::Falha(format!(
            "{} ja esta em outro pedido do lote",
            s.crlv_anterior
        )));
    }
    // a carteira e conferida antes de reservar: sem ela o pedido espera com a
    // CRLV anterior ainda valida
    let carteira = carteira_do_did(&s.did_comprador).map_err(Erro::Impedimento)?;
    let indice = match plano.nova {
        Some(indice) => indice,
        None => {
            let valores = BTreeMap::from([
                ("placa".to_string(), s.placa.clone()),
                ("validade".to_string(), plano.validade.clone()),
            ]);
            detran::reservar(artefatos, TIPO_CRLV, &carteira, &valores).map_err(Erro::Falha)?
        }
    };
    Ok((
        Item {
            solicitacao: s.clone(),
            indice,
            id_crlv: id_credencial(TIPO_CRLV, indice),
            revoga: plano.revogar,
        },
        plano.indice_anterior,
    ))
}

// depois da transacao confirmada: grava a revogacao local e entrega as novas
// CRLVs. Se cair no meio, os pedidos ja estao CONFIRMADA e entregar_reservada
// termina a entrega
pub fn concluir_lote(lote: &Lote) -> Result<(), Erro> {
    let mut artefatos = detran::carregar().map_err(Erro::Falha)?;
    if let Some(r) = &lote.revogacao {
        detran::concluir_revogacao(&mut artefatos, TIPO_CRLV, &r.indices, &r.novo_acumulador)
            .map_err(Erro::Falha)?;
    }
    for item in &lote.itens {
        let mut carteira =
            carteira_do_did(&item.solicitacao.did_comprador).map_err(Erro::Impedimento)?;
        detran::entregar(&mut artefatos, TIPO_CRLV, item.indice, &mut carteira)
            .map_err(Erro::Falha)?;
    }
    Ok(())
}

// pedido ja confirmado no contrato com a nova CRLV ainda reservada (o oraculo
// caiu depois da transacao): entrega e devolve o id; None se nao ha o que entregar
pub fn entregar_reservada(s: &Solicitacao) -> Result<Option<String>, Erro> {
    let mut artefatos = detran::carregar().map_err(Erro::Falha)?;
    let art = artefatos
        .credencial(TIPO_CRLV)
        .ok_or_else(|| Erro::Falha("artefatos sem a CRLV".to_string()))?;
    if !art.emitidas.iter().any(|e| e.reservada) {
        return Ok(None);
    }
    let Ok(Plano {
        nova: Some(indice), ..
    }) = planejar(&art.cred_def_id, &art.emitidas, s)
    else {
        return Ok(None);
    };
    if !art
        .emitidas
        .iter()
        .any(|e| e.indice == indice && e.reservada)
    {
        return Ok(None);
    }
    let mut carteira = carteira_do_did(&s.did_comprador).map_err(Erro::Impedimento)?;
    detran::entregar(&mut artefatos, TIPO_CRLV, indice, &mut carteira).map_err(Erro::Falha)?;
    Ok(Some(id_credencial(TIPO_CRLV, indice)))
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
            reservada: false,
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

    // reservada ao comprador numa tentativa anterior (ainda sem entrega): e
    // reaproveitada, nao reserva outra
    #[test]
    fn reserva_anterior_e_reaproveitada() {
        let mut reservada = emitida(2, COMP, "ABC1D23", false);
        reservada.reservada = true;
        let emitidas = [emitida(1, VEND, "ABC1D23", false), reservada];
        let plano = planejar(CD, &emitidas, &solicitacao("CRLV-1")).unwrap();
        assert!(plano.revogar);
        assert_eq!(plano.nova, Some(2));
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

    // solicitacao que nao bate com as CRLVs emitidas: impedimento (o oraculo
    // tenta de novo e avisa o Detran), nunca recusa
    #[test]
    fn impedimentos() {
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
    fn espera_cresce_ate_o_maximo() {
        let esperas: Vec<u64> = (1..=7).map(|t| espera(t, 3, 60)).collect();
        assert_eq!(esperas, [3, 6, 12, 24, 48, 60, 60]);
        assert_eq!(espera(0, 3, 60), 3);
        assert_eq!(espera(1000, 3, 60), 60);
    }

    // cada pedido tem a sua vez: o que falha espera, o outro segue
    #[test]
    fn fila_por_pedido() {
        let mut fila = Fila::nova(3, 60);
        let a = Solicitacao {
            pedido_id: "TRF-a".to_string(),
            ..solicitacao("CRLV-1")
        };
        let b = Solicitacao {
            pedido_id: "TRF-b".to_string(),
            ..solicitacao("CRLV-1")
        };
        fila.incluir(a.clone(), 100);
        fila.incluir(b, 100);
        assert_eq!(fila.prontas(100).len(), 2);

        assert_eq!(fila.falhou("TRF-a", 100), Some((1, 3)));
        let ids = |v: Vec<Solicitacao>| v.into_iter().map(|s| s.pedido_id).collect::<Vec<_>>();
        assert_eq!(ids(fila.prontas(101)), ["TRF-b"]);
        fila.concluir("TRF-b");
        assert_eq!(ids(fila.prontas(103)), ["TRF-a"]);

        // o mesmo evento lido de novo nao zera as tentativas
        fila.incluir(a, 103);
        assert_eq!(fila.falhou("TRF-a", 103), Some((2, 6)));
        assert!(fila.prontas(108).is_empty());
        assert_eq!(ids(fila.prontas(109)), ["TRF-a"]);
        assert_eq!(fila.tamanho(), 1);
        assert_eq!(fila.falhou("TRF-x", 109), None);
    }
}
