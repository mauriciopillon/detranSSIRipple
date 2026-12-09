// Pedidos de prova do servico e os vereditos ja dados.
//
// O pedido e de uso unico, mas a verificacao e idempotente: verificar de novo a
// mesma prova (mesma prova e mesma assinatura) devolve a mesma resposta, porque
// quem chama pode ser o chaincode, que roda uma vez por endossante e pode ser
// reenviado pelo gateway. Outra prova para um pedido ja verificado e recusada.
// Com o servico em varias threads, duas verificacoes do mesmo pedido podem
// chegar juntas: a segunda espera a primeira (EmAndamento) e pega o veredito.

use crate::assinatura::{hex, keccak};
use serde_json::Value;
use std::collections::{HashMap, HashSet};

// validade de um pedido emitido e ainda nao verificado
pub const VALIDADE_PEDIDO_SEG: u64 = 600;
// por quanto tempo um veredito pode ser pedido de novo com a mesma prova
pub const VALIDADE_VEREDITO_SEG: u64 = 600;

// o que fazer com um POST /verificar
#[derive(Debug)]
pub enum Verificacao {
    // primeira verificacao: o pedido sai dos emitidos e deve ser verificado
    Nova { pedido: Value, criado: u64 },
    // a mesma prova ja foi verificada: devolve a resposta guardada
    Repetida(Value),
    // outra thread esta verificando este pedido: esperar e perguntar de novo
    EmAndamento,
}

#[derive(Default)]
pub struct Pedidos {
    // nonce -> (pedido, criado em)
    emitidos: HashMap<String, (Value, u64)>,
    // nonce -> (resumo da prova e da assinatura, resposta, verificado em)
    verificados: HashMap<String, (String, Value, u64)>,
    // nonces entre o Nova e o registrar/devolver
    em_verificacao: HashSet<String>,
}

// resumo da prova e da assinatura; o serde_json ordena as chaves dos objetos,
// entao a mesma prova da sempre o mesmo resumo
pub fn resumo(prova: &Value, assinatura: &str) -> String {
    let mut bytes = serde_json::to_vec(prova).unwrap_or_default();
    bytes.push(b'|');
    bytes.extend_from_slice(assinatura.as_bytes());
    hex(&keccak(&bytes))
}

impl Pedidos {
    pub fn emitir(&mut self, id: &str, pedido: Value, agora: u64) {
        self.limpar(agora);
        self.emitidos.insert(id.to_string(), (pedido, agora));
    }

    pub fn verificar(&mut self, id: &str, resumo: &str, agora: u64) -> Result<Verificacao, String> {
        self.limpar(agora);
        if let Some((guardado, resposta, _)) = self.verificados.get(id) {
            if guardado == resumo {
                return Ok(Verificacao::Repetida(resposta.clone()));
            }
            return Err(format!("pedido {id} ja verificado com outra prova"));
        }
        if self.em_verificacao.contains(id) {
            return Ok(Verificacao::EmAndamento);
        }
        let (pedido, criado) = self
            .emitidos
            .remove(id)
            .ok_or_else(|| format!("pedido {id} desconhecido ou expirado"))?;
        self.em_verificacao.insert(id.to_string());
        Ok(Verificacao::Nova { pedido, criado })
    }

    // guarda a resposta da primeira verificacao (aceita ou recusada)
    pub fn registrar(&mut self, id: &str, resumo: &str, resposta: Value, agora: u64) {
        self.em_verificacao.remove(id);
        self.verificados
            .insert(id.to_string(), (resumo.to_string(), resposta, agora));
    }

    // a verificacao falhou sem veredito (ex.: indy_besu fora do ar): o pedido
    // volta para poder ser verificado de novo
    pub fn devolver(&mut self, id: &str, pedido: Value, criado: u64) {
        self.em_verificacao.remove(id);
        self.emitidos.insert(id.to_string(), (pedido, criado));
    }

    fn limpar(&mut self, agora: u64) {
        self.emitidos
            .retain(|_, (_, criado)| agora - *criado < VALIDADE_PEDIDO_SEG);
        self.verificados
            .retain(|_, (_, _, quando)| agora - *quando < VALIDADE_VEREDITO_SEG);
    }
}
