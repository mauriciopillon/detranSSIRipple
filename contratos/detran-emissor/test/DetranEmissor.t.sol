// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do DetranEmissor: solicitacao aceita com ack adiado e confirmada pelo
emissor do Detran, sem recusa por regra de negocio (o pagamento ja foi feito),
conta errada, pacote com defeito recusado na chegada, permissoes e handshake do
canal. O IBCHandler e um mock com a mesma interface; o pacote e o JSON que o
json.Marshal do Go gera para o SolicitaEmissaoCRLV.
*/
import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {IIBCModuleErrors} from "yui-ibc-solidity/core/26-router/IIBCModuleErrors.sol";
import {Channel, ChannelCounterparty} from "yui-ibc-solidity/proto/Channel.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {DetranEmissor} from "../src/DetranEmissor.sol";

// IBCHandler: guarda os acks gravados pelo app
contract HandlerMock {
    struct Ack {
        string porta;
        string canal;
        uint64 sequencia;
        bytes ack;
    }

    Ack[] public acks;

    function writeAcknowledgement(string calldata porta, string calldata canal, uint64 sequencia, bytes calldata ack)
        external
    {
        require(ack.length != 0, "IBCChannelEmptyAcknowledgement");
        acks.push(Ack(porta, canal, sequencia, ack));
    }

    function total() external view returns (uint256) {
        return acks.length;
    }
}

contract DetranEmissorTest is Test {
    address constant EMISSOR = address(0xE1);
    string constant PORTA = "emissao";
    string constant CANAL = "channel-1";
    string constant PEDIDO = "TRF-a1b2c3d4e5f60718";
    string constant PLACA = "ABC1D23";
    string constant CRLV_ANTERIOR = "crlv-001";
    string constant CRLV_NOVA = "crlv-002";
    string constant DID_VENDEDOR = "did:ethr:0x1111111111111111111111111111111111111111";
    string constant DID_COMPRADOR = "did:ethr:0x2222222222222222222222222222222222222222";
    string constant CD_CRLV = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/"
        "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732:CRLV:1.0/detran";

    HandlerMock handler;
    DetranEmissor app;

    function setUp() public {
        handler = new HandlerMock();
        app = new DetranEmissor(address(handler), PORTA, EMISSOR);
    }

    // ============== Ajudantes ==============

    function _solicitacao(string memory pedido, string memory comprador, string memory credDef)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            '{"pedidoID":"',
            pedido,
            '","placa":"',
            PLACA,
            '","didVendedor":"',
            DID_VENDEDOR,
            '","didComprador":"',
            comprador,
            '","crlvAnterior":"',
            CRLV_ANTERIOR,
            '","credDefCRLV":"',
            credDef,
            '"}'
        );
    }

    function _valida() internal pure returns (bytes memory) {
        return _solicitacao(PEDIDO, DID_COMPRADOR, CD_CRLV);
    }

    function _pacote(bytes memory dados, uint64 sequencia) internal pure returns (Packet memory p) {
        p.sequence = sequencia;
        p.sourcePort = PORTA;
        p.sourceChannel = "channel-0";
        p.destinationPort = PORTA;
        p.destinationChannel = CANAL;
        p.data = dados;
        p.timeoutHeight = Height.Data(0, 0);
        p.timeoutTimestamp = 1;
    }

    function _receber(bytes memory dados, uint64 sequencia) internal returns (string memory) {
        vm.prank(address(handler));
        return string(app.onRecvPacket(_pacote(dados, sequencia), address(0)));
    }

    function _recusa(string memory pedido, string memory motivo) internal pure returns (string memory) {
        return
            string.concat('{"ok":false,"motivo":"', motivo, '","pedidoID":"', pedido, '","idCRLV":"","hashCredDef":""}');
    }

    function _ultimoAck()
        internal
        view
        returns (string memory porta, string memory canal, uint64 seq, string memory ack)
    {
        bytes memory bz;
        (porta, canal, seq, bz) = handler.acks(handler.total() - 1);
        ack = string(bz);
    }

    // ============== Fluxo feliz ==============

    function test_AceitaComAckAdiado() public {
        vm.expectEmit(address(app));
        emit DetranEmissor.EmissaoSolicitada(
            keccak256(bytes(PEDIDO)), PEDIDO, PLACA, DID_VENDEDOR, DID_COMPRADOR, CRLV_ANTERIOR, CD_CRLV, 7
        );
        assertEq(_receber(_valida(), 7), "");
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
        // ack so depois da confirmacao
        assertEq(handler.total(), 0);
    }

    // saida literal do processo.Codificar(SolicitaEmissaoCRLV) no Go
    function test_PacoteDoGo() public {
        bytes memory doGo = bytes(
            '{"pedidoID":"TRF-a1b2c3d4e5f60718","placa":"ABC1D23",'
            '"didVendedor":"did:ethr:0x1111111111111111111111111111111111111111",'
            '"didComprador":"did:ethr:0x2222222222222222222222222222222222222222","crlvAnterior":"crlv-001",'
            '"credDefCRLV":"did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/'
            'did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732:CRLV:1.0/detran"}'
        );
        assertEq(doGo, _valida());
        assertEq(_receber(doGo, 7), "");
    }

    function test_ConfirmarGravaOAck() public {
        _receber(_valida(), 7);

        vm.expectEmit(address(app));
        emit DetranEmissor.EmissaoConfirmada(keccak256(bytes(PEDIDO)), PEDIDO, CRLV_NOVA);
        vm.prank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);

        (string memory porta, string memory canal, uint64 seq, string memory ack) = _ultimoAck();
        assertEq(porta, PORTA);
        assertEq(canal, CANAL);
        assertEq(seq, 7);
        assertEq(
            ack,
            string.concat(
                '{"ok":true,"motivo":"","pedidoID":"',
                PEDIDO,
                '","idCRLV":"',
                CRLV_NOVA,
                '","hashCredDef":"',
                vm.toString(keccak256(bytes(CD_CRLV))),
                '"}'
            )
        );
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.CONFIRMADA));
    }

    // ============== Sem recusa por regra de negocio ==============

    // DIDs e CredDef foram conferidos na AuthN/Z: o contrato nao os consulta e
    // aceita qualquer valor bem formado
    function test_AceitaSemConferirDIDsECredDef() public {
        bytes memory dados = _solicitacao(PEDIDO, "did:ethr:0xdesconhecido", "cd-x");
        assertEq(_receber(dados, 7), "");
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
        vm.prank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        (,,, string memory ack) = _ultimoAck();
        assertEq(
            ack,
            string.concat(
                '{"ok":true,"motivo":"","pedidoID":"',
                PEDIDO,
                '","idCRLV":"',
                CRLV_NOVA,
                '","hashCredDef":"',
                vm.toString(keccak256(bytes("cd-x"))),
                '"}'
            )
        );
    }

    // sem emissor a solicitacao fica pendente; o dono define o emissor e ela e
    // confirmada no pacote original
    function test_SemEmissorFicaPendente() public {
        app.definirEmissor(address(0));
        assertEq(_receber(_valida(), 7), "");
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
        app.definirEmissor(EMISSOR);
        vm.prank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        (,, uint64 seq,) = _ultimoAck();
        assertEq(seq, 7);
    }

    // ============== Emissor ==============

    function test_SoOEmissorConfirma() public {
        _receber(_valida(), 7);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.SoEmissor.selector, address(this)));
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        assertEq(handler.total(), 0);
    }

    function test_ConfirmaUmaVezSo() public {
        _receber(_valida(), 7);
        vm.startPrank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        vm.expectRevert(
            abi.encodeWithSelector(DetranEmissor.EmissaoNaoPendente.selector, PEDIDO, DetranEmissor.Situacao.CONFIRMADA)
        );
        app.confirmarEmissao(PEDIDO, "crlv-003");
        vm.stopPrank();
        assertEq(handler.total(), 1);
    }

    function test_PedidoDesconhecidoNaoConfirma() public {
        vm.prank(EMISSOR);
        vm.expectRevert(
            abi.encodeWithSelector(DetranEmissor.EmissaoNaoPendente.selector, "TRF-x", DetranEmissor.Situacao.NENHUMA)
        );
        app.confirmarEmissao("TRF-x", CRLV_NOVA);
    }

    function test_TextoQueQuebraOJSON() public {
        _receber(_valida(), 7);
        vm.startPrank(EMISSOR);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, 'crlv"x'));
        app.confirmarEmissao(PEDIDO, 'crlv"x');
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, ""));
        app.confirmarEmissao(PEDIDO, "");
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, "a\\b"));
        app.confirmarEmissao(PEDIDO, "a\\b");
        vm.stopPrank();
    }

    function test_SoODonoTrocaOEmissor() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        app.definirEmissor(address(0xBAD));

        app.definirEmissor(address(0xE2));
        _receber(_valida(), 7);
        vm.prank(address(0xE2));
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        assertEq(handler.total(), 1);
    }

    // ============== Pacote com defeito (ack de recusa na hora) ==============

    function test_PedidoRepetido() public {
        _receber(_valida(), 7);
        assertEq(_receber(_valida(), 8), _recusa(PEDIDO, string.concat("pedido ", PEDIDO, " ja recebido")));
        // a primeira solicitacao continua pendente e e confirmada no pacote 7
        vm.prank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA);
        (,, uint64 seq,) = _ultimoAck();
        assertEq(seq, 7);
    }

    function test_CamposVazios() public {
        assertEq(
            _receber(_solicitacao("", DID_COMPRADOR, CD_CRLV), 7),
            _recusa("", "solicitacao sem pedido, placa ou CRLV anterior")
        );
    }

    function test_ForaDoFormatoNaoReverte() public {
        string memory recusa = _recusa("", "SolicitaEmissaoCRLV fora do formato");
        assertEq(_receber("", 7), recusa);
        assertEq(_receber("nao e json", 7), recusa);
        // campos fora da ordem do Go, espaco e escape
        assertEq(_receber(bytes(string.concat('{"placa":"', PLACA, '"}')), 7), recusa);
        assertEq(_receber(bytes.concat(" ", _valida()), 7), recusa);
        assertEq(_receber(_solicitacao('TRF-\\"1', DID_COMPRADOR, CD_CRLV), 7), recusa);
        assertEq(_receber(bytes.concat(_valida(), "x"), 7), recusa);
    }

    function test_SoOHandlerEntrega() public {
        vm.expectRevert(abi.encodeWithSelector(IIBCModuleErrors.IBCModuleInvalidSender.selector, address(this)));
        app.onRecvPacket(_pacote(_valida(), 7), address(0));
    }

    // ============== Canal ==============

    function _init(Channel.Order order, string memory portaContraparte, string memory versao)
        internal
        pure
        returns (IIBCModule.MsgOnChanOpenInit memory m)
    {
        m.order = order;
        m.portId = PORTA;
        m.channelId = CANAL;
        m.counterparty = ChannelCounterparty.Data(portaContraparte, "");
        m.version = versao;
    }

    function test_AbreCanalComACCIbc() public {
        vm.prank(address(handler));
        (address mod, string memory versao) = app.onChanOpenInit(_init(Channel.Order.ORDER_UNORDERED, PORTA, ""));
        assertEq(mod, address(app));
        assertEq(versao, app.VERSAO());
    }

    function test_RecusaCanalErrado() public {
        vm.startPrank(address(handler));
        vm.expectRevert(DetranEmissor.OrdemInvalida.selector);
        app.onChanOpenInit(_init(Channel.Order.ORDER_ORDERED, PORTA, ""));
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.PortaInvalida.selector, "detran"));
        app.onChanOpenInit(_init(Channel.Order.ORDER_UNORDERED, "detran", ""));
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.VersaoInvalida.selector, "detran-1"));
        app.onChanOpenInit(_init(Channel.Order.ORDER_UNORDERED, PORTA, "detran-1"));
        vm.stopPrank();
    }

    function test_TryExigeAMesmaVersaoEPorta() public {
        IIBCModule.MsgOnChanOpenTry memory m;
        m.order = Channel.Order.ORDER_UNORDERED;
        m.portId = PORTA;
        m.channelId = CANAL;
        m.counterparty = ChannelCounterparty.Data(PORTA, "channel-0");
        m.counterpartyVersion = "detran-emissao-1";
        vm.startPrank(address(handler));
        (, string memory versao) = app.onChanOpenTry(m);
        assertEq(versao, "detran-emissao-1");

        m.counterpartyVersion = "outra";
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.VersaoInvalida.selector, "outra"));
        app.onChanOpenTry(m);

        m.counterpartyVersion = "detran-emissao-1";
        m.counterparty = ChannelCounterparty.Data("transfer", "channel-0");
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.PortaInvalida.selector, "transfer"));
        app.onChanOpenTry(m);
        vm.stopPrank();
    }

    function test_CanalNaoFecha() public {
        IIBCModule.MsgOnChanCloseInit memory m;
        vm.prank(address(handler));
        vm.expectRevert(DetranEmissor.CanalNaoFecha.selector);
        app.onChanCloseInit(m);
    }
}
