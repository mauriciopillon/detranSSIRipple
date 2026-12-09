// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
O MSP do Fabric em Solidity: decide se uma assinatura vem de uma identidade
válida de uma organização confiável, e se um conjunto de assinaturas satisfaz
uma política.

FabricMSP (equivale ao pacote msp do Fabric):
  - parseConfig lê o MSPConfig da org (CAs raiz, admins, NodeOUs);
  - validIdentities confere, para cada assinatura: org conhecida, certificado
    emitido por exatamente uma CA raiz da org, identidade não repetida e
    assinatura ECDSA válida; e classifica a identidade (member, admin,
    client, peer, orderer) pelos OUs do certificado;
  - satisfiesRole diz se uma identidade cumpre um papel (MSPRole).
FabricPolicy (equivale ao cauthdsl): lê a SignaturePolicy e avalia as regras
SignedBy e NOutOf, do mesmo jeito que o Fabric.

Fail closed: o que o projeto não usa (certificados intermediários, CRL, OU
identifiers, outros hashes, principals que não sejam ROLE) faz reverter com
FabricMSPUnsupported ou FabricPolicyUnsupported, em vez de ser aceito sem
verificação.
*/
import {P256} from "@openzeppelin/contracts/utils/cryptography/P256.sol";
import {ProtoBufRuntime} from "yui-ibc-solidity/proto/ProtoBufRuntime.sol";
import {FabricProtoWire} from "../proto/FabricMSPClientState.sol";
import {FabricX509} from "./FabricX509.sol";

library FabricMSP {
    error FabricMSPUnsupported(uint256 reason);

    // motivos de FabricMSPUnsupported 
    uint256 internal constant UNSUPPORTED_MSP_TYPE = 1; 
    uint256 internal constant UNSUPPORTED_INTERMEDIATE_CERTS = 2;
    uint256 internal constant UNSUPPORTED_REVOCATION_LIST = 3;
    uint256 internal constant UNSUPPORTED_OU_IDENTIFIERS = 4;
    uint256 internal constant UNSUPPORTED_HASH_FUNCTION = 5;
    uint256 internal constant UNSUPPORTED_ROOT_CERT = 6; 
    uint256 internal constant UNSUPPORTED_NODE_OU_CERT = 7;
    uint256 internal constant NO_ROOT_CERTS = 8;

    uint256 internal constant P256_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551;

    struct NodeOU {
        bool set;
        bytes32 ouHash; 
        bool hasCert;
        bytes32 certTbsHash; 
    }

    struct MSP {
        bytes32 nameHash;
        FabricX509.Cert[] roots;
        bytes32[] rootPemHashes; 
        bytes32[] adminTbsHashes;
        bool ouEnforcement;
        NodeOU client;
        NodeOU peer;
        NodeOU admin;
        NodeOU orderer;
    }

    struct Identity {
        bytes32 mspHash;
        bool valid;
        bool listedAdmin; 
        bool hasClientOU;
        bool hasPeerOU;
        bool hasAdminOU;
        bool hasOrdererOU;
    }

    // ------------------------------------------------------------------
    // MSPConfig (msp.MSPConfig{type=1, config=2} → FabricMSPConfig)
    // ------------------------------------------------------------------
    // parseConfig lê o MSPConfig (tipo + FabricMSPConfig). Só aceita o tipo
    // FABRIC (0).
    function parseConfig(bytes memory bs) internal pure returns (MSP memory m) {
        uint256 end = 32 + bs.length;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        bytes memory fabricConfig;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                if (v != 0) revert FabricMSPUnsupported(UNSUPPORTED_MSP_TYPE);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (fabricConfig, p) = FabricProtoWire.readBytes(p, bs, end);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        _parseFabricConfig(fabricConfig, m);
    }

    // _parseFabricConfig lê o FabricMSPConfig: nome, CAs raiz (precisam ser CA
    // P-256), admins, crypto config e NodeOUs. Campos fora do recorte suportado
    // revertem; os que não entram na validação de assinatura são pulados.
    function _parseFabricConfig(bytes memory bs, MSP memory m) private pure {
        uint256 end = 32 + bs.length;
        m.roots = new FabricX509.Cert[](FabricProtoWire.count(32, bs, end, 2));
        m.rootPemHashes = new bytes32[](m.roots.length);
        m.adminTbsHashes = new bytes32[](FabricProtoWire.count(32, bs, end, 4));
        if (m.roots.length == 0) revert FabricMSPUnsupported(NO_ROOT_CERTS);
        uint256 iRoot;
        uint256 iAdmin;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        bytes memory b;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (b, p) = FabricProtoWire.readBytes(p, bs, end);
                m.nameHash = keccak256(b);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (b, p) = FabricProtoWire.readBytes(p, bs, end);
                FabricX509.Cert memory root = FabricX509.parse(FabricX509.pemToDer(b));
                // validateCAIdentity exige CA; o resto é o recorte suportado
                if (!root.isCA || !root.keyIsP256 || root.hasUnhandledCritical) {
                    revert FabricMSPUnsupported(UNSUPPORTED_ROOT_CERT);
                }
                m.rootPemHashes[iRoot] = keccak256(b);
                m.roots[iRoot++] = root;
            } else if (f == 3) {
                revert FabricMSPUnsupported(UNSUPPORTED_INTERMEDIATE_CERTS);
            } else if (f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (b, p) = FabricProtoWire.readBytes(p, bs, end);
                m.adminTbsHashes[iAdmin++] = FabricX509.parse(FabricX509.pemToDer(b)).tbsHash;
            } else if (f == 5) {
                revert FabricMSPUnsupported(UNSUPPORTED_REVOCATION_LIST);
            } else if (f == 7) {
                revert FabricMSPUnsupported(UNSUPPORTED_OU_IDENTIFIERS);
            } else if (f == 8) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                _checkCryptoConfig(bs, start, next);
                p = next;
            } else if (f == 11) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                _parseNodeOUs(bs, start, next, m);
                p = next;
            } else {
                // signing_identity (6), tls_root_certs (9),
                // tls_intermediate_certs (10): não entram na validação de
                // identidade de assinatura
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        // NodeOU com certificado: tem que ser uma das raízes
        _checkNodeOUCert(m.client, m);
        _checkNodeOUCert(m.peer, m);
        _checkNodeOUCert(m.admin, m);
        _checkNodeOUCert(m.orderer, m);
    }

    // _checkCryptoConfig aceita só o padrão do Fabric: família SHA2 e hash
    // SHA256 (ou campos vazios).
    function _checkCryptoConfig(bytes memory bs, uint256 p, uint256 end) private pure {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        bytes memory b;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1 || f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (b, p) = FabricProtoWire.readBytes(p, bs, end);
                bytes32 h = keccak256(b);
                if (b.length != 0 && h != (f == 1 ? keccak256("SHA2") : keccak256("SHA256"))) {
                    revert FabricMSPUnsupported(UNSUPPORTED_HASH_FUNCTION);
                }
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _parseNodeOUs lê os NodeOUs: se estão ativados e o OU de cada papel
    // (client, peer, admin, orderer).
    function _parseNodeOUs(bytes memory bs, uint256 p, uint256 end, MSP memory m) private pure {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                m.ouEnforcement = v != 0;
            } else if (f >= 2 && f <= 5) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                NodeOU memory ou = _parseOUIdentifier(bs, start, next, m);
                if (f == 2) m.client = ou;
                else if (f == 3) m.peer = ou;
                else if (f == 4) m.admin = ou;
                else m.orderer = ou;
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _parseOUIdentifier lê o OU de um papel e, se houver, o certificado ao
    // qual ele está preso.
    function _parseOUIdentifier(bytes memory bs, uint256 p, uint256 end, MSP memory m)
        private
        pure
        returns (NodeOU memory ou)
    {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        bytes memory b;
        ou.set = true;
        ou.ouHash = keccak256("");
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1 || f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (b, p) = FabricProtoWire.readBytes(p, bs, end);
                if (f == 1) {
                    if (b.length != 0) {
                        ou.hasCert = true;
                        ou.certTbsHash = _certTbsHash(b, m);
                    }
                } else {
                    ou.ouHash = keccak256(b);
                }
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _certTbsHash devolve o hash do TBS de um certificado PEM. O MSPConfig
    // real repete o PEM da CA em cada NodeOU, então, se o PEM for igual ao de
    // uma raiz já lida, reaproveita o hash em vez de ler o certificado de novo
    // (~500k gas cada).
    function _certTbsHash(bytes memory pem, MSP memory m) private pure returns (bytes32) {
        bytes32 h = keccak256(pem);
        for (uint256 i = 0; i < m.rootPemHashes.length; i++) {
            if (m.rootPemHashes[i] == h && m.roots[i].tbsHash != bytes32(0)) return m.roots[i].tbsHash;
        }
        return FabricX509.parse(FabricX509.pemToDer(pem)).tbsHash;
    }

    // _checkNodeOUCert: se um NodeOU aponta para um certificado, ele precisa
    // ser uma das CAs raiz.
    function _checkNodeOUCert(NodeOU memory ou, MSP memory m) private pure {
        if (!ou.set || !ou.hasCert) return;
        for (uint256 i = 0; i < m.roots.length; i++) {
            if (m.roots[i].tbsHash == ou.certTbsHash) return;
        }
        revert FabricMSPUnsupported(UNSUPPORTED_NODE_OU_CERT);
    }

    // ------------------------------------------------------------------
    // Identidades: SerializedIdentity{mspid=1, id_bytes=2 (PEM)}
    // ------------------------------------------------------------------
    // validIdentities devolve, das assinaturas recebidas, só as identidades
    // válidas (ver _toIdentity), sem repetir a mesma identidade.
    function validIdentities(
        MSP[] memory msps,
        bytes[] memory serializedIdentities,
        bytes[] memory datas,
        bytes[] memory signatures
    ) internal view returns (Identity[] memory ids) {
        uint256 n = signatures.length;
        ids = new Identity[](n);
        bytes32[] memory seen = new bytes32[](n);
        uint256 k;
        for (uint256 i = 0; i < n; i++) {
            (bool ok, Identity memory id, bytes32 key) =
                _toIdentity(msps, serializedIdentities[i], datas[i], signatures[i], seen, k);
            if (ok) {
                ids[k] = id;
                seen[k] = key;
                k++;
            }
        }
        assembly {
            mstore(ids, k)
        }
    }

    // Resolved e uma identidade validada sem olhar assinatura: a org, a chave
    // de deduplicacao, a chave publica e o indice do MSP da org. So depende
    // dos MSPConfigs e dos bytes da identidade (a cadeia e conferida em
    // NotBefore + 1, nao no relogio), entao pode ser guardada.
    struct Resolved {
        Identity id;
        bytes32 key;
        uint256 pubX;
        uint256 pubY;
        uint256 mspIndex;
    }

    // resolveIdentity valida uma identidade: org conhecida, chave P-256 e
    // cadeia ate exatamente uma CA raiz; e classifica pelos OUs. A chave de
    // deduplicacao e o hash do TBS, que nao muda se a assinatura da CA for
    // "maleada" (S alto ou baixo).
    function resolveIdentity(MSP[] memory msps, bytes memory serialized)
        internal
        view
        returns (bool ok, Resolved memory r)
    {
        (bytes memory mspid, bytes memory idBytes) = _decodeSerializedIdentity(serialized);
        r.id.mspHash = keccak256(mspid);
        bool found;
        (found, r.mspIndex) = _findMSP(msps, r.id.mspHash);
        if (!found) return (false, r); // MSPManager: "MSP x is unknown"
        MSP memory m = msps[r.mspIndex];

        FabricX509.Cert memory cert = FabricX509.parse(FabricX509.pemToDer(idBytes));
        if (!cert.keyIsP256) return (false, r); // KeyImport: só P-256 neste recorte

        // newIdentity → sanitizeCert → getUniqueValidationChain
        (bool chainOk, uint256 ri) = _uniqueRoot(m, cert);
        if (!chainOk) return (false, r);

        // Id do Fabric = hash do cert; aqui o hash do TBS, que não muda
        // com a normalização low-S da assinatura da CA (sanitizeCert) -
        // senão o mesmo peer com a assinatura da CA "maleada" contaria
        // como duas identidades.
        r.key = keccak256(abi.encodePacked(r.id.mspHash, cert.tbsHash));
        r.pubX = cert.pubX;
        r.pubY = cert.pubY;
        _classify(m, cert, m.roots[ri], r.id);
        return (true, r);
    }

    // _toIdentity valida uma assinatura: identidade valida (resolveIdentity),
    // ainda nao vista e assinatura correta.
    function _toIdentity(
        MSP[] memory msps,
        bytes memory serialized,
        bytes memory data,
        bytes memory signature,
        bytes32[] memory seen,
        uint256 nSeen
    ) private view returns (bool ok, Identity memory id, bytes32 key) {
        Resolved memory r;
        (ok, r) = resolveIdentity(msps, serialized);
        if (!ok) return (false, r.id, 0);
        for (uint256 j = 0; j < nSeen; j++) {
            if (seen[j] == r.key) return (false, r.id, 0);
        }
        if (!verifySignature(r.pubX, r.pubY, data, signature)) return (false, r.id, 0);
        return (true, r.id, r.key);
    }

    // _decodeSerializedIdentity lê a SerializedIdentity: o MSP ID e o
    // certificado em PEM.
    function _decodeSerializedIdentity(bytes memory bs)
        private
        pure
        returns (bytes memory mspid, bytes memory idBytes)
    {
        uint256 end = 32 + bs.length;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (mspid, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (idBytes, p) = FabricProtoWire.readBytes(p, bs, end);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _findMSP procura a org pelo hash do nome.
    function _findMSP(MSP[] memory msps, bytes32 nameHash) private pure returns (bool, uint256) {
        for (uint256 i = 0; i < msps.length; i++) {
            if (msps[i].nameHash == nameHash) return (true, i);
        }
        return (false, 0);
    }

    // _uniqueRoot confere a cadeia do certificado como o x509.Verify do Fabric:
    // exatamente uma CA raiz da org precisa tê-lo assinado (válida no momento
    // NotBefore + 1s), e o próprio certificado não pode ser uma raiz. A
    // assinatura da CA é normalizada para S baixo antes, como o sanitizeCert do
    // Fabric.
    function _uniqueRoot(MSP memory m, FabricX509.Cert memory cert) private view returns (bool ok, uint256 idx) {
        if (!cert.sigAlgIsEcdsaSha256 || cert.hasUnhandledCritical || !cert.ekuAllowsServerAuth) {
            return (false, 0);
        }
        uint256 t = cert.notBefore + 1;
        if (t > cert.notAfter) return (false, 0);
        // sanitizeCert: assinatura da CA normalizada pra low-S
        uint256 s = cert.sigS > P256_N / 2 ? P256_N - cert.sigS : cert.sigS;
        uint256 found;
        for (uint256 i = 0; i < m.roots.length; i++) {
            FabricX509.Cert memory root = m.roots[i];
            if (root.tbsHash == cert.tbsHash) return (false, 0);
            if (root.subjectHash != cert.issuerHash) continue;
            if (t < root.notBefore || t > root.notAfter || !root.ekuAllowsServerAuth) continue;
            if (!P256.verify(cert.tbsHash, bytes32(cert.sigR), bytes32(s), bytes32(root.pubX), bytes32(root.pubY))) {
                continue;
            }
            found++;
            idx = i;
        }
        ok = found == 1;
    }

    // verifySignature confere uma assinatura ECDSA P-256 sobre SHA-256(data),
    // em DER; S alto é recusado, como no bccsp.
    function verifySignature(uint256 pubX, uint256 pubY, bytes memory data, bytes memory signature)
        internal
        view
        returns (bool)
    {
        (bool ok, uint256 r, uint256 s) = FabricX509.parseEcdsaSig(signature, 0, signature.length);
        if (!ok) return false;
        return P256.verify(sha256(data), bytes32(r), bytes32(s), bytes32(pubX), bytes32(pubY));
    }

    // _classify marca se a identidade é admin listado, se é válida (não pode
    // ser CA e, com NodeOUs ativados, precisa ter exatamente um OU de papel) e
    // quais OUs de papel ela tem.
    function _classify(MSP memory m, FabricX509.Cert memory cert, FabricX509.Cert memory root, Identity memory id)
        private
        pure
    {
        for (uint256 i = 0; i < m.adminTbsHashes.length; i++) {
            if (m.adminTbsHashes[i] == cert.tbsHash) id.listedAdmin = true;
        }
        bool valid = !cert.isCA;
        uint256 counter;
        for (uint256 i = 0; i < cert.ous.length; i++) {
            bytes32 h = keccak256(cert.ous[i]);
            bool isC = m.client.set && h == m.client.ouHash;
            bool isP = m.peer.set && h == m.peer.ouHash;
            bool isA = m.admin.set && h == m.admin.ouHash;
            bool isO = m.orderer.set && h == m.orderer.ouHash;
            id.hasClientOU = id.hasClientOU || isC;
            id.hasPeerOU = id.hasPeerOU || isP;
            id.hasAdminOU = id.hasAdminOU || isA;
            id.hasOrdererOU = id.hasOrdererOU || isO;
            if (m.ouEnforcement && counter <= 1 && (isC || isP || isA || isO)) {
                // o mapa validOUs do Go é por identificador de OU: se
                // mais de uma NodeOU usa o mesmo nome vale a última na
                // ordem client, peer, admin, orderer
                NodeOU memory nodeOU = isO ? m.orderer : (isA ? m.admin : (isP ? m.peer : m.client));
                if (nodeOU.hasCert && nodeOU.certTbsHash != root.tbsHash) valid = false;
                counter++;
            }
        }
        if (m.ouEnforcement && counter != 1) valid = false;
        id.valid = valid;
    }

    // ------------------------------------------------------------------
    // SatisfiesPrincipal para classification ROLE (MSPRole{msp_identifier, role})
    // MSP v3 (= v1.4.2 + v1.3 + pré-v1.3 em cascata).
    // ------------------------------------------------------------------

    uint256 internal constant ROLE_MEMBER = 0;
    uint256 internal constant ROLE_ADMIN = 1;
    uint256 internal constant ROLE_CLIENT = 2;
    uint256 internal constant ROLE_PEER = 3;
    uint256 internal constant ROLE_ORDERER = 4;

    // satisfiesRole diz se a identidade cumpre o papel pedido na org do
    // principal: member = válida; admin = listada nos admins ou com OU admin;
    // client, peer e orderer exigem NodeOUs ativados e o OU correspondente.
    function satisfiesRole(MSP[] memory msps, Identity memory id, bytes32 principalMspHash, uint256 role)
        internal
        pure
        returns (bool)
    {
        if (principalMspHash != id.mspHash) return false;
        (, uint256 mi) = _findMSP(msps, id.mspHash);
        bool ouEnforcement = msps[mi].ouEnforcement;
        if (role == ROLE_MEMBER) return id.valid;
        if (role == ROLE_ADMIN) {
            return id.listedAdmin || (ouEnforcement && id.valid && id.hasAdminOU);
        }
        if (!ouEnforcement) return false; // hasOURole: "NodeOUs not activated"
        if (role == ROLE_CLIENT) return id.valid && msps[mi].client.set && id.hasClientOU;
        if (role == ROLE_PEER) return id.valid && msps[mi].peer.set && id.hasPeerOU;
        if (role == ROLE_ORDERER) return id.valid && msps[mi].orderer.set && id.hasOrdererOU;
        return false;
    }
}

// ------------------------------------------------------------------
// cauthdsl: peer.ApplicationPolicy{signature_policy=1} →
// common.SignaturePolicyEnvelope{version=1, rule=2, identities=3}
// ------------------------------------------------------------------
library FabricPolicy {
    error FabricPolicyUnsupported(uint256 reason);
    error FabricPolicyMalformed();

    uint256 internal constant UNSUPPORTED_NOT_SIGNATURE_POLICY = 1; // channel_config_policy_reference
    uint256 internal constant UNSUPPORTED_PRINCIPAL_CLASSIFICATION = 2; // IDENTITY, OU, ANONYMITY, COMBINED

    struct Principal {
        bool isRole;
        bytes32 mspHash;
        uint256 role;
    }

    struct Envelope {
        uint256 ruleStart; // SignaturePolicy raiz em [ruleStart, ruleEnd) de `bs`
        uint256 ruleEnd;
        bool hasRule;
        Principal[] principals;
    }

    // decode lê a ApplicationPolicy, que precisa ser uma SignaturePolicy (não
    // aceita referência a política do channel), e guarda onde está a regra e
    // quais são os principals.
    function decode(bytes memory bs) internal pure returns (Envelope memory env) {
        uint256 end = 32 + bs.length;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        bool found;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                env = _decodeEnvelope(bs, start, next);
                found = true;
                p = next;
            } else if (f == 2) {
                revert FabricPolicyUnsupported(UNSUPPORTED_NOT_SIGNATURE_POLICY);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        // policy.go: "policy não é uma SignaturePolicy"
        if (!found) revert FabricPolicyUnsupported(UNSUPPORTED_NOT_SIGNATURE_POLICY);
        // compile(nil): "Empty policy element"
        if (!env.hasRule) revert FabricPolicyMalformed();
    }

    // _decodeEnvelope lê o SignaturePolicyEnvelope: a regra raiz e a lista de
    // principals.
    function _decodeEnvelope(bytes memory bs, uint256 p, uint256 end) private pure returns (Envelope memory env) {
        env.principals = new Principal[](FabricProtoWire.count(p, bs, end, 3));
        uint256 i;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                (env.ruleStart, env.ruleEnd, env.hasRule) = (start, next, true);
                p = next;
            } else if (f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                env.principals[i++] = _decodePrincipal(bs, start, next);
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _decodePrincipal lê um MSPPrincipal. Só o tipo ROLE (org + papel) é
    // suportado; os outros só fazem reverter se forem usados por uma regra.
    function _decodePrincipal(bytes memory bs, uint256 p, uint256 end) private pure returns (Principal memory pr) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        uint256 classification;
        uint256 start;
        uint256 next;
        bool hasPrincipal;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (classification, p) = FabricProtoWire.readVarint(p, bs, end);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                hasPrincipal = true;
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        // principal não-ROLE só é recusado se for referenciado por um
        // SignedBy (ver evaluate) - o Go também só o interpreta na hora.
        if (classification != 0) return pr;
        pr.isRole = true;
        pr.mspHash = keccak256("");
        if (!hasPrincipal) return pr;
        p = start;
        bytes memory mspid;
        while (p < next) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, next);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (mspid, p) = FabricProtoWire.readBytes(p, bs, next);
                pr.mspHash = keccak256(mspid);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, next);
                pr.role = v;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, next);
            }
        }
    }

    // evaluate avalia uma regra como o cauthdsl do Fabric. SignedBy usa a
    // primeira identidade ainda não usada que cumpre o principal; NOutOf conta
    // quantas regras filhas passam.
    function evaluate(
        bytes memory bs,
        uint256 p,
        uint256 end,
        Principal[] memory principals,
        FabricMSP.MSP[] memory msps,
        FabricMSP.Identity[] memory ids,
        bool[] memory used
    ) internal pure returns (bool) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        uint256 start;
        uint256 next;
        // oneof: vale o último campo visto (semântica proto3)
        uint256 kind; // 0 nenhum, 1 signed_by, 2 n_out_of
        uint256 signedBy;
        uint256 nStart;
        uint256 nEnd;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                (kind, signedBy) = (1, v);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                (kind, nStart, nEnd) = (2, start, next);
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        if (kind == 1) {
            // int32 negativo chega como varint de 64 bits → fora do range
            if (signedBy >= principals.length) revert FabricPolicyMalformed();
            Principal memory pr = principals[signedBy];
            if (!pr.isRole) revert FabricPolicyUnsupported(UNSUPPORTED_PRINCIPAL_CLASSIFICATION);
            for (uint256 i = 0; i < ids.length; i++) {
                if (used[i]) continue;
                if (FabricMSP.satisfiesRole(msps, ids[i], pr.mspHash, pr.role)) {
                    used[i] = true;
                    return true;
                }
            }
            return false;
        }
        if (kind == 2) {
            return _evaluateNOutOf(bs, nStart, nEnd, principals, msps, ids, used);
        }
        revert FabricPolicyMalformed(); // "Unknown type"
    }

    // _evaluateNOutOf avalia cada regra filha sobre uma cópia das identidades
    // usadas e só confirma a cópia se a regra passou; a regra passa se pelo
    // menos n filhas passarem.
    function _evaluateNOutOf(
        bytes memory bs,
        uint256 p,
        uint256 end,
        Principal[] memory principals,
        FabricMSP.MSP[] memory msps,
        FabricMSP.Identity[] memory ids,
        bool[] memory used
    ) private pure returns (bool) {
        int256 n;
        int256 verified;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        uint256 start;
        uint256 next;
        bool[] memory tmp = new bool[](used.length);
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                n = int256(int32(int64(uint64(v)))); // int32 do proto
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                for (uint256 i = 0; i < used.length; i++) {
                    tmp[i] = used[i];
                }
                if (evaluate(bs, start, next, principals, msps, ids, tmp)) {
                    verified++;
                    for (uint256 i = 0; i < used.length; i++) {
                        used[i] = tmp[i];
                    }
                }
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
        return verified >= n;
    }
}
