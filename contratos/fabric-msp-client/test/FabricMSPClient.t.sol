// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do ciclo de vida do FabricMSPClient com dados reais: criação,
atualização com o endosso real de AdvanceSequence, atualização de
ChaincodeInfo assinada pelo Admin real, membership e casos de recusa. O
próprio teste faz o papel do IBCHandler.
*/
import {Test} from "forge-std/Test.sol";
import {GoogleProtobufAny as Any} from "yui-ibc-solidity/proto/GoogleProtobufAny.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {ILightClient} from "yui-ibc-solidity/core/02-client/ILightClient.sol";
import {ILightClientErrors} from "yui-ibc-solidity/core/02-client/ILightClientErrors.sol";
import {FabricMSPClient} from "../src/FabricMSPClient.sol";
import {FabricEndorsementVerifier} from "../src/FabricEndorsementVerifier.sol";
import {
    ClientState,
    ConsensusState,
    Header,
    Sequence,
    ChaincodeInfo,
    CommitmentProof,
    MSPInfo,
    FabricMSPTypeURLs
} from "../src/proto/FabricMSPClientState.sol";

contract FabricMSPClientTest is Test {
    string constant CLIENT_ID = "fabric-msp-0";

    FabricMSPClient client;
    string json;
    Sequence.Data realSeq;

    // setUp cria o client (com este teste como IBCHandler) e carrega a fixture.
    function setUp() public {
        // o próprio teste faz o papel do IBCHandler (onlyIBC)
        client = new FabricMSPClient(address(this), new FabricEndorsementVerifier());
        json = vm.readFile("test/fixtures/endorsement/endorsement.json");
        realSeq = Sequence.decode(vm.parseJsonBytes(json, ".commitValue"));
    }

    // _realChaincodeInfo devolve o ChaincodeInfo real, que é o value assinado
    // nos casos de MessageProof.
    function _realChaincodeInfo() internal view returns (ChaincodeInfo.Data memory) {
        bytes memory bz = vm.parseJsonBytes(json, ".cases[0].value");
        return ChaincodeInfo._decode(32, bz, 32 + bz.length);
    }

    // _clientState monta um ClientState com a sequência pedida e o MSPConfig
    // real da Org1.
    function _clientState(uint64 seq) internal view returns (ClientState.Data memory cs) {
        cs.id = "fabric_chain_0";
        cs.last_chaincode_header.sequence = Sequence.Data({value: seq, timestamp: realSeq.timestamp - 10});
        cs.last_chaincode_info = _realChaincodeInfo();
        cs.last_msp_infos.infos = new MSPInfo.Data[](1);
        cs.last_msp_infos.infos[0] = MSPInfo.Data({
            msp_id: "Org1MSP", config: vm.parseJsonBytesArray(json, ".commitMspConfigs")[0], policy: "", freezed: false
        });
    }

    // _any embrulha bytes num Any.
    function _any(string memory typeURL, bytes memory value) internal pure returns (bytes memory) {
        return Any.encode(Any.Data({type_url: typeURL, value: value}));
    }

    // _create cria o client na sequência pedida e devolve o Any do ClientState
    // usado.
    function _create(uint64 seq) internal returns (bytes memory anyCS) {
        anyCS = _any(FabricMSPTypeURLs.CLIENT_STATE, ClientState.encode(_clientState(seq)));
        bytes memory anyCons = _any(
            FabricMSPTypeURLs.CONSENSUS_STATE,
            ConsensusState.encode(ConsensusState.Data({timestamp: realSeq.timestamp - 10}))
        );
        Height.Data memory h = client.initializeClient(CLIENT_ID, anyCS, anyCons);
        assertEq(h.revision_height, seq);
    }

    // _seqHeader monta o Header com a sequência real e a prova real de
    // AdvanceSequence.
    function _seqHeader() internal view returns (bytes memory) {
        Header.Data memory h;
        h.has_chaincode_header = true;
        h.chaincode_header.sequence = realSeq;
        h.chaincode_header.proof = CommitmentProof.decode(vm.parseJsonBytes(json, ".commitProof"));
        return _any(FabricMSPTypeURLs.HEADER, Header.encode(h));
    }

    // _route faz o mesmo caminho do IBCHandler: routeUpdateClient e depois a
    // chamada indicada.
    function _route(bytes memory anyHeader) internal returns (bool ok, bytes memory ret) {
        (bytes4 sel, bytes memory args) = client.routeUpdateClient(CLIENT_ID, anyHeader);
        return address(client).call(abi.encodePacked(sel, args));
    }

    // ------------------------------------------------------------------

    // test_Create_GetClientStateRoundTrip: depois de criar, getClientState
    // devolve exatamente os bytes recebidos.
    function test_Create_GetClientStateRoundTrip() public {
        bytes memory anyCS = _create(realSeq.value - 1);
        (bytes memory got, bool found) = client.getClientState(CLIENT_ID);
        assertTrue(found);
        assertEq(got, anyCS); // commitment do IBCHandler = bytes do Go
        assertEq(uint256(client.getStatus(CLIENT_ID)), uint256(ILightClient.ClientStatus.Active));
        assertEq(
            client.getTimestampAtHeight(CLIENT_ID, client.getLatestHeight(CLIENT_ID)),
            uint64(realSeq.timestamp - 10) * 1e9
        );
    }

    // test_Create_OnlyIBCHandler: só o IBCHandler pode criar o client.
    function test_Create_OnlyIBCHandler() public {
        bytes memory anyCS = _any(FabricMSPTypeURLs.CLIENT_STATE, ClientState.encode(_clientState(1)));
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(ILightClientErrors.LightClientInvalidCaller.selector, address(0xBEEF)));
        client.initializeClient(CLIENT_ID, anyCS, anyCS);
    }

    // test_Create_RejectsZeroSequence: sequência 0 é recusada.
    function test_Create_RejectsZeroSequence() public {
        bytes memory anyCS = _any(FabricMSPTypeURLs.CLIENT_STATE, ClientState.encode(_clientState(0)));
        bytes memory anyCons =
            _any(FabricMSPTypeURLs.CONSENSUS_STATE, ConsensusState.encode(ConsensusState.Data({timestamp: 1})));
        vm.expectRevert(FabricMSPClient.FabricMSPClientInvalidClientState.selector);
        client.initializeClient(CLIENT_ID, anyCS, anyCons);
    }

    // test_Update_RealSequenceEndorsement: o endosso real de AdvanceSequence
    // avança o client e grava o ConsensusState.
    function test_Update_RealSequenceEndorsement() public {
        _create(realSeq.value - 1);
        uint256 g = gasleft();
        (bool ok, bytes memory ret) = _route(_seqHeader());
        emit log_named_uint("gas updateClient (endosso real)", g - gasleft());
        assertTrue(ok);
        Height.Data[] memory heights = abi.decode(ret, (Height.Data[]));
        assertEq(heights[0].revision_height, realSeq.value);
        assertEq(client.getLatestHeight(CLIENT_ID).revision_height, realSeq.value);
        (bytes memory cons, bool found) = client.getConsensusState(CLIENT_ID, heights[0]);
        assertTrue(found);
        assertEq(
            cons,
            _any(
                FabricMSPTypeURLs.CONSENSUS_STATE,
                ConsensusState.encode(ConsensusState.Data({timestamp: realSeq.timestamp}))
            )
        );

        // o ClientState guardado reflete o novo ChaincodeHeader
        (bytes memory anyCS,) = client.getClientState(CLIENT_ID);
        ClientState.Data memory cs = ClientState.decode(Any.decode(anyCS).value);
        assertEq(cs.last_chaincode_header.sequence.value, realSeq.value);
        assertEq(cs.last_chaincode_header.proof.signatures.length, 1);
    }

    // test_Update_SequenceMustIncrease: sequência igual à atual é recusada.
    function test_Update_SequenceMustIncrease() public {
        _create(realSeq.value);
        vm.expectRevert(
            abi.encodeWithSelector(
                FabricMSPClient.FabricMSPClientSequenceNotIncreasing.selector, realSeq.value, realSeq.value
            )
        );
        client.updateClient(CLIENT_ID, Any.decode(_seqHeader()).value);
    }

    // test_Update_ForgedSequenceRejected: sequência trocada não bate com o
    // valor endossado e é recusada.
    function test_Update_ForgedSequenceRejected() public {
        _create(realSeq.value - 1);
        Header.Data memory h = Header.decode(Any.decode(_seqHeader()).value);
        h.chaincode_header.sequence.value = realSeq.value + 100;
        vm.expectRevert(FabricMSPClient.FabricMSPClientSequenceCommitmentMismatch.selector);
        client.updateClient(CLIENT_ID, Header.encode(h));
    }

    // test_Update_EmptyHeaderRejected: Header vazio é recusado.
    function test_Update_EmptyHeaderRejected() public {
        _create(realSeq.value - 1);
        vm.expectRevert(FabricMSPClient.FabricMSPClientEmptyHeader.selector);
        client.updateClient(CLIENT_ID, "");
    }

    // _infoHeader monta um Header só com o ChaincodeInfo real assinado pelo
    // Admin real (opcionalmente adulterado).
    function _infoHeader(bool tamper) internal view returns (bytes memory) {
        // caso "member_admin": Admin real assina o ChaincodeInfo real,
        // política = ibc_policy real (OR Org1MSP.member)
        Header.Data memory h;
        h.has_chaincode_info = true;
        h.chaincode_info = _realChaincodeInfo();
        h.chaincode_info.has_proof = true;
        h.chaincode_info.proof.identities = vm.parseJsonBytesArray(json, ".cases[1].identities");
        h.chaincode_info.proof.signatures = vm.parseJsonBytesArray(json, ".cases[1].signatures");
        if (tamper) h.chaincode_info.channel_id = "outro-canal";
        return Header.encode(h);
    }

    // test_Update_ChaincodeInfoSignedByRealAdmin: ChaincodeInfo assinado pelo
    // Admin é aceito, sem mudar a altura.
    function test_Update_ChaincodeInfoSignedByRealAdmin() public {
        assertEq(vm.parseJsonString(json, ".cases[1].name"), "member_admin");
        _create(realSeq.value - 1);
        Height.Data[] memory heights = client.updateClient(CLIENT_ID, _infoHeader(false));
        // só ChaincodeInfo: altura não muda (Header.GetHeight == 0 no Go)
        assertEq(heights[0].revision_height, realSeq.value - 1);
        (bytes memory anyCS,) = client.getClientState(CLIENT_ID);
        ClientState.Data memory cs = ClientState.decode(Any.decode(anyCS).value);
        assertTrue(cs.last_chaincode_info.has_proof);
    }

    // test_Update_ChaincodeInfoTamperedRejected: ChaincodeInfo adulterado é
    // recusado.
    function test_Update_ChaincodeInfoTamperedRejected() public {
        _create(realSeq.value - 1);
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector);
        client.updateClient(CLIENT_ID, _infoHeader(true));
    }

    // ------------------------------------------------------------------
    // Membership
    // ------------------------------------------------------------------

    // test_FabricLedgerKey: a chave do ledger é igual à do Go, hex("s/k:ibc/" +
    // path).
    function test_FabricLedgerKey() public view {
        assertEq(
            client.fabricLedgerKey("clients/07-tendermint-0/clientState"),
            bytes("732f6b3a6962632f636c69656e74732f30372d74656e6465726d696e742d302f636c69656e745374617465")
        );
    }

    // test_VerifyMembership_HeightAboveLatestIsFalse: prova numa altura acima
    // da última aceita devolve false.
    function test_VerifyMembership_HeightAboveLatestIsFalse() public {
        _create(realSeq.value - 1);
        Height.Data memory above = Height.Data({revision_number: 0, revision_height: realSeq.value});
        assertFalse(client.verifyMembership(CLIENT_ID, above, 0, 0, "", "ibc", "clients/x", "v"));
    }

    // test_VerifyMembership_WrongKeyReverts: prova de outra chave reverte.
    function test_VerifyMembership_WrongKeyReverts() public {
        _create(realSeq.value - 1);
        Height.Data memory h = client.getLatestHeight(CLIENT_ID);
        bytes memory proof = vm.parseJsonBytes(json, ".commitProof");
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementUnexpectedKey.selector);
        client.verifyMembership(CLIENT_ID, h, 0, 0, proof, "ibc", "clients/x", "v");
    }

    // ------------------------------------------------------------------
    // Cache de identidades
    // ------------------------------------------------------------------

    // _createAs cria outro client com o ClientState pedido.
    function _createAs(string memory id, ClientState.Data memory cs) internal {
        bytes memory anyCons = _any(
            FabricMSPTypeURLs.CONSENSUS_STATE,
            ConsensusState.encode(ConsensusState.Data({timestamp: realSeq.timestamp - 10}))
        );
        client.initializeClient(id, _any(FabricMSPTypeURLs.CLIENT_STATE, ClientState.encode(cs)), anyCons);
    }

    // _updateGas aplica o header real no client e devolve o gas gasto.
    function _updateGas(string memory id) internal returns (uint256 g) {
        bytes memory h = Any.decode(_seqHeader()).value;
        g = gasleft();
        client.updateClient(id, h);
        g -= gasleft();
    }

    // _populated cria o client padrao, aplica o header real (que guarda a
    // identidade do peer) e cria um segundo client com os mesmos MSPConfigs.
    function _populated() internal returns (uint256 missGas) {
        _create(realSeq.value - 1);
        missGas = _updateGas(CLIENT_ID);
        _createAs("fabric-msp-1", _clientState(realSeq.value - 1));
    }

    // test_Cache_SameConfigsHit: o cache vale para qualquer client com os
    // mesmos MSPConfigs, e o update fica bem mais barato.
    function test_Cache_SameConfigsHit() public {
        uint256 miss = _populated();
        uint256 hit = _updateGas("fabric-msp-1");
        emit log_named_uint("gas updateClient validando e guardando a identidade", miss);
        emit log_named_uint("gas updateClient com a identidade no cache", hit);
        assertLt(hit * 2, miss);
        assertEq(client.getLatestHeight("fabric-msp-1").revision_height, realSeq.value);
    }

    // test_Cache_OtherConfigsMiss: MSPConfigs diferentes nao acham a entrada
    // guardada (o hash dos configs faz parte da chave).
    function test_Cache_OtherConfigsMiss() public {
        uint256 miss = _populated();
        ClientState.Data memory cs = _clientState(realSeq.value - 1);
        MSPInfo.Data[] memory infos = new MSPInfo.Data[](2);
        infos[0] = cs.last_msp_infos.infos[0];
        infos[1] = MSPInfo.Data({msp_id: "Org2MSP", config: infos[0].config, policy: "", freezed: false});
        cs.last_msp_infos.infos = infos;
        _createAs("fabric-msp-2", cs);
        assertGt(_updateGas("fabric-msp-2"), miss * 3 / 4);
    }

    // test_Cache_ForgedSequenceRejected: com a identidade no cache, sequencia
    // trocada continua recusada.
    function test_Cache_ForgedSequenceRejected() public {
        _populated();
        Header.Data memory h = Header.decode(Any.decode(_seqHeader()).value);
        h.chaincode_header.sequence.value = realSeq.value + 100;
        vm.expectRevert(FabricMSPClient.FabricMSPClientSequenceCommitmentMismatch.selector);
        client.updateClient("fabric-msp-1", Header.encode(h));
    }

    // test_Cache_TamperedSignatureRejected: com a identidade no cache, a
    // assinatura continua conferida.
    function test_Cache_TamperedSignatureRejected() public {
        _populated();
        Header.Data memory h = Header.decode(Any.decode(_seqHeader()).value);
        h.chaincode_header.proof.signatures[0][10] ^= 0x01;
        vm.expectRevert(FabricEndorsementVerifier.FabricEndorsementPolicyNotSatisfied.selector);
        client.updateClient("fabric-msp-1", Header.encode(h));
    }

    // _membershipGas chama verifyMembership com a prova real num caminho de
    // outra chave: passa por assinatura e politica e reverte na chave.
    function _membershipGas(string memory id) internal returns (uint256 g) {
        Height.Data memory h = client.getLatestHeight(id);
        bytes memory call = abi.encodeCall(
            client.verifyMembership, (id, h, 0, 0, vm.parseJsonBytes(json, ".commitProof"), "ibc", "clients/x", "v")
        );
        g = gasleft();
        (bool ok, bytes memory ret) = address(client).call(call);
        g -= gasleft();
        assertFalse(ok);
        assertEq(bytes4(ret), FabricEndorsementVerifier.FabricEndorsementUnexpectedKey.selector);
    }

    // test_Cache_MembershipUsesCache: depois do update que guarda a
    // identidade, verifyMembership do mesmo client usa o cache.
    function test_Cache_MembershipUsesCache() public {
        _createAs("fabric-msp-1", _clientState(realSeq.value - 1));
        uint256 miss = _membershipGas("fabric-msp-1");
        _create(realSeq.value - 1);
        _updateGas(CLIENT_ID);
        uint256 hit = _membershipGas(CLIENT_ID);
        emit log_named_uint("gas verifyMembership sem cache", miss);
        emit log_named_uint("gas verifyMembership com cache", hit);
        assertLt(hit * 2, miss);
    }
}
