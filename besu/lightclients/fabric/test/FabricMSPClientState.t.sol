// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do protobuf em Solidity (FabricMSPClientState.sol): decodificar e
codificar de novo bytes gerados pelo Go (fixtures do gen-sol-fixtures) tem que
dar exatamente os mesmos bytes. Também testa entradas malformadas, que devem
reverter.
*/
import {Test} from "forge-std/Test.sol";
import {GoogleProtobufAny as Any} from "yui-ibc-solidity/proto/GoogleProtobufAny.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {
    FabricProtoWire,
    ClientState,
    ConsensusState,
    Header,
    CommitmentProof,
    MSPHeader,
    MSPHeaderType,
    FabricMSPTypeURLs
} from "../src/proto/FabricMSPClientState.sol";

contract FabricMSPClientStateTest is Test {
    // fixture lê um arquivo test/fixtures/<nome>.hex.
    function fixture(string memory name) internal view returns (bytes memory) {
        return vm.parseBytes(vm.readFile(string.concat("test/fixtures/", name, ".hex")));
    }

    // decodeClientState é um wrapper externo: o vm.expectRevert precisa de uma
    // chamada externa, e funções internas de library são embutidas.
    function decodeClientState(bytes memory bs) external pure returns (ClientState.Data memory) {
        return ClientState.decode(bs);
    }

    // decodeHeader é um wrapper externo, pelo mesmo motivo do
    // decodeClientState.
    function decodeHeader(bytes memory bs) external pure returns (Header.Data memory) {
        return Header.decode(bs);
    }

    // ------------------------------------------------------------------
    // ClientState/ConsensusState reais (MSPConfig/políticas da rede
    // fabric_chain_0, mesmo caminho do Prover.CreateInitialLightClientState)
    // ------------------------------------------------------------------

    // test_ClientStateReal_RoundTrip: o ClientState real da fabric_chain_0 tem
    // os campos esperados e volta aos mesmos bytes.
    function test_ClientStateReal_RoundTrip() public view {
        bytes memory bs = fixture("client_state_real");
        ClientState.Data memory cs = ClientState.decode(bs);

        assertEq(cs.id, "fabric_chain_0");
        assertEq(cs.last_chaincode_header.sequence.value, 1);
        assertEq(cs.last_chaincode_header.sequence.timestamp, 1790000000);
        assertEq(cs.last_chaincode_header.proof.proposal.length, 0);
        assertEq(cs.last_chaincode_header.proof.identities.length, 0);

        assertEq(cs.last_chaincode_info.channel_id, "channel-all");
        assertEq(cs.last_chaincode_info.chaincode_id.path, "");
        assertEq(cs.last_chaincode_info.chaincode_id.name, "cc_ibc");
        assertEq(cs.last_chaincode_info.chaincode_id.version, "1.0");
        assertEq(cs.last_chaincode_info.endorsement_policy.length, 25);
        assertEq(cs.last_chaincode_info.ibc_policy.length, 25);
        assertFalse(cs.last_chaincode_info.has_proof);

        assertEq(cs.last_msp_infos.infos.length, 1);
        assertEq(cs.last_msp_infos.infos[0].msp_id, "Org1MSP");
        assertEq(cs.last_msp_infos.infos[0].config.length, 4809);
        assertEq(cs.last_msp_infos.infos[0].policy.length, 0);
        assertFalse(cs.last_msp_infos.infos[0].freezed);

        Height.Data memory h = ClientState.latestHeight(cs);
        assertEq(h.revision_number, 0);
        assertEq(h.revision_height, 1);

        assertEq(ClientState.encode(cs), bs);
    }

    // test_ConsensusStateReal_RoundTrip: o ConsensusState real volta aos mesmos
    // bytes.
    function test_ConsensusStateReal_RoundTrip() public view {
        bytes memory bs = fixture("consensus_state_real");
        ConsensusState.Data memory cons = ConsensusState.decode(bs);
        assertEq(cons.timestamp, 1790000000);
        assertEq(ConsensusState.encode(cons), bs);
    }

    // test_AnyWrapped_RoundTrip: ClientState, ConsensusState e Header dentro de
    // um Any, no formato exato que o IBCHandler recebe.
    function test_AnyWrapped_RoundTrip() public view {
        bytes memory bs = fixture("any_client_state_real");
        Any.Data memory a = Any.decode(bs);
        assertEq(a.type_url, FabricMSPTypeURLs.CLIENT_STATE);
        ClientState.Data memory cs = ClientState.decode(a.value);
        assertEq(cs.id, "fabric_chain_0");
        assertEq(Any.encode(Any.Data({type_url: a.type_url, value: ClientState.encode(cs)})), bs);

        bs = fixture("any_consensus_state_real");
        a = Any.decode(bs);
        assertEq(a.type_url, FabricMSPTypeURLs.CONSENSUS_STATE);
        assertEq(
            Any.encode(Any.Data({type_url: a.type_url, value: ConsensusState.encode(ConsensusState.decode(a.value))})),
            bs
        );

        bs = fixture("any_header_update");
        a = Any.decode(bs);
        assertEq(a.type_url, FabricMSPTypeURLs.HEADER);
        assertEq(Any.encode(Any.Data({type_url: a.type_url, value: Header.encode(Header.decode(a.value))})), bs);
    }

    // ------------------------------------------------------------------
    // Cobertura de todos os campos (nullable presentes, repeated > 1,
    // bool/enum setados, int64 negativo)
    // ------------------------------------------------------------------

    // test_ClientStateFull_RoundTrip: ClientState com todos os campos
    // preenchidos (opcionais, repeated, bool, int64 negativo).
    function test_ClientStateFull_RoundTrip() public view {
        bytes memory bs = fixture("client_state_full");
        ClientState.Data memory cs = ClientState.decode(bs);

        assertEq(cs.last_chaincode_header.sequence.value, 300);
        assertEq(cs.last_chaincode_header.sequence.timestamp, -5);
        CommitmentProof.Data memory proof = cs.last_chaincode_header.proof;
        assertEq(proof.proposal, bytes("proposal-response-payload"));
        assertEq(proof.ns_index, 1);
        assertEq(proof.write_set_index, 2);
        assertEq(proof.identities.length, 2);
        assertEq(proof.identities[1], bytes("identity-peer1"));
        assertEq(proof.signatures.length, 2);
        assertEq(proof.signatures[0], bytes("signature-peer0"));

        assertEq(cs.last_chaincode_info.chaincode_id.path, "github.com/example/cc_ibc");
        assertTrue(cs.last_chaincode_info.has_proof);
        assertEq(cs.last_chaincode_info.proof.identities.length, 1);
        assertEq(cs.last_chaincode_info.proof.identities[0], bytes("admin-identity"));
        assertEq(cs.last_chaincode_info.proof.signatures[0], bytes("admin-signature"));

        assertEq(cs.last_msp_infos.infos.length, 2);
        assertEq(cs.last_msp_infos.infos[1].msp_id, "Org2MSP");
        assertEq(cs.last_msp_infos.infos[1].config, bytes("org2-msp-config"));
        assertEq(cs.last_msp_infos.infos[1].policy, bytes("org2-policy"));
        assertTrue(cs.last_msp_infos.infos[1].freezed);

        assertEq(ClientState.encode(cs), bs);
    }

    // test_CommitmentProof_RoundTrip: a CommitmentProof volta aos mesmos bytes.
    function test_CommitmentProof_RoundTrip() public view {
        bytes memory bs = fixture("commitment_proof");
        CommitmentProof.Data memory proof = CommitmentProof.decode(bs);
        assertEq(proof.ns_index, 1);
        assertEq(proof.identities.length, 2);
        assertEq(CommitmentProof.encode(proof), bs);
    }

    // test_HeaderUpdate_RoundTrip: o Header que o relayer manda (só
    // ChaincodeHeader) tem a altura certa e volta aos mesmos bytes.
    function test_HeaderUpdate_RoundTrip() public view {
        bytes memory bs = fixture("header_update");
        Header.Data memory h = Header.decode(bs);
        assertTrue(h.has_chaincode_header);
        assertFalse(h.has_chaincode_info);
        assertFalse(h.has_msp_headers);
        assertEq(h.chaincode_header.sequence.timestamp, 1790000100);
        assertEq(Header.height(h).revision_height, 2);
        assertEq(Header.encode(h), bs);
    }

    // test_HeaderFull_RoundTrip: Header com as três partes e vários MSPHeaders.
    function test_HeaderFull_RoundTrip() public view {
        bytes memory bs = fixture("header_full");
        Header.Data memory h = Header.decode(bs);
        assertTrue(h.has_chaincode_header);
        assertTrue(h.has_chaincode_info);
        assertTrue(h.has_msp_headers);
        assertEq(Header.height(h).revision_height, 3);

        assertEq(h.msp_headers.headers.length, 2);
        MSPHeader.Data memory m0 = h.msp_headers.headers[0];
        assertEq(uint256(m0.header_type), uint256(MSPHeaderType.CREATE));
        assertEq(m0.msp_id, "Org2MSP");
        assertEq(m0.config, bytes("org2-msp-config"));
        assertTrue(m0.has_proof);
        MSPHeader.Data memory m1 = h.msp_headers.headers[1];
        assertEq(uint256(m1.header_type), uint256(MSPHeaderType.FREEZE));
        assertEq(m1.msp_id, "Org3MSP");
        assertEq(m1.config.length, 0);
        assertFalse(m1.has_proof);

        assertEq(Header.encode(h), bs);
    }

    // test_HeaderInfoOnly_HeightZero: Header só com ChaincodeInfo tem altura
    // zero.
    function test_HeaderInfoOnly_HeightZero() public view {
        bytes memory bs = fixture("header_info_only");
        Header.Data memory h = Header.decode(bs);
        assertFalse(h.has_chaincode_header);
        assertTrue(h.has_chaincode_info);
        assertFalse(h.has_msp_headers);
        assertEq(Header.height(h).revision_height, 0);
        assertEq(Header.encode(h), bs);
    }

    // ------------------------------------------------------------------
    // Entrada malformada (bytes vêm do relayer, não confiável)
    // ------------------------------------------------------------------

    // test_Revert_NestedLengthOverflow: sub-mensagem que declara mais bytes do
    // que existem reverte.
    function test_Revert_NestedLengthOverflow() public {
        // campo 2 (last_chaincode_header) declara 5 bytes, só existem 2
        vm.expectRevert(FabricProtoWire.FabricProtoOutOfBounds.selector);
        this.decodeClientState(hex"1205" hex"0a00");
    }

    // test_Revert_WrongWireType: campo com wire type errado reverte.
    function test_Revert_WrongWireType() public {
        // campo 1 (id, string) chegando como varint
        vm.expectRevert(abi.encodeWithSelector(FabricProtoWire.FabricProtoInvalidWireType.selector, 1));
        this.decodeClientState(hex"0801");
    }

    // test_Revert_UnknownMSPHeaderType: tipo de MSPHeader desconhecido reverte.
    function test_Revert_UnknownMSPHeaderType() public {
        // Header{msp_headers{headers[{type: 9}]}}
        vm.expectRevert(abi.encodeWithSelector(MSPHeader.FabricProtoUnknownMSPHeaderType.selector, 9));
        this.decodeHeader(hex"1a04" hex"0a02" hex"0809");
    }

    // test_Revert_TruncatedRealClientState: ClientState real cortado no fim
    // reverte.
    function test_Revert_TruncatedRealClientState() public {
        bytes memory bs = fixture("client_state_real");
        assembly {
            mstore(bs, sub(mload(bs), 10))
        }
        vm.expectRevert();
        this.decodeClientState(bs);
    }

    // test_UnknownFieldSkipped: campo desconhecido é ignorado (como no Go) e
    // some ao codificar de novo.
    function test_UnknownFieldSkipped() public pure {
        ConsensusState.Data memory cons = ConsensusState.decode(hex"0805" hex"4807");
        assertEq(cons.timestamp, 5);
        assertEq(ConsensusState.encode(cons), hex"0805");
    }

    // test_GasDecodeRealClientState mede o gas para decodificar o ClientState
    // real.
    function test_GasDecodeRealClientState() public {
        bytes memory bs = fixture("any_client_state_real");
        uint256 g = gasleft();
        ClientState.decode(Any.decode(bs).value);
        emit log_named_uint("gas decode Any+ClientState real", g - gasleft());
    }
}
