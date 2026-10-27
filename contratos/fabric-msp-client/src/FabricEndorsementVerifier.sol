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
    (ChaincodeInfo e MSPHeaders).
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
        FabricMSP.MSP[] memory msps = new FabricMSP.MSP[](mspConfigs.length);
        for (uint256 i = 0; i < mspConfigs.length; i++) {
            msps[i] = FabricMSP.parseConfig(mspConfigs[i]);
        }
        bytes memory policyBz = policy;
        FabricPolicy.Envelope memory env = FabricPolicy.decode(policyBz);

        FabricMSP.Identity[] memory ids = FabricMSP.validIdentities(msps, identities, datas, signatures);
        bool ok = FabricPolicy.evaluate(
            policyBz, env.ruleStart, env.ruleEnd, env.principals, msps, ids, new bool[](ids.length)
        );
        if (!ok) revert FabricEndorsementPolicyNotSatisfied();
    }
}
