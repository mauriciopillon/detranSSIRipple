// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use crate::{ledger::BesuLedger, wallet::BesuWallet};
use indy_besu_vdr::{Address, Role, DID};

pub struct Trustee {
    pub besu_wallet: BesuWallet,
    pub besu_did: String,
    pub account: Address,
}

impl Trustee {
    // trustee de desenvolvimento do genesis do indy-besu (RoleControl)
    const SECP_PRIVATE_KEY: &'static str =
        "8bbbb1b345af56b560a5b20bd4b0ed1cd8cc9958a16262bc75118453cb546df7";

    pub fn setup() -> Trustee {
        let besu_wallet = BesuWallet::new(Some(Self::SECP_PRIVATE_KEY));
        let account = besu_wallet.account.clone();
        let besu_did = DID::build("ethr", None, account.as_ref());

        Trustee {
            besu_wallet,
            besu_did: besu_did.to_string(),
            account,
        }
    }

    pub async fn assign_besu_role(&self, ledger: &BesuLedger, role: &Role, to: &Address) {
        ledger
            .assign_role(&self.account, role, to, &self.besu_wallet)
            .await
    }
}
