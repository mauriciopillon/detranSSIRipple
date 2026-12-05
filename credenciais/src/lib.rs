// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

pub mod assinatura;
pub mod atestado;
pub mod carteira;
pub mod detran;
pub mod holder;
pub mod issuer;
pub mod ledger;
pub mod oraculo;
pub mod pagamento;
pub mod pedidos;
pub mod revogacao;
pub mod trustee;
pub mod verifier;
pub mod wallet;

#[cfg(test)]
mod test;
