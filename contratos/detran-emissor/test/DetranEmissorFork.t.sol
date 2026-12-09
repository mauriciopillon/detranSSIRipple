// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
DetranEmissor contra os contratos reais da indy_besu, num fork local da rede
(nada e enviado a rede): RoleControl e RevocationRegistry do genesis, o DID e o
registro de revogacao da CRLV publicados pelo Detran. Confere o papel ENDORSER
dado pelo trustee, a assinatura no formato do createRevocationRegistryEntrySigned,
que revogacao recusada nao grava ack e o lote (uma revogacao, varios acks).

So roda com a rede no ar:
  INDY_FORK=http://127.0.0.1:8645 forge test --match-contract DetranEmissorForkTest
*/
import {Test} from "forge-std/Test.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {DetranEmissor} from "../src/DetranEmissor.sol";
import {HandlerMock} from "./DetranEmissor.t.sol";

interface IRoleControl {
    function assignRole(uint8 role, address account) external returns (uint8);
}

contract DetranEmissorForkTest is Test {
    address constant ROLE_CONTROL = 0x0000000000000000000000000000000000006666;
    address constant REGISTRO = 0x0000000000000000000000000000000000002222;
    uint8 constant ENDORSER = 2;
    // chaves de desenvolvimento: trustee do genesis e Detran (credenciais)
    uint256 constant CHAVE_TRUSTEE = 0x8bbbb1b345af56b560a5b20bd4b0ed1cd8cc9958a16262bc75118453cb546df7;
    uint256 constant CHAVE_DETRAN = 0xae6ae8e5ccbfb04590405997ee2d52d2b330726137b875053c36d94e974d162f;
    string constant DID_DETRAN = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732";
    string constant REGISTRO_CRLV = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/REV_REG_DEF/"
        "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732:CRLV:1.0/detran/r1";
    string constant PEDIDO = "TRF-fork000000000001";
    bytes constant ENTRADA = '{"revRegDefId":"x","issuerId":"y","revocationList":[],"currentAccumulator":"21 1"}';

    // mesmo evento do RevocationRegistryInterface
    event RevocationRegistryEntryCreated(
        bytes32 indexed revocationRegistryDefinitionId,
        uint256 indexed timestamp,
        uint256 parentBlockNumber,
        bytes revRegEntry
    );

    error Unauthorized(address sender);
    error NotIdentityOwner(address actor, address identity);

    HandlerMock handler;
    DetranEmissor app;
    address detran;

    function setUp() public {
        string memory rpc = vm.envOr("INDY_FORK", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        detran = vm.addr(CHAVE_DETRAN);
        handler = new HandlerMock();
        app = new DetranEmissor(address(handler), "emissao", detran, REGISTRO);

        Packet memory p;
        p.sequence = 1;
        p.sourcePort = "emissao";
        p.sourceChannel = "channel-0";
        p.destinationPort = "emissao";
        p.destinationChannel = "channel-1";
        p.data = abi.encodePacked(
            '{"pedidoID":"',
            PEDIDO,
            '","placa":"ABC1D23","didVendedor":"did:ethr:0x1","didComprador":"did:ethr:0x2",'
            '"crlvAnterior":"CRLV-1","credDefCRLV":"cd"}'
        );
        p.timeoutHeight = Height.Data(0, 0);
        p.timeoutTimestamp = 1;
        vm.prank(address(handler));
        app.onRecvPacket(p, address(0));
    }

    function _revogacao(uint256 chave) internal view returns (DetranEmissor.Revogacao memory rev) {
        bytes32 idRegistro = keccak256(bytes(REGISTRO_CRLV));
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0x19),
                bytes1(0),
                REGISTRO,
                detran,
                "createRevocationRegistryEntry",
                idRegistro,
                DID_DETRAN,
                ENTRADA
            )
        );
        (rev.v, rev.r, rev.s) = vm.sign(chave, hash);
        rev.identidade = detran;
        rev.idRegistro = idRegistro;
        rev.emissorId = DID_DETRAN;
        rev.entrada = ENTRADA;
    }

    function _darPapel() internal {
        vm.prank(vm.addr(CHAVE_TRUSTEE));
        IRoleControl(ROLE_CONTROL).assignRole(ENDORSER, address(app));
    }

    function test_SemPapelORegistroRecusa() public {
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.prank(detran);
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, address(app)));
        app.confirmarEmissao(PEDIDO, "CRLV-2", rev);
        assertEq(handler.total(), 0);
    }

    function test_ComPapelRevogaEGravaOAck() public {
        _darPapel();
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.expectEmit(true, false, false, false, REGISTRO);
        emit RevocationRegistryEntryCreated(rev.idRegistro, 0, 0, ENTRADA);
        vm.prank(detran);
        app.confirmarEmissao(PEDIDO, "CRLV-2", rev);
        assertEq(handler.total(), 1);
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.CONFIRMADA));
    }

    // lote de 2 pedidos: uma entrada de revogacao publicada pelo registro real e
    // dois acks na mesma transacao
    function test_LoteRevogaUmaVezEGravaOsAcks() public {
        Packet memory p;
        p.sequence = 2;
        p.sourcePort = "emissao";
        p.sourceChannel = "channel-0";
        p.destinationPort = "emissao";
        p.destinationChannel = "channel-1";
        p.data = abi.encodePacked(
            '{"pedidoID":"TRF-fork000000000002","placa":"XYZ9K87","didVendedor":"did:ethr:0x3",'
            '"didComprador":"did:ethr:0x4","crlvAnterior":"CRLV-3","credDefCRLV":"cd"}'
        );
        p.timeoutHeight = Height.Data(0, 0);
        p.timeoutTimestamp = 1;
        vm.prank(address(handler));
        app.onRecvPacket(p, address(0));

        _darPapel();
        string[] memory pedidos = new string[](2);
        pedidos[0] = PEDIDO;
        pedidos[1] = "TRF-fork000000000002";
        string[] memory crlvs = new string[](2);
        crlvs[0] = "CRLV-2";
        crlvs[1] = "CRLV-4";
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.expectEmit(true, false, false, false, REGISTRO);
        emit RevocationRegistryEntryCreated(rev.idRegistro, 0, 0, ENTRADA);
        vm.prank(detran);
        app.confirmarEmissoes(pedidos, crlvs, rev);
        assertEq(handler.total(), 2);
        assertEq(uint8(app.situacao(pedidos[1])), uint8(DetranEmissor.Situacao.CONFIRMADA));
    }

    function test_AssinaturaDeOutraChaveNaoGravaAck() public {
        _darPapel();
        uint256 outra = 0xBAD;
        DetranEmissor.Revogacao memory rev = _revogacao(outra);
        vm.prank(detran);
        vm.expectRevert(abi.encodeWithSelector(NotIdentityOwner.selector, vm.addr(outra), detran));
        app.confirmarEmissao(PEDIDO, "CRLV-2", rev);
        assertEq(handler.total(), 0);
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
    }
}
