// Copyright (c) 2024 DSR Corporation, Denver, Colorado.
// https://www.dsr-corporation.com
// SPDX-License-Identifier: Apache-2.0

use ed25519_dalek::{Signer, SigningKey};
use indy_besu_vdr::{Address, BasicSigner};

// chave ed25519 do DID, usada para assinar credenciais e VPs
pub struct IndyWallet {
    pub did: String,
    pub edkey: String,
    key: SigningKey,
}

impl IndyWallet {
    // seed de 32 bytes, como no Indy; sem seed, chave aleatoria
    pub fn new(seed: Option<&str>) -> IndyWallet {
        let key = match seed {
            Some(seed) => {
                SigningKey::from_bytes(seed.as_bytes().try_into().expect("seed de 32 bytes"))
            }
            None => SigningKey::generate(&mut rand::rngs::OsRng),
        };

        let verkey_bytes = key.verifying_key().to_bytes();
        let did = bs58::encode(&verkey_bytes[0..16]).into_string();
        let edkey = bs58::encode(verkey_bytes.as_ref()).into_string();

        IndyWallet { did, edkey, key }
    }

    pub fn sign(&self, bytes: &[u8]) -> Vec<u8> {
        self.key.sign(bytes).to_bytes().to_vec()
    }
}

// conta secp256k1 da indy_besu (did:ethr e assinatura das transacoes)
pub struct BesuWallet {
    pub account: Address,
    pub secpkey: String,
    pub signer: BasicSigner,
}

impl BesuWallet {
    pub fn new(private_key: Option<&str>) -> BesuWallet {
        let private_key = private_key.map(|key| key.strip_prefix("0x").unwrap_or(key));
        let mut signer = BasicSigner::new().unwrap();
        let (account, public_key) = signer.create_key(private_key).unwrap();
        let secpkey = bs58::encode(public_key).into_string();
        BesuWallet {
            account,
            secpkey,
            signer,
        }
    }
}
