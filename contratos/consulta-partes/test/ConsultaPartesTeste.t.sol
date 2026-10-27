// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do ConsultaPartesTeste: resposta para DIDs e VCs registrados e
desconhecidos, pacotes fora do formato, permissoes e handshake do canal. As
entradas sao o JSON exato do json.Marshal do processo.ConsultaPartes (Go).
*/
import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {IIBCModuleErrors} from "yui-ibc-solidity/core/26-router/IIBCModuleErrors.sol";
import {Channel} from "yui-ibc-solidity/proto/Channel.sol";
import {ChannelCounterparty} from "yui-ibc-solidity/proto/Channel.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {ConsultaPartesTeste} from "../src/ConsultaPartesTeste.sol";

contract ConsultaPartesTesteTest is Test {
    address constant HANDLER = address(0x1BC);
    string constant DID_DETRAN = "did:indybesu:detran";
    string constant DID_VENDEDOR = "did:indybesu:vendedor";
    string constant DID_COMPRADOR = "did:indybesu:comprador";

    ConsultaPartesTeste app;

    function setUp() public {
        app = new ConsultaPartesTeste(HANDLER);
    }

    function _pacote(bytes memory dados) internal pure returns (Packet memory p) {
        p.sequence = 3;
        p.sourcePort = "detran";
        p.sourceChannel = "channel-2";
        p.destinationPort = "detran";
        p.destinationChannel = "channel-2";
        p.data = dados;
        p.timeoutHeight = Height.Data(0, 0);
        p.timeoutTimestamp = 1;
    }

    function _receber(bytes memory dados) internal returns (string memory) {
        vm.prank(HANDLER);
        return string(app.onRecvPacket(_pacote(dados), address(0)));
    }

    function _registrarTudo() internal {
        app.setDID(DID_VENDEDOR, true, "0xaaa");
        app.setDID(DID_COMPRADOR, true, "0xbbb");
        app.setVC("cnh-1", true, DID_DETRAN);
        app.setVC("crlv-1", true, DID_DETRAN);
    }

    function test_RespostaComTudoRegistrado() public {
        _registrarTudo();
        vm.expectEmit(address(app));
        emit ConsultaPartesTeste.ConsultaRespondida("TRF-0123456789abcdef", 3);
        string memory ack = _receber(
            '{"pedidoID":"TRF-0123456789abcdef","dids":["did:indybesu:vendedor","did:indybesu:comprador"],"vcs":["cnh-1","crlv-1"]}'
        );
        assertEq(
            ack,
            '{"dids":[{"did":"did:indybesu:vendedor","ativo":true,"hashDoc":"0xaaa"},'
            '{"did":"did:indybesu:comprador","ativo":true,"hashDoc":"0xbbb"}],'
            '"vcs":[{"id":"cnh-1","ativa":true,"emissor":"did:indybesu:detran"},'
            '{"id":"crlv-1","ativa":true,"emissor":"did:indybesu:detran"}],"erro":""}'
        );
    }

    function test_DesconhecidosEInativosVoltamInativos() public {
        app.setDID(DID_VENDEDOR, false, "0xaaa");
        string memory ack =
            _receber('{"pedidoID":"TRF-1","dids":["did:indybesu:vendedor","did:indybesu:outro"],"vcs":["crlv-x"]}');
        assertEq(
            ack,
            '{"dids":[{"did":"did:indybesu:vendedor","ativo":false,"hashDoc":"0xaaa"},'
            '{"did":"did:indybesu:outro","ativo":false,"hashDoc":""}],'
            '"vcs":[{"id":"crlv-x","ativa":false,"emissor":""}],"erro":""}'
        );
    }

    function test_ListasNullEVazias() public {
        assertEq(_receber('{"pedidoID":"TRF-1","dids":null,"vcs":null}'), '{"dids":[],"vcs":[],"erro":""}');
        assertEq(_receber('{"pedidoID":"TRF-1","dids":[],"vcs":[]}'), '{"dids":[],"vcs":[],"erro":""}');
    }

    function test_ForaDoFormatoViraAckDeErro() public {
        string memory erro = '{"erro":"ConsultaPartes fora do formato"}';
        bytes[7] memory invalidos = [
            bytes(""),
            bytes("mock packet data"),
            bytes('{"pedidoID":"TRF-1","dids":["a"]}'), // sem vcs
            bytes('{"pedidoID":"TRF-1", "dids":["a"],"vcs":[]}'), // espaco
            bytes('{"pedidoID":"TRF-1","dids":["a\\"b"],"vcs":[]}'), // escape
            bytes('{"pedidoID":"TRF-1","dids":["a",],"vcs":[]}'), // virgula sobrando
            bytes('{"pedidoID":"TRF-1","dids":["a"],"vcs":[]}x') // lixo no fim
        ];
        for (uint256 k = 0; k < invalidos.length; k++) {
            assertEq(_receber(invalidos[k]), erro);
        }
    }

    function test_LimiteDeItens() public {
        bytes memory dids = '"d0"';
        for (uint256 k = 1; k < 17; k++) {
            dids = abi.encodePacked(dids, ',"d', vm.toString(k), '"');
        }
        bytes memory dados = abi.encodePacked('{"pedidoID":"TRF-1","dids":[', dids, '],"vcs":[]}');
        assertEq(_receber(dados), '{"erro":"ConsultaPartes fora do formato"}');
    }

    function test_SoOIBCHandlerEntregaPacote() public {
        vm.expectRevert(abi.encodeWithSelector(IIBCModuleErrors.IBCModuleInvalidSender.selector, address(this)));
        app.onRecvPacket(_pacote('{"pedidoID":"TRF-1","dids":null,"vcs":null}'), address(0));
    }

    function test_RegistroEmiteEventos() public {
        vm.expectEmit(address(app));
        emit ConsultaPartesTeste.DIDGravado(DID_VENDEDOR, true, "0xaaa");
        app.setDID(DID_VENDEDOR, true, "0xaaa");
        vm.expectEmit(address(app));
        emit ConsultaPartesTeste.VCGravada("crlv-1", false, DID_DETRAN);
        app.setVC("crlv-1", false, DID_DETRAN);
    }

    function test_SoODonoGravaORegistro() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBEEF)));
        app.setDID(DID_VENDEDOR, true, "0xaaa");
    }

    function test_RegistroSemEscape() public {
        vm.expectRevert(abi.encodeWithSelector(ConsultaPartesTeste.ValorComEscape.selector, 'a"b'));
        app.setVC('a"b', true, DID_DETRAN);
        vm.expectRevert(abi.encodeWithSelector(ConsultaPartesTeste.ValorComEscape.selector, "a\\b"));
        app.setDID(DID_VENDEDOR, true, "a\\b");
    }

    function _msgInit(Channel.Order order, string memory versao)
        internal
        pure
        returns (IIBCModule.MsgOnChanOpenInit memory m)
    {
        m.order = order;
        m.connectionHops = new string[](1);
        m.connectionHops[0] = "connection-0";
        m.portId = "detran";
        m.channelId = "channel-2";
        m.counterparty = ChannelCounterparty.Data("detran", "");
        m.version = versao;
    }

    function test_HandshakeDoCanal() public {
        vm.startPrank(HANDLER);
        (, string memory versao) = app.onChanOpenInit(_msgInit(Channel.Order.ORDER_UNORDERED, ""));
        assertEq(versao, "detran-1");

        vm.expectRevert(ConsultaPartesTeste.OrdemInvalida.selector);
        app.onChanOpenInit(_msgInit(Channel.Order.ORDER_ORDERED, "detran-1"));

        vm.expectRevert(abi.encodeWithSelector(ConsultaPartesTeste.VersaoInvalida.selector, "mockapp-1"));
        app.onChanOpenInit(_msgInit(Channel.Order.ORDER_UNORDERED, "mockapp-1"));

        IIBCModule.MsgOnChanOpenTry memory t;
        t.order = Channel.Order.ORDER_UNORDERED;
        t.portId = "detran";
        t.channelId = "channel-2";
        t.counterparty = ChannelCounterparty.Data("detran", "channel-2");
        t.counterpartyVersion = "detran-1";
        (, versao) = app.onChanOpenTry(t);
        assertEq(versao, "detran-1");

        vm.expectRevert(ConsultaPartesTeste.CanalNaoFecha.selector);
        app.onChanCloseInit(IIBCModule.MsgOnChanCloseInit("detran", "channel-2"));
        vm.stopPrank();
    }
}
