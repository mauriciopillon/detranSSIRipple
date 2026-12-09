// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Verificador de endossos do Fabric: a versão Solidity do commitment.go e do
policy.go do fabric-msp em Go.

É um contrato separado do FabricMSPClient por causa do limite de tamanho de
contrato (EIP-170): o MSP, o X.509 e o cauthdsl juntos não caberiam no client,
que o chama por CALL.
  - verifyEndorsedCommitment: prova que a chave K tem o valor V (assinaturas
    dos peers sobre proposal || identidade + política + escrita no write-set);
  - verifyEndorsedMessage: assinaturas diretas sobre uma mensagem
    (ChaincodeInfo e MSPHeaders);
  - resolveIdentities e verifyEndorsedCommitmentCached: o mesmo
    verifyEndorsedCommitment em duas partes, para o client guardar as
    identidades ja validadas e, em cada pacote, so conferir assinaturas,
    politica e escrita.
*/
import {CommitmentProof} from "./proto/FabricMSPClientState.sol";
import {FabricMSP, FabricPolicy} from "./fabric/FabricMSP.sol";
import {FabricTx} from "./fabric/FabricTx.sol";

contract FabricEndorsementVerifier {
    error FabricEndorsementPolicyNotSatisfied();
    error FabricEndorsementIdentitiesSignaturesMismatch(uint256 identities, uint256 signatures);
    error FabricEndorsementUnexpectedChaincodeID();
    error FabricEndorsementUnexpectedKey();

    struct ChaincodeID {
        string path;
        string name;
        string version;
    }

    // CachedIdentity e o resultado de resolveIdentities para uma identidade:
    // org, chave de deduplicacao, chave publica e, em flags, os campos de
    // FabricMSP.Identity e do MSP da org que a avaliacao da politica usa.
    // flags == 0 quer dizer identidade invalida.
    struct CachedIdentity {
        bytes32 mspHash;
        bytes32 key;
        uint256 pubX;
        uint256 pubY;
        uint256 flags;
    }

    uint256 internal constant F_RESOLVED = 1;
    uint256 internal constant F_VALID = 1 << 1;
    uint256 internal constant F_LISTED_ADMIN = 1 << 2;
    uint256 internal constant F_CLIENT_OU = 1 << 3;
    uint256 internal constant F_PEER_OU = 1 << 4;
    uint256 internal constant F_ADMIN_OU = 1 << 5;
    uint256 internal constant F_ORDERER_OU = 1 << 6;
    uint256 internal constant F_OU_ENFORCEMENT = 1 << 7;
    uint256 internal constant F_CLIENT_SET = 1 << 8;
    uint256 internal constant F_PEER_SET = 1 << 9;
    uint256 internal constant F_ORDERER_SET = 1 << 10;

    // verifyEndorsedCommitment é o VerifyEndorsedCommitment do Go: confere a
    // política sobre as assinaturas de proposal || identidade, depois o
    // chaincode e a chave da escrita apontada. Reverte se algo estiver errado;
    // devolve false se só o valor for diferente. mspConfigs são os MSPConfig
    // das orgs não congeladas.
    function verifyEndorsedCommitment(
        bytes[] calldata mspConfigs,
        bytes calldata policy,
        ChaincodeID calldata ccID,
        CommitmentProof.Data calldata proof,
        bytes calldata key,
        bytes calldata value
    ) external view returns (bool) {
        // CommitmentProof.ToSignedData: assinatura sobre proposal || identity
        uint256 n = proof.signatures.length;
        if (proof.identities.length < n) {
            revert FabricEndorsementIdentitiesSignaturesMismatch(proof.identities.length, n);
        }
        bytes[] memory datas = new bytes[](n);
        for (uint256 i = 0; i < n; i++) {
            datas[i] = bytes.concat(proof.proposal, proof.identities[i]);
        }
        _evaluatePolicy(mspConfigs, policy, proof.identities, datas, proof.signatures);
        return _checkWrite(proof, ccID, key, value);
    }

    // resolveIdentities valida cada identidade contra os MSPConfigs, sem
    // assinatura (FabricMSP.resolveIdentity). O resultado so depende dos
    // configs e dos bytes da identidade, entao o client pode guarda-lo
    // indexado pelo hash dos configs.
    function resolveIdentities(bytes[] calldata mspConfigs, bytes[] calldata identities)
        external
        view
        returns (CachedIdentity[] memory out)
    {
        FabricMSP.MSP[] memory msps = _parseConfigs(mspConfigs);
        out = new CachedIdentity[](identities.length);
        for (uint256 i = 0; i < identities.length; i++) {
            (bool ok, FabricMSP.Resolved memory r) = FabricMSP.resolveIdentity(msps, identities[i]);
            if (!ok) continue;
            out[i] = CachedIdentity({
                mspHash: r.id.mspHash, key: r.key, pubX: r.pubX, pubY: r.pubY, flags: _packFlags(r.id, msps[r.mspIndex])
            });
        }
    }

    // verifyEndorsedCommitmentCached e o verifyEndorsedCommitment com as
    // identidades ja resolvidas: cached[i] e o resolveIdentities de
    // proof.identities[i] contra os MSPConfigs em uso. Confere deduplicacao,
    // assinatura, politica e escrita, como o caminho completo. Quem chama
    // responde por cached (o client so passa o que ele mesmo guardou).
    function verifyEndorsedCommitmentCached(
        bytes calldata policy,
        ChaincodeID calldata ccID,
        CommitmentProof.Data calldata proof,
        CachedIdentity[] calldata cached,
        bytes calldata key,
        bytes calldata value
    ) external view returns (bool) {
        uint256 n = proof.signatures.length;
        if (proof.identities.length < n) {
            revert FabricEndorsementIdentitiesSignaturesMismatch(proof.identities.length, n);
        }
        if (cached.length < n) revert FabricEndorsementIdentitiesSignaturesMismatch(cached.length, n);
        bytes[] memory datas = new bytes[](n);
        for (uint256 i = 0; i < n; i++) {
            datas[i] = bytes.concat(proof.proposal, proof.identities[i]);
        }
        _evaluatePolicyCached(policy, cached, datas, proof.signatures);
        return _checkWrite(proof, ccID, key, value);
    }

    // _evaluatePolicyCached e o _evaluatePolicy com as identidades ja
    // resolvidas (cached[i] e a identidade da assinatura i): reverte se a
    // politica nao for satisfeita.
    function _evaluatePolicyCached(
        bytes memory policy,
        CachedIdentity[] memory cached,
        bytes[] memory datas,
        bytes[] memory signatures
    ) internal view {
        FabricPolicy.Envelope memory env = FabricPolicy.decode(policy);
        (FabricMSP.Identity[] memory ids, FabricMSP.MSP[] memory msps) = _signedCached(cached, datas, signatures);
        bool ok =
            FabricPolicy.evaluate(policy, env.ruleStart, env.ruleEnd, env.principals, msps, ids, new bool[](ids.length));
        if (!ok) revert FabricEndorsementPolicyNotSatisfied();
    }

    // _signedCached e o validIdentities com as identidades ja resolvidas:
    // descarta as invalidas, as repetidas e as de assinatura errada, e
    // devolve cada identidade com um MSP montado so com o que a politica usa.
    function _signedCached(CachedIdentity[] memory cached, bytes[] memory datas, bytes[] memory signatures)
        private
        view
        returns (FabricMSP.Identity[] memory ids, FabricMSP.MSP[] memory msps)
    {
        uint256 n = signatures.length;
        ids = new FabricMSP.Identity[](n);
        msps = new FabricMSP.MSP[](n);
        bytes32[] memory seen = new bytes32[](n);
        uint256 k;
        for (uint256 i = 0; i < n; i++) {
            CachedIdentity memory c = cached[i];
            if (c.flags & F_RESOLVED == 0 || _seen(seen, k, c.key)) continue;
            if (!FabricMSP.verifySignature(c.pubX, c.pubY, datas[i], signatures[i])) continue;
            (ids[k], msps[k]) = _unpackFlags(c);
            seen[k] = c.key;
            k++;
        }
        assembly {
            mstore(ids, k)
            mstore(msps, k)
        }
    }

    // _seen diz se key esta entre as k primeiras de seen.
    function _seen(bytes32[] memory seen, uint256 k, bytes32 key) private pure returns (bool) {
        for (uint256 j = 0; j < k; j++) {
            if (seen[j] == key) return true;
        }
        return false;
    }

    // verifyEndorsedMessage é o VerifyEndorsedMessage do Go: todas as
    // assinaturas são sobre o próprio value. Reverte se a política não for
    // satisfeita.
    function verifyEndorsedMessage(
        bytes[] calldata mspConfigs,
        bytes calldata policy,
        bytes[] calldata identities,
        bytes[] calldata signatures,
        bytes calldata value
    ) external view returns (bool) {
        uint256 n = signatures.length;
        if (identities.length < n) revert FabricEndorsementIdentitiesSignaturesMismatch(identities.length, n);
        bytes[] memory datas = new bytes[](n);
        for (uint256 i = 0; i < n; i++) {
            datas[i] = value;
        }
        _evaluatePolicy(mspConfigs, policy, identities, datas, signatures);
        return true;
    }

    // _evaluatePolicy monta os MSPs e a política primeiro (erro de configuração
    // reverte antes de olhar assinaturas), filtra as identidades válidas e
    // avalia a política.
    function _evaluatePolicy(
        bytes[] calldata mspConfigs,
        bytes calldata policy,
        bytes[] calldata identities,
        bytes[] memory datas,
        bytes[] calldata signatures
    ) private view {
        FabricMSP.MSP[] memory msps = _parseConfigs(mspConfigs);
        bytes memory policyBz = policy;
        FabricPolicy.Envelope memory env = FabricPolicy.decode(policyBz);

        FabricMSP.Identity[] memory ids = FabricMSP.validIdentities(msps, identities, datas, signatures);
        bool ok = FabricPolicy.evaluate(
            policyBz, env.ruleStart, env.ruleEnd, env.principals, msps, ids, new bool[](ids.length)
        );
        if (!ok) revert FabricEndorsementPolicyNotSatisfied();
    }

    // _parseConfigs le os MSPConfigs (reverte se algum estiver fora do recorte
    // suportado).
    function _parseConfigs(bytes[] calldata mspConfigs) private pure returns (FabricMSP.MSP[] memory msps) {
        msps = new FabricMSP.MSP[](mspConfigs.length);
        for (uint256 i = 0; i < mspConfigs.length; i++) {
            msps[i] = FabricMSP.parseConfig(mspConfigs[i]);
        }
    }

    // _checkWrite confere o chaincode e a chave da escrita apontada pela prova
    // e diz se o valor escrito e o esperado.
    function _checkWrite(
        CommitmentProof.Data calldata proof,
        ChaincodeID calldata ccID,
        bytes calldata key,
        bytes calldata value
    ) private pure returns (bool) {
        (FabricTx.ChaincodeID memory actual, bytes memory wKey, bytes memory wValue) =
            FabricTx.writeAt(proof.proposal, proof.ns_index, proof.write_set_index);
        if (
            keccak256(actual.name) != keccak256(bytes(ccID.name))
                || keccak256(actual.path) != keccak256(bytes(ccID.path))
                || keccak256(actual.version) != keccak256(bytes(ccID.version))
        ) {
            revert FabricEndorsementUnexpectedChaincodeID();
        }
        if (keccak256(wKey) != keccak256(key)) revert FabricEndorsementUnexpectedKey();
        return keccak256(wValue) == keccak256(value);
    }

    // _packFlags junta os campos da identidade e do MSP da org que o
    // FabricMSP.satisfiesRole le.
    function _packFlags(FabricMSP.Identity memory id, FabricMSP.MSP memory m) private pure returns (uint256 f) {
        f = F_RESOLVED;
        if (id.valid) f |= F_VALID;
        if (id.listedAdmin) f |= F_LISTED_ADMIN;
        if (id.hasClientOU) f |= F_CLIENT_OU;
        if (id.hasPeerOU) f |= F_PEER_OU;
        if (id.hasAdminOU) f |= F_ADMIN_OU;
        if (id.hasOrdererOU) f |= F_ORDERER_OU;
        if (m.ouEnforcement) f |= F_OU_ENFORCEMENT;
        if (m.client.set) f |= F_CLIENT_SET;
        if (m.peer.set) f |= F_PEER_SET;
        if (m.orderer.set) f |= F_ORDERER_SET;
    }

    // _unpackFlags remonta a identidade e um MSP so com os campos que o
    // satisfiesRole le (nome, ouEnforcement e client/peer/orderer.set).
    function _unpackFlags(CachedIdentity memory c)
        private
        pure
        returns (FabricMSP.Identity memory id, FabricMSP.MSP memory m)
    {
        uint256 f = c.flags;
        id.mspHash = c.mspHash;
        id.valid = f & F_VALID != 0;
        id.listedAdmin = f & F_LISTED_ADMIN != 0;
        id.hasClientOU = f & F_CLIENT_OU != 0;
        id.hasPeerOU = f & F_PEER_OU != 0;
        id.hasAdminOU = f & F_ADMIN_OU != 0;
        id.hasOrdererOU = f & F_ORDERER_OU != 0;
        m.nameHash = c.mspHash;
        m.ouEnforcement = f & F_OU_ENFORCEMENT != 0;
        m.client.set = f & F_CLIENT_SET != 0;
        m.peer.set = f & F_PEER_SET != 0;
        m.orderer.set = f & F_ORDERER_SET != 0;
    }
}
