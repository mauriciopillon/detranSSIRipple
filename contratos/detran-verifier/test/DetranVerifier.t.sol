// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Testes do DetranVerifier: consulta aprovada com os hashes das CredDefs, DIDs
invalidos ou desativados, CredDefs desconhecidas ou de outro emissor, pacotes
fora do formato, permissoes e handshake do canal. Os registros do indy-besu sao
mocks com a mesma interface; a CredDef gravada e o JSON que o VDR escreve.
*/
import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {IIBCModuleErrors} from "yui-ibc-solidity/core/26-router/IIBCModuleErrors.sol";
import {Channel, ChannelCounterparty} from "yui-ibc-solidity/proto/Channel.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {
    CredentialDefinitionRecord,
    CredentialDefinitionMetadata
} from "indy-besu/anoncreds/CredentialDefinitionTypes.sol";
import {DidMetadata} from "indy-besu/did/DidTypes.sol";
import {DetranVerifier} from "../src/DetranVerifier.sol";

// UniversalDidResolver: so DIDs registrados resolvem
contract ResolverMock {
    mapping(string => bool) public existe;
    mapping(string => DidMetadata) private _meta;

    function gravar(string calldata did, address owner, bool desativado) external {
        existe[did] = true;
        _meta[did] = DidMetadata(owner, 0, 0, 0, desativado);
    }

    function resolveMetadata(string calldata did) external view returns (DidMetadata memory) {
        require(existe[did], "IncorrectDid");
        return _meta[did];
    }
}

// CredentialDefinitionRegistry: chave keccak256(id), reverte se nao existe
contract CredDefRegistryMock {
    mapping(bytes32 => bytes) private _credDefs;

    function gravar(string calldata id, bytes calldata credDef) external {
        _credDefs[keccak256(bytes(id))] = credDef;
    }

    function resolveCredentialDefinition(bytes32 id) external view returns (CredentialDefinitionRecord memory r) {
        require(_credDefs[id].length != 0, "CredentialDefinitionNotFound");
        r.credDef = _credDefs[id];
        r.metadata = CredentialDefinitionMetadata(1);
    }
}

contract DetranVerifierTest is Test {
    address constant HANDLER = address(0x1BC);
    string constant DID_DETRAN = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732";
    string constant DID_OUTRO = "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73";
    string constant DID_VENDEDOR = "did:ethr:0x1111111111111111111111111111111111111111";
    string constant DID_COMPRADOR = "did:ethr:0x2222222222222222222222222222222222222222";
    string constant CD_CNH = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/"
        "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732:CNH:1.0/detran";
    string constant CD_CRLV = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/"
        "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732:CRLV:1.0/detran";
    string constant CD_FALSA = "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73/anoncreds/v0/CLAIM_DEF/"
        "did:ethr:0xfe3b557e8fb62b89f4916b721be55ceb828dbd73:CNH:1.0/detran";

    ResolverMock resolver;
    CredDefRegistryMock registro;
    DetranVerifier app;

    function setUp() public {
        resolver = new ResolverMock();
        registro = new CredDefRegistryMock();
        app = new DetranVerifier(HANDLER, address(registro), address(resolver), DID_DETRAN);

        resolver.gravar(DID_DETRAN, address(0xf17f), false);
        resolver.gravar(DID_OUTRO, address(0xfe3b), false);
        resolver.gravar(DID_VENDEDOR, address(0x1111), false);
        resolver.gravar(DID_COMPRADOR, address(0x2222), false);
        registro.gravar(CD_CNH, _credDef(DID_DETRAN, "CNH"));
        registro.gravar(CD_CRLV, _credDef(DID_DETRAN, "CRLV"));
        registro.gravar(CD_FALSA, _credDef(DID_OUTRO, "CNH"));
    }

    // JSON da CredDef como o VDR grava
    function _credDef(string memory emissor, string memory schema) internal pure returns (bytes memory) {
        return abi.encodePacked(
            '{"issuerId":"',
            emissor,
            '","schemaId":"',
            emissor,
            "/anoncreds/v0/SCHEMA/",
            schema,
            '/1.0","credDefType":"CL","tag":"detran","value":{"primary":{"n":"1"}}}'
        );
    }

    function _consulta(string memory dids, string memory credDefs) internal pure returns (bytes memory) {
        return abi.encodePacked('{"pedidoID":"TRF-1","formato":"ANONCREDS","dids":', dids, ',"credDefs":', credDefs, "}");
    }

    function _lista(string memory a, string memory b) internal pure returns (string memory) {
        return string.concat('["', a, '","', b, '"]');
    }

    function _pacote(bytes memory dados) internal pure returns (Packet memory p) {
        p.sequence = 4;
        p.sourcePort = "detran";
        p.sourceChannel = "channel-3";
        p.destinationPort = "detran";
        p.destinationChannel = "channel-3";
        p.data = dados;
        p.timeoutHeight = Height.Data(0, 0);
        p.timeoutTimestamp = 1;
    }

    function _receber(bytes memory dados) internal returns (string memory) {
        vm.prank(HANDLER);
        return string(app.onRecvPacket(_pacote(dados), address(0)));
    }

    function _hex(string memory id) internal pure returns (string memory) {
        return vm.toString(keccak256(bytes(id)));
    }

    function _recusa(string memory motivo) internal pure returns (string memory) {
        return string.concat('{"ok":false,"motivo":"', motivo, '","hashes":[]}');
    }

    // ============== Consulta ==============

    function test_AprovadaComOsHashesNaOrdem() public {
        vm.expectEmit(address(app));
        emit DetranVerifier.ConsultaRespondida("TRF-1", 4, true, "");
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CRLV, CD_CNH)));
        assertEq(ack, string.concat('{"ok":true,"motivo":"","hashes":["', _hex(CD_CRLV), '","', _hex(CD_CNH), '"]}'));
    }

    function test_ConsultarIgualAoAck() public {
        bytes memory dados = _consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV));
        assertEq(string(app.consultar(dados)), _receber(dados));
    }

    function test_DIDInvalido() public {
        string memory did = "did:ethr:0x3333333333333333333333333333333333333333";
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, did), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("DID invalido: ", did)));
    }

    function test_DIDDesativado() public {
        resolver.gravar(DID_COMPRADOR, address(0x2222), true);
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("DID desativado: ", DID_COMPRADOR)));
    }

    function test_DIDSemDono() public {
        resolver.gravar(DID_VENDEDOR, address(0), false);
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("DID sem dono: ", DID_VENDEDOR)));
    }

    function test_CredDefDesconhecida() public {
        string memory id = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/x/y";
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, id)));
        assertEq(ack, _recusa(string.concat("CredDef desconhecida: ", id)));
    }

    function test_CredDefDeOutroEmissor() public {
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_FALSA, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("CredDef ", CD_FALSA, " emitida por ", DID_OUTRO, ", nao pelo Detran")));
    }

    function test_CredDefSemIssuerId() public {
        string memory id = "did:ethr:0xf17f52151ebef6c7334fad080c5704d77216b732/anoncreds/v0/CLAIM_DEF/z/w";
        registro.gravar(id, bytes('{"schemaId":"x","tag":"t"}'));
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, id)));
        assertEq(ack, _recusa(string.concat("CredDef sem issuerId: ", id)));
    }

    function test_DidDetranTrocadoRecusaAsCredDefsAntigas() public {
        app.definirDidDetran(DID_OUTRO);
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("CredDef ", CD_CNH, " emitida por ", DID_DETRAN, ", nao pelo Detran")));
    }

    function test_DetranDesativado() public {
        resolver.gravar(DID_DETRAN, address(0xf17f), true);
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa(string.concat("Detran: DID desativado: ", DID_DETRAN)));
    }

    function test_SemDidDetran() public {
        app.definirDidDetran("");
        string memory ack = _receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), _lista(CD_CNH, CD_CRLV)));
        assertEq(ack, _recusa("DID do Detran nao configurado"));
    }

    function test_ListasVazias() public {
        assertEq(_receber(_consulta("[]", _lista(CD_CNH, CD_CRLV))), _recusa("consulta sem DIDs"));
        assertEq(_receber(_consulta(_lista(DID_VENDEDOR, DID_COMPRADOR), "null")), _recusa("consulta sem CredDefs"));
    }

    function test_FormatoNaoSuportado() public {
        string memory ack = _receber(
            abi.encodePacked('{"pedidoID":"TRF-1","formato":"JWT","dids":["', DID_VENDEDOR, '"],"credDefs":["', CD_CNH, '"]}')
        );
        assertEq(ack, _recusa("formato JWT nao suportado"));
    }

    function test_ForaDoFormatoNaoReverte() public {
        string memory esperado = _recusa("ConsultaPartes fora do formato");
        // formato antigo (ConsultaPartes da ponte, removida na T24)
        assertEq(_receber('{"pedidoID":"TRF-1","dids":["a"],"vcs":["b"]}'), esperado);
        assertEq(_receber('{"pedidoID":"TRF-1", "formato":"ANONCREDS","dids":[],"credDefs":[]}'), esperado);
        assertEq(_receber('{"pedidoID":"TR\\"F","formato":"ANONCREDS","dids":[],"credDefs":[]}'), esperado);
        assertEq(_receber('{"pedidoID":"TRF-1","formato":"ANONCREDS","dids":[],"credDefs":[]}x'), esperado);
        assertEq(_receber(""), esperado);
    }

    // ============== Permissoes ==============

    function test_SoOHandlerEntrega() public {
        vm.expectRevert(abi.encodeWithSelector(IIBCModuleErrors.IBCModuleInvalidSender.selector, address(this)));
        app.onRecvPacket(_pacote(_consulta("[]", "[]")), address(0));
    }

    function test_SoODonoTrocaODidDetran() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        app.definirDidDetran(DID_OUTRO);
    }

    // ============== Canal ==============

    function _init(Channel.Order order, string memory versao) internal pure returns (IIBCModule.MsgOnChanOpenInit memory m) {
        m.order = order;
        m.connectionHops = new string[](1);
        m.connectionHops[0] = "connection-0";
        m.portId = "detran";
        m.channelId = "channel-3";
        m.counterparty = ChannelCounterparty.Data("detran", "");
        m.version = versao;
    }

    function test_AbreCanalNaoOrdenado() public {
        vm.prank(HANDLER);
        (address modulo, string memory versao) = app.onChanOpenInit(_init(Channel.Order.ORDER_UNORDERED, ""));
        assertEq(modulo, address(app));
        assertEq(versao, "detran-anoncreds-1");
    }

    function test_RecusaCanalOrdenadoOuVersaoErrada() public {
        vm.startPrank(HANDLER);
        vm.expectRevert(DetranVerifier.OrdemInvalida.selector);
        app.onChanOpenInit(_init(Channel.Order.ORDER_ORDERED, ""));
        vm.expectRevert(abi.encodeWithSelector(DetranVerifier.VersaoInvalida.selector, "detran-1"));
        app.onChanOpenInit(_init(Channel.Order.ORDER_UNORDERED, "detran-1"));
        vm.stopPrank();
    }

    function test_TryExigeAMesmaVersao() public {
        IIBCModule.MsgOnChanOpenTry memory m;
        m.order = Channel.Order.ORDER_UNORDERED;
        m.counterpartyVersion = "detran-anoncreds-1";
        vm.prank(HANDLER);
        (, string memory versao) = app.onChanOpenTry(m);
        assertEq(versao, "detran-anoncreds-1");
    }

    function test_CanalNaoFecha() public {
        IIBCModule.MsgOnChanCloseInit memory m;
        vm.prank(HANDLER);
        vm.expectRevert(DetranVerifier.CanalNaoFecha.selector);
        app.onChanCloseInit(m);
    }
}
