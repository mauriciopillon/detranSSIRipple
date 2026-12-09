// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do DetranEmissor: solicitacao aceita com ack adiado e confirmada pelo
emissor do Detran, sem recusa por regra de negocio (o pagamento ja foi feito),
conta errada, revogacao e ack na mesma transacao, lote (uma revogacao e um ack
por pedido, tudo ou nada), pacote com defeito recusado na chegada, permissoes e
handshake do canal. O IBCHandler e o RevocationRegistry
sao mocks com a mesma interface (o registro confere a assinatura como o da
indy_besu); o pacote e o JSON que o json.Marshal do Go gera para o
SolicitaEmissaoCRLV.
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

// RevocationRegistry: exige o papel ENDORSER de quem chama e confere a
// assinatura como o createRevocationRegistryEntrySigned da indy_besu
contract RegistroMock {
    error Unauthorized(address conta);
    error NotIdentityOwner(address ator, address identidade);

    mapping(address => bool) public endorser;

    event RevocationRegistryEntryCreated(bytes32 indexed revRegDefId, bytes revRegEntry);

    function definirEndorser(address conta, bool sim) external {
        endorser[conta] = sim;
    }

    function hashAssinado(address identity, bytes32 revRegDefId, string memory issuerId, bytes memory revRegEntry)
        private
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encodePacked(
                bytes1(0x19),
                bytes1(0),
                address(this),
                identity,
                "createRevocationRegistryEntry",
                revRegDefId,
                issuerId,
                revRegEntry
            )
        );
    }

    function createRevocationRegistryEntrySigned(
        address identity,
        uint8 sigV,
        bytes32 sigR,
        bytes32 sigS,
        bytes32 revRegDefId,
        string calldata issuerId,
        bytes calldata revRegEntry
    ) external {
        if (!endorser[msg.sender]) revert Unauthorized(msg.sender);
        address ator = ecrecover(hashAssinado(identity, revRegDefId, issuerId, revRegEntry), sigV, sigR, sigS);
        if (ator != identity) revert NotIdentityOwner(ator, identity);
        emit RevocationRegistryEntryCreated(revRegDefId, revRegEntry);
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

    // chave do DID do Detran (dono do registro de revogacao da CRLV)
    uint256 constant CHAVE_DETRAN = 0xA11CE;
    bytes32 constant ID_REGISTRO = keccak256("registro-crlv");
    bytes constant ENTRADA = '{"currentAccumulator":"21 1","revoked":[0]}';

    HandlerMock handler;
    RegistroMock registro;
    DetranEmissor app;

    function setUp() public {
        handler = new HandlerMock();
        registro = new RegistroMock();
        app = new DetranEmissor(address(handler), PORTA, EMISSOR, address(registro));
        registro.definirEndorser(address(app), true);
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

    function _revogacao(uint256 chave) internal view returns (DetranEmissor.Revogacao memory rev) {
        address detran = vm.addr(CHAVE_DETRAN);
        string memory emissorId = string.concat("did:ethr:", vm.toString(detran));
        // hash calculado aqui, sem chamar o registro (nao consome o prank)
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0x19),
                bytes1(0),
                address(registro),
                detran,
                "createRevocationRegistryEntry",
                ID_REGISTRO,
                emissorId,
                ENTRADA
            )
        );
        (rev.v, rev.r, rev.s) = vm.sign(chave, hash);
        rev.identidade = detran;
        rev.idRegistro = ID_REGISTRO;
        rev.emissorId = emissorId;
        rev.entrada = ENTRADA;
    }

    // confirmacao do emissor com a revogacao assinada pelo Detran
    function _confirmar(string memory pedido, string memory crlv) internal {
        app.confirmarEmissao(pedido, crlv, _revogacao(CHAVE_DETRAN));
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
        _confirmar(PEDIDO, CRLV_NOVA);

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

    // ============== Revogacao e ack na mesma transacao ==============

    function test_ConfirmarPublicaARevogacao() public {
        _receber(_valida(), 7);
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.expectCall(
            address(registro),
            abi.encodeCall(
                RegistroMock.createRevocationRegistryEntrySigned,
                (rev.identidade, rev.v, rev.r, rev.s, ID_REGISTRO, rev.emissorId, ENTRADA)
            )
        );
        vm.expectEmit(address(registro));
        emit RegistroMock.RevocationRegistryEntryCreated(ID_REGISTRO, ENTRADA);
        vm.prank(EMISSOR);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA, rev);
        assertEq(handler.total(), 1);
    }

    // revogacao recusada pelo registro: a transacao reverte e o pedido continua
    // pendente, sem ack
    function _semAck(DetranEmissor.Revogacao memory rev, bytes memory erro) internal {
        _receber(_valida(), 7);
        vm.prank(EMISSOR);
        vm.expectRevert(erro);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA, rev);
        assertEq(handler.total(), 0);
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
    }

    function test_RevogacaoAssinadaPorOutraChaveNaoGravaAck() public {
        DetranEmissor.Revogacao memory rev = _revogacao(0xBAD);
        _semAck(rev, abi.encodeWithSelector(RegistroMock.NotIdentityOwner.selector, vm.addr(0xBAD), rev.identidade));
    }

    function test_RevogacaoAdulteradaNaoGravaAck() public {
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        rev.entrada = '{"currentAccumulator":"21 1","revoked":[1]}';
        _receber(_valida(), 7);
        vm.prank(EMISSOR);
        vm.expectPartialRevert(RegistroMock.NotIdentityOwner.selector);
        app.confirmarEmissao(PEDIDO, CRLV_NOVA, rev);
        assertEq(handler.total(), 0);
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
    }

    // sem o papel ENDORSER o contrato nao publica a revogacao nem grava o ack
    function test_SemPapelNoRegistroNaoGravaAck() public {
        registro.definirEndorser(address(app), false);
        _semAck(_revogacao(CHAVE_DETRAN), abi.encodeWithSelector(RegistroMock.Unauthorized.selector, address(app)));
    }

    // CRLV anterior ja revogada por outro caminho: so o ack, sem chamar o registro
    function test_ConfirmarSemRevogar() public {
        _receber(_valida(), 7);
        vm.expectCall(address(registro), bytes(""), 0);
        vm.prank(EMISSOR);
        app.confirmarEmissaoSemRevogar(PEDIDO, CRLV_NOVA);
        (,, uint64 seq, string memory ack) = _ultimoAck();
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
        vm.prank(EMISSOR);
        vm.expectRevert(
            abi.encodeWithSelector(DetranEmissor.EmissaoNaoPendente.selector, PEDIDO, DetranEmissor.Situacao.CONFIRMADA)
        );
        _confirmar(PEDIDO, CRLV_NOVA);
    }

    function test_SoOEmissorConfirmaSemRevogar() public {
        _receber(_valida(), 7);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.SoEmissor.selector, address(this)));
        app.confirmarEmissaoSemRevogar(PEDIDO, CRLV_NOVA);
        assertEq(handler.total(), 0);
    }

    // ============== Lote ==============

    // n pedidos pendentes, sequencias 10, 11, ...
    function _lote(uint256 n) internal returns (string[] memory pedidos, string[] memory crlvs) {
        pedidos = new string[](n);
        crlvs = new string[](n);
        for (uint256 i = 0; i < n; i++) {
            pedidos[i] = string.concat("TRF-lote", vm.toString(i));
            crlvs[i] = string.concat("CRLV-", vm.toString(100 + i));
            _receber(_solicitacao(pedidos[i], DID_COMPRADOR, CD_CRLV), uint64(10 + i));
        }
    }

    function test_LoteUmaRevogacaoEUmAckPorPedido() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(3);
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.expectCall(
            address(registro),
            abi.encodeCall(
                RegistroMock.createRevocationRegistryEntrySigned,
                (rev.identidade, rev.v, rev.r, rev.s, ID_REGISTRO, rev.emissorId, ENTRADA)
            ),
            1
        );
        vm.prank(EMISSOR);
        app.confirmarEmissoes(pedidos, crlvs, rev);

        assertEq(handler.total(), 3);
        for (uint256 i = 0; i < 3; i++) {
            (string memory porta, string memory canal, uint64 seq, bytes memory bz) = handler.acks(i);
            assertEq(porta, PORTA);
            assertEq(canal, CANAL);
            assertEq(seq, 10 + i);
            assertEq(
                string(bz),
                string.concat(
                    '{"ok":true,"motivo":"","pedidoID":"',
                    pedidos[i],
                    '","idCRLV":"',
                    crlvs[i],
                    '","hashCredDef":"',
                    vm.toString(keccak256(bytes(CD_CRLV))),
                    '"}'
                )
            );
            assertEq(uint8(app.situacao(pedidos[i])), uint8(DetranEmissor.Situacao.CONFIRMADA));
        }
    }

    // um pedido do lote fora de PENDENTE reverte o lote inteiro
    function _loteReverte(string[] memory pedidos, string[] memory crlvs, bytes memory erro) internal {
        vm.prank(EMISSOR);
        vm.expectRevert(erro);
        app.confirmarEmissoes(pedidos, crlvs, _revogacao(CHAVE_DETRAN));
        assertEq(handler.total(), 0);
        assertEq(uint8(app.situacao(pedidos[0])), uint8(DetranEmissor.Situacao.PENDENTE));
    }

    function test_LoteComPedidoDesconhecidoNaoGravaNada() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(3);
        pedidos[2] = "TRF-desconhecido";
        _loteReverte(
            pedidos,
            crlvs,
            abi.encodeWithSelector(
                DetranEmissor.EmissaoNaoPendente.selector, pedidos[2], DetranEmissor.Situacao.NENHUMA
            )
        );
    }

    function test_LoteComPedidoRepetidoNaoGravaNada() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(3);
        pedidos[2] = pedidos[0];
        _loteReverte(
            pedidos,
            crlvs,
            abi.encodeWithSelector(
                DetranEmissor.EmissaoNaoPendente.selector, pedidos[0], DetranEmissor.Situacao.CONFIRMADA
            )
        );
    }

    function test_LoteComPedidoJaConfirmadoNaoGravaNada() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(3);
        vm.prank(EMISSOR);
        app.confirmarEmissaoSemRevogar(pedidos[1], crlvs[1]);
        vm.prank(EMISSOR);
        vm.expectRevert(
            abi.encodeWithSelector(
                DetranEmissor.EmissaoNaoPendente.selector, pedidos[1], DetranEmissor.Situacao.CONFIRMADA
            )
        );
        app.confirmarEmissoes(pedidos, crlvs, _revogacao(CHAVE_DETRAN));
        assertEq(handler.total(), 1);
        assertEq(uint8(app.situacao(pedidos[0])), uint8(DetranEmissor.Situacao.PENDENTE));
    }

    function test_LoteComRevogacaoRecusadaNaoGravaNada() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(3);
        DetranEmissor.Revogacao memory rev = _revogacao(0xBAD);
        vm.prank(EMISSOR);
        vm.expectRevert(abi.encodeWithSelector(RegistroMock.NotIdentityOwner.selector, vm.addr(0xBAD), rev.identidade));
        app.confirmarEmissoes(pedidos, crlvs, rev);
        assertEq(handler.total(), 0);
        for (uint256 i = 0; i < 3; i++) {
            assertEq(uint8(app.situacao(pedidos[i])), uint8(DetranEmissor.Situacao.PENDENTE));
        }
    }

    function test_LoteDeTamanhoInvalido() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(2);
        string[] memory um = new string[](1);
        um[0] = crlvs[0];
        string[] memory vazio = new string[](0);
        vm.startPrank(EMISSOR);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.LoteInvalido.selector, 2, 1));
        app.confirmarEmissoes(pedidos, um, _revogacao(CHAVE_DETRAN));
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.LoteInvalido.selector, 0, 0));
        app.confirmarEmissoesSemRevogar(vazio, vazio);
        uint256 n = app.MAX_LOTE() + 1;
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.LoteInvalido.selector, n, n));
        app.confirmarEmissoesSemRevogar(new string[](n), new string[](n));
        vm.stopPrank();
        assertEq(handler.total(), 0);
    }

    function test_LoteSemRevogar() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(2);
        vm.expectCall(address(registro), bytes(""), 0);
        vm.prank(EMISSOR);
        app.confirmarEmissoesSemRevogar(pedidos, crlvs);
        assertEq(handler.total(), 2);
    }

    function test_SoOEmissorConfirmaLote() public {
        (string[] memory pedidos, string[] memory crlvs) = _lote(2);
        DetranEmissor.Revogacao memory rev = _revogacao(CHAVE_DETRAN);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.SoEmissor.selector, address(this)));
        app.confirmarEmissoes(pedidos, crlvs, rev);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.SoEmissor.selector, address(this)));
        app.confirmarEmissoesSemRevogar(pedidos, crlvs);
    }

    function test_RegistroSemCodigo() public {
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.RegistroInvalido.selector, address(0x2222)));
        new DetranEmissor(address(handler), PORTA, EMISSOR, address(0x2222));
    }

    // ============== Sem recusa por regra de negocio ==============

    // DIDs e CredDef foram conferidos na AuthN/Z: o contrato nao os consulta e
    // aceita qualquer valor bem formado
    function test_AceitaSemConferirDIDsECredDef() public {
        bytes memory dados = _solicitacao(PEDIDO, "did:ethr:0xdesconhecido", "cd-x");
        assertEq(_receber(dados, 7), "");
        assertEq(uint8(app.situacao(PEDIDO)), uint8(DetranEmissor.Situacao.PENDENTE));
        vm.prank(EMISSOR);
        _confirmar(PEDIDO, CRLV_NOVA);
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
        _confirmar(PEDIDO, CRLV_NOVA);
        (,, uint64 seq,) = _ultimoAck();
        assertEq(seq, 7);
    }

    // ============== Emissor ==============

    function test_SoOEmissorConfirma() public {
        _receber(_valida(), 7);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.SoEmissor.selector, address(this)));
        _confirmar(PEDIDO, CRLV_NOVA);
        assertEq(handler.total(), 0);
    }

    function test_ConfirmaUmaVezSo() public {
        _receber(_valida(), 7);
        vm.startPrank(EMISSOR);
        _confirmar(PEDIDO, CRLV_NOVA);
        vm.expectRevert(
            abi.encodeWithSelector(DetranEmissor.EmissaoNaoPendente.selector, PEDIDO, DetranEmissor.Situacao.CONFIRMADA)
        );
        _confirmar(PEDIDO, "crlv-003");
        vm.stopPrank();
        assertEq(handler.total(), 1);
    }

    function test_PedidoDesconhecidoNaoConfirma() public {
        vm.prank(EMISSOR);
        vm.expectRevert(
            abi.encodeWithSelector(DetranEmissor.EmissaoNaoPendente.selector, "TRF-x", DetranEmissor.Situacao.NENHUMA)
        );
        _confirmar("TRF-x", CRLV_NOVA);
    }

    function test_TextoQueQuebraOJSON() public {
        _receber(_valida(), 7);
        vm.startPrank(EMISSOR);
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, 'crlv"x'));
        _confirmar(PEDIDO, 'crlv"x');
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, ""));
        _confirmar(PEDIDO, "");
        vm.expectRevert(abi.encodeWithSelector(DetranEmissor.TextoInvalido.selector, "a\\b"));
        _confirmar(PEDIDO, "a\\b");
        vm.stopPrank();
    }

    function test_SoODonoTrocaOEmissor() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        app.definirEmissor(address(0xBAD));

        app.definirEmissor(address(0xE2));
        _receber(_valida(), 7);
        vm.prank(address(0xE2));
        _confirmar(PEDIDO, CRLV_NOVA);
        assertEq(handler.total(), 1);
    }

    // ============== Pacote com defeito (ack de recusa na hora) ==============

    function test_PedidoRepetido() public {
        _receber(_valida(), 7);
        assertEq(_receber(_valida(), 8), _recusa(PEDIDO, string.concat("pedido ", PEDIDO, " ja recebido")));
        // a primeira solicitacao continua pendente e e confirmada no pacote 7
        vm.prank(EMISSOR);
        _confirmar(PEDIDO, CRLV_NOVA);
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
