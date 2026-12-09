// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do FabricEndorsementVerifier com dados reais (fixture
endorsement.json, gerada pelo gen-fabric-endorsement-fixtures):
  - um endosso real de AdvanceSequence capturado da rede;
  - casos de MessageProof em que o resultado esperado é o do verificador Go
    (teste diferencial Go x Solidity);
  - um MSPConfig fora do recorte suportado, que o Go aceita e o Solidity
    recusa (fail closed).
*/
import {Test} from "forge-std/Test.sol";
import {FabricEndorsementVerifier} from "../src/FabricEndorsementVerifier.sol";
import {CommitmentProof, Sequence} from "../src/proto/FabricMSPClientState.sol";
import {FabricMSP} from "../src/fabric/FabricMSP.sol";

// CachedVerifierHarness expoe o caminho com identidades ja resolvidas para
// mensagens assinadas direto, para rodar nele os casos diferenciais.
contract CachedVerifierHarness is FabricEndorsementVerifier {
    function verifyMessageCached(
        bytes[] calldata mspConfigs,
        bytes calldata policy,
        bytes[] calldata identities,
        bytes[] calldata signatures,
        bytes calldata value
    ) external view returns (bool) {
        CachedIdentity[] memory cached = this.resolveIdentities(mspConfigs, identities);
        bytes[] memory datas = new bytes[](signatures.length);
        for (uint256 i = 0; i < datas.length; i++) {
            datas[i] = value;
        }
        _evaluatePolicyCached(policy, cached, datas, signatures);
        return true;
    }
}

contract FabricEndorsementVerifierTest is Test {
    FabricEndorsementVerifier verifier;
    CachedVerifierHarness harness;
    string json;

    // setUp cria o verificador e carrega a fixture.
    function setUp() public {
        verifier = new FabricEndorsementVerifier();
        harness = new CachedVerifierHarness();
        json = vm.readFile("test/fixtures/endorsement/endorsement.json");
    }

    // _ccID lê o chaincode id da fixture.
    function _ccID() internal view returns (FabricEndorsementVerifier.ChaincodeID memory) {
        return FabricEndorsementVerifier.ChaincodeID({
            path: vm.parseJsonString(json, ".ccPath"),
            name: vm.parseJsonString(json, ".ccName"),
            version: vm.parseJsonString(json, ".ccVersion")
        });
    }

    // _commitProof lê a CommitmentProof real da fixture.
    function _commitProof() internal view returns (CommitmentProof.Data memory) {
        return CommitmentProof.decode(vm.parseJsonBytes(json, ".commitProof"));
    }

    // ------------------------------------------------------------------
    // Endosso real (AdvanceSequence capturado da rede)
    // ------------------------------------------------------------------

    // test_RealCommitment_Verifies: o endosso real de AdvanceSequence é aceito.
    function test_RealCommitment_Verifies() public view {
        CommitmentProof.Data memory proof = _commitProof();
        assertGt(proof.signatures.length, 0);
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        assertGt(Sequence.decode(value).value, 0);
        bool ok = verifier.verifyEndorsedCommitment(
            vm.parseJsonBytesArray(json, ".commitMspConfigs"),
            vm.parseJsonBytes(json, ".commitPolicy"),
            _ccID(),
            proof,
            vm.parseJsonBytes(json, ".commitKey"),
            value
        );
        assertTrue(ok);
    }

    // test_RealCommitment_WrongValueReturnsFalse: chave certa e valor diferente
    // devolve false, como o Go.
    function test_RealCommitment_WrongValueReturnsFalse() public view {
        bool ok = verifier.verifyEndorsedCommitment(
            vm.parseJsonBytesArray(json, ".commitMspConfigs"),
            vm.parseJsonBytes(json, ".commitPolicy"),
            _ccID(),
            _commitProof(),
            vm.parseJsonBytes(json, ".commitKey"),
            hex"0801"
        );
        assertFalse(ok);
    }

    // test_RealCommitment_WrongKeyReverts: chave diferente da escrita reverte.
    function test_RealCommitment_WrongKeyReverts() public {
        bytes[] memory cfgs = vm.parseJsonBytesArray(json, ".commitMspConfigs");
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementUnexpectedKey.selector);
        verifier.verifyEndorsedCommitment(cfgs, policy, cc, proof, "fabric-msp/outra-chave", value);
    }

    // test_RealCommitment_WrongChaincodeReverts: chaincode diferente reverte.
    function test_RealCommitment_WrongChaincodeReverts() public {
        bytes[] memory cfgs = vm.parseJsonBytesArray(json, ".commitMspConfigs");
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        cc.name = "cc_basic_asset";
        CommitmentProof.Data memory proof = _commitProof();
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementUnexpectedChaincodeID.selector);
        verifier.verifyEndorsedCommitment(cfgs, policy, cc, proof, key, value);
    }

    // test_RealCommitment_TamperedProposalReverts: um byte trocado no proposal
    // invalida a assinatura do peer e a política falha.
    function test_RealCommitment_TamperedProposalReverts() public {
        bytes[] memory cfgs = vm.parseJsonBytesArray(json, ".commitMspConfigs");
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        proof.proposal[proof.proposal.length - 1] ^= 0x01;
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector);
        verifier.verifyEndorsedCommitment(cfgs, policy, cc, proof, key, value);
    }

    // test_RealCommitment_Gas mede o gas para verificar um endosso real.
    function test_RealCommitment_Gas() public {
        bytes[] memory cfgs = vm.parseJsonBytesArray(json, ".commitMspConfigs");
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        uint256 g = gasleft();
        verifier.verifyEndorsedCommitment(cfgs, policy, cc, proof, key, value);
        emit log_named_uint("gas verifyEndorsedCommitment (1 endosso real)", g - gasleft());
    }

    // ------------------------------------------------------------------
    // MessageProof: diferencial Go × Solidity
    // ------------------------------------------------------------------

    // verifyCase roda o caso i da fixture (chamada externa, para o try/catch
    // funcionar).
    function verifyCase(uint256 i) external view returns (bool) {
        string memory c = string.concat(".cases[", vm.toString(i), "]");
        return verifier.verifyEndorsedMessage(
            vm.parseJsonBytesArray(json, string.concat(c, ".mspConfigs")),
            vm.parseJsonBytes(json, string.concat(c, ".policy")),
            vm.parseJsonBytesArray(json, string.concat(c, ".identities")),
            vm.parseJsonBytesArray(json, string.concat(c, ".signatures")),
            vm.parseJsonBytes(json, string.concat(c, ".value"))
        );
    }

    // test_MessageCases_MatchGo: cada caso dá o mesmo resultado que o Go; a
    // única recusa aceita é a política não satisfeita.
    function test_MessageCases_MatchGo() public {
        uint256 n = vm.parseJsonUint(json, ".count");
        assertGt(n, 0);
        for (uint256 i = 0; i < n; i++) {
            string memory c = string.concat(".cases[", vm.toString(i), "]");
            string memory name = vm.parseJsonString(json, string.concat(c, ".name"));
            bool expectOk = vm.parseJsonBool(json, string.concat(c, ".expectOk"));
            bool ok;
            try this.verifyCase(i) returns (bool r) {
                ok = r;
            } catch (bytes memory reason) {
                // única recusa esperada: política não satisfeita (mesmo erro do Go)
                assertEq(
                    bytes4(reason),
                    FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector,
                    string.concat(name, ": revert inesperado")
                );
                ok = false;
            }
            assertEq(ok, expectOk, name);
        }
    }

    // ------------------------------------------------------------------
    // Fora do recorte suportado: Go aceita, Solidity recusa (fail closed)
    // ------------------------------------------------------------------

    // test_Unsupported_IntermediateCertsReverts: MSPConfig com certificado
    // intermediário reverte (o Go aceita; aqui é fail closed).
    function test_Unsupported_IntermediateCertsReverts() public {
        bytes[] memory cfgs = new bytes[](1);
        cfgs[0] = vm.parseJsonBytes(json, ".mspConfigWithIntermediate");
        bytes[] memory empty = new bytes[](0);
        bytes memory policy = vm.parseJsonBytes(json, ".cases[0].policy");
        vm.expectRevert(
            abi.encodeWithSelector(FabricMSP.FabricMSPUnsupported.selector, FabricMSP.UNSUPPORTED_INTERMEDIATE_CERTS)
        );
        verifier.verifyEndorsedMessage(cfgs, policy, empty, empty, "");
    }

    // ------------------------------------------------------------------
    // Identidades ja resolvidas (cache do client)
    // ------------------------------------------------------------------

    // _resolvedCommit resolve as identidades da prova real.
    function _resolvedCommit() internal view returns (FabricEndorsementVerifier.CachedIdentity[] memory) {
        return verifier.resolveIdentities(vm.parseJsonBytesArray(json, ".commitMspConfigs"), _commitProof().identities);
    }

    // test_Cached_RealCommitment: com a identidade resolvida o endosso real e
    // aceito, e valor diferente devolve false, como no caminho completo.
    function test_Cached_RealCommitment() public view {
        FabricEndorsementVerifier.CachedIdentity[] memory c = _resolvedCommit();
        assertGt(c[0].flags, 0);
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        CommitmentProof.Data memory proof = _commitProof();
        assertTrue(
            verifier.verifyEndorsedCommitmentCached(
                policy, _ccID(), proof, c, key, vm.parseJsonBytes(json, ".commitValue")
            )
        );
        assertFalse(verifier.verifyEndorsedCommitmentCached(policy, _ccID(), proof, c, key, hex"0801"));
    }

    // test_Cached_TamperedProposalReverts: a assinatura continua conferida em
    // cada prova.
    function test_Cached_TamperedProposalReverts() public {
        FabricEndorsementVerifier.CachedIdentity[] memory c = _resolvedCommit();
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        proof.proposal[proof.proposal.length - 1] ^= 0x01;
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector);
        verifier.verifyEndorsedCommitmentCached(policy, cc, proof, c, key, value);
    }

    // test_Cached_UnresolvedIdentityIgnored: identidade nao resolvida (flags 0)
    // nao conta para a politica.
    function test_Cached_UnresolvedIdentityIgnored() public {
        FabricEndorsementVerifier.CachedIdentity[] memory c = _resolvedCommit();
        c[0].flags = 0;
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector);
        verifier.verifyEndorsedCommitmentCached(policy, cc, proof, c, key, value);
    }

    // test_Resolve_UnknownMspNotResolved: sem o MSPConfig da org a identidade
    // nao resolve.
    function test_Resolve_UnknownMspNotResolved() public view {
        FabricEndorsementVerifier.CachedIdentity[] memory c =
            verifier.resolveIdentities(new bytes[](0), _commitProof().identities);
        assertEq(c[0].flags, 0);
    }

    // test_Cached_Gas mede o gas do endosso real com a identidade resolvida.
    function test_Cached_Gas() public {
        FabricEndorsementVerifier.CachedIdentity[] memory c = _resolvedCommit();
        bytes memory policy = vm.parseJsonBytes(json, ".commitPolicy");
        FabricEndorsementVerifier.ChaincodeID memory cc = _ccID();
        CommitmentProof.Data memory proof = _commitProof();
        bytes memory key = vm.parseJsonBytes(json, ".commitKey");
        bytes memory value = vm.parseJsonBytes(json, ".commitValue");
        uint256 g = gasleft();
        verifier.verifyEndorsedCommitmentCached(policy, cc, proof, c, key, value);
        emit log_named_uint("gas verifyEndorsedCommitmentCached (1 endosso real)", g - gasleft());
    }

    // verifyCaseCached roda o caso i pelo caminho com identidades resolvidas.
    function verifyCaseCached(uint256 i) external view returns (bool) {
        string memory c = string.concat(".cases[", vm.toString(i), "]");
        return harness.verifyMessageCached(
            vm.parseJsonBytesArray(json, string.concat(c, ".mspConfigs")),
            vm.parseJsonBytes(json, string.concat(c, ".policy")),
            vm.parseJsonBytesArray(json, string.concat(c, ".identities")),
            vm.parseJsonBytesArray(json, string.concat(c, ".signatures")),
            vm.parseJsonBytes(json, string.concat(c, ".value"))
        );
    }

    // test_MessageCases_CachedMatchesGo: os mesmos casos diferenciais pelo
    // caminho com identidades resolvidas dao o mesmo resultado que o Go.
    function test_MessageCases_CachedMatchesGo() public view {
        uint256 n = vm.parseJsonUint(json, ".count");
        assertGt(n, 0);
        for (uint256 i = 0; i < n; i++) {
            string memory c = string.concat(".cases[", vm.toString(i), "]");
            string memory name = vm.parseJsonString(json, string.concat(c, ".name"));
            bool expectOk = vm.parseJsonBool(json, string.concat(c, ".expectOk"));
            bool ok;
            try this.verifyCaseCached(i) returns (bool r) {
                ok = r;
            } catch (bytes memory reason) {
                assertEq(
                    bytes4(reason),
                    FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector,
                    string.concat(name, ": revert inesperado")
                );
                ok = false;
            }
            assertEq(ok, expectOk, name);
        }
    }
}
