// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
DetranEmissor: app IBC da porta emissao na indy_besu

Recebe o SolicitaEmissaoCRLV do cc_transferencia depois do pagamento e confere
nos registros do indy-besu:
  - os DIDs do vendedor e do comprador
  - a CredDef da CRLV pelo CredentialDefinitionRegistry 
  - que o pedido ainda nao foi recebido.

Aceita: guarda a solicitacao, emite EmissaoSolicitada e nao devolve ack (ack
adiado). O emissor do Detran, fora da chain e com as chaves da CredDef, escuta o
evento, revoga a CRLV anterior, emite a nova na carteira do comprador e chama
confirmarEmissao, que grava o ack:

	{"ok":true,"motivo":"","pedidoID":"...","idCRLV":"...","hashCredDef":"0x..."}
*/
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IBCAppBase} from "yui-ibc-solidity/apps/commons/IBCAppBase.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {Channel} from "yui-ibc-solidity/proto/Channel.sol";
import {CredentialDefinitionRecord} from "indy-besu/anoncreds/CredentialDefinitionTypes.sol";
import {UniversalDidResolverInterface} from "indy-besu/did/UniversalDidResolverInterface.sol";
import {DidMetadata} from "indy-besu/did/DidTypes.sol";
import {EmissaoJSON} from "./EmissaoJSON.sol";

// leitura do CredentialDefinitionRegistry (o resolve e view na implementacao)
interface CredDefRegistryLeitura {
    function resolveCredentialDefinition(bytes32 id) external view returns (CredentialDefinitionRecord memory);
}

contract DetranEmissor is IBCAppBase, Ownable {
    string public constant VERSAO = "detran-emissao-1";

    enum Situacao {
        NENHUMA,
        PENDENTE,
        CONFIRMADA,
        RECUSADA
    }

    // pacote aceito, aguardando o emissor; porta, canal e sequencia para gravar o ack
    struct Solicitacao {
        Situacao situacao;
        string porta;
        string canal;
        uint64 sequencia;
        bytes32 hashCredDef;
    }

    address public immutable ibcHandler;
    CredDefRegistryLeitura public immutable credDefRegistry;
    UniversalDidResolverInterface public immutable didResolver;

    // emissor exigido da CredDef da CRLV
    string public didDetran;
    // porta do cc_ibc que envia as solicitacoes (contraparte do canal)
    string public portaFabric;
    // conta do emissor do Detran, a unica que confirma ou recusa
    address public emissor;

    // keccak256(pedidoID) -> solicitacao
    mapping(bytes32 => Solicitacao) private _solicitacoes;

    event DidDetranDefinido(string did);
    event EmissorDefinido(address emissor);
    event EmissaoSolicitada(
        bytes32 indexed idPedido,
        string pedidoID,
        string placa,
        string didVendedor,
        string didComprador,
        string crlvAnterior,
        string credDefCRLV,
        uint64 sequencia
    );
    event EmissaoConfirmada(bytes32 indexed idPedido, string pedidoID, string idCRLV);
    event EmissaoRecusada(bytes32 indexed idPedido, string pedidoID, string motivo);

    error VersaoInvalida(string versao);
    error OrdemInvalida();
    error PortaInvalida(string porta);
    error CanalNaoFecha();
    error SoEmissor(address conta);
    error EmissaoNaoPendente(string pedidoID, Situacao situacao);
    error TextoInvalido(string texto);

    constructor(
        address ibcHandler_,
        address credDefRegistry_,
        address didResolver_,
        string memory didDetran_,
        string memory portaFabric_,
        address emissor_
    ) Ownable(msg.sender) {
        ibcHandler = ibcHandler_;
        credDefRegistry = CredDefRegistryLeitura(credDefRegistry_);
        didResolver = UniversalDidResolverInterface(didResolver_);
        didDetran = didDetran_;
        portaFabric = portaFabric_;
        emissor = emissor_;
        emit DidDetranDefinido(didDetran_);
        emit EmissorDefinido(emissor_);
    }

    modifier soEmissor() {
        if (msg.sender != emissor) revert SoEmissor(msg.sender);
        _;
    }

    function ibcAddress() public view override returns (address) {
        return ibcHandler;
    }

    function definirDidDetran(string calldata did) external onlyOwner {
        didDetran = did;
        emit DidDetranDefinido(did);
    }

    function definirEmissor(address conta) external onlyOwner {
        emissor = conta;
        emit EmissorDefinido(conta);
    }

    // situacao do pedido, para o emissor nao atender duas vezes
    function situacao(string calldata pedidoID) external view returns (Situacao) {
        return _solicitacoes[keccak256(bytes(pedidoID))].situacao;
    }

    // ============== Emissor do Detran ==============

    // grava o ack com a nova CRLV emitida ao comprador
    function confirmarEmissao(string calldata pedidoID, string calldata idCRLV) external soEmissor {
        if (bytes(idCRLV).length == 0 || !EmissaoJSON.semEscape(idCRLV)) revert TextoInvalido(idCRLV);
        bytes32 id = keccak256(bytes(pedidoID));
        Solicitacao storage s = _pendente(id, pedidoID);
        s.situacao = Situacao.CONFIRMADA;
        emit EmissaoConfirmada(id, pedidoID, idCRLV);
        IIBCHandler(ibcHandler)
            .writeAcknowledgement(s.porta, s.canal, s.sequencia, _resposta(true, "", pedidoID, idCRLV, s.hashCredDef));
    }

    // grava o ack de recusa (falha na revogacao ou na emissao)
    function recusarEmissao(string calldata pedidoID, string calldata motivo) external soEmissor {
        if (bytes(motivo).length == 0 || !EmissaoJSON.semEscape(motivo)) revert TextoInvalido(motivo);
        bytes32 id = keccak256(bytes(pedidoID));
        Solicitacao storage s = _pendente(id, pedidoID);
        s.situacao = Situacao.RECUSADA;
        emit EmissaoRecusada(id, pedidoID, motivo);
        IIBCHandler(ibcHandler)
            .writeAcknowledgement(s.porta, s.canal, s.sequencia, _resposta(false, motivo, pedidoID, "", bytes32(0)));
    }

    function _pendente(bytes32 id, string calldata pedidoID) private view returns (Solicitacao storage s) {
        s = _solicitacoes[id];
        if (s.situacao != Situacao.PENDENTE) revert EmissaoNaoPendente(pedidoID, s.situacao);
    }

    // ============== Validacoes ==============

    // "" se a solicitacao pode ser atendida, senao o motivo
    function _avaliar(EmissaoJSON.Solicitacao memory s) private view returns (string memory motivo) {
        if (_solicitacoes[keccak256(bytes(s.pedidoID))].situacao != Situacao.NENHUMA) {
            return string.concat("pedido ", s.pedidoID, " ja recebido");
        }
        if (bytes(s.pedidoID).length == 0 || bytes(s.placa).length == 0 || bytes(s.crlvAnterior).length == 0) {
            return "solicitacao sem pedido, placa ou CRLV anterior";
        }
        if (bytes(didDetran).length == 0) return "DID do Detran nao configurado";
        if (emissor == address(0)) return "emissor do Detran nao configurado";

        motivo = _conferirDID(s.didVendedor);
        if (bytes(motivo).length != 0) return motivo;
        motivo = _conferirDID(s.didComprador);
        if (bytes(motivo).length != 0) return motivo;
        return _conferirCredDef(s.credDefCRLV);
    }

    // "" se o DID esta ativo, senao o motivo
    function _conferirDID(string memory did) private view returns (string memory) {
        try didResolver.resolveMetadata(did) returns (DidMetadata memory m) {
            if (m.deactivated) return string.concat("DID desativado: ", did);
            if (m.owner == address(0)) return string.concat("DID sem dono: ", did);
            return "";
        } catch {
            return string.concat("DID invalido: ", did);
        }
    }

    // "" se a CredDef existe e e do Detran, senao o motivo
    function _conferirCredDef(string memory id) private view returns (string memory) {
        try credDefRegistry.resolveCredentialDefinition(keccak256(bytes(id))) returns (
            CredentialDefinitionRecord memory r
        ) {
            (bool ok, string memory emissorCredDef) = EmissaoJSON.issuerId(r.credDef);
            if (!ok) return string.concat("CredDef sem issuerId: ", id);
            if (keccak256(bytes(emissorCredDef)) != keccak256(bytes(didDetran))) {
                return string.concat("CredDef ", id, " emitida por ", emissorCredDef, ", nao pelo Detran");
            }
            return "";
        } catch {
            return string.concat("CredDef desconhecida: ", id);
        }
    }

    // {"ok":true,"motivo":"","pedidoID":"...","idCRLV":"...","hashCredDef":"0x..."}
    function _resposta(bool ok, string memory motivo, string memory pedidoID, string memory idCRLV, bytes32 hash)
        private
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            '{"ok":',
            ok ? "true" : "false",
            ',"motivo":"',
            motivo,
            '","pedidoID":"',
            pedidoID,
            '","idCRLV":"',
            idCRLV,
            '","hashCredDef":"',
            hash == bytes32(0) ? "" : Strings.toHexString(uint256(hash), 32),
            '"}'
        );
    }

    // ============== IBC ==============

    function onChanOpenInit(IIBCModule.MsgOnChanOpenInit calldata msg_)
        external
        view
        override
        onlyIBC
        returns (address, string memory)
    {
        _exigirCanal(msg_.order, msg_.counterparty.port_id);
        if (bytes(msg_.version).length != 0 && keccak256(bytes(msg_.version)) != keccak256(bytes(VERSAO))) {
            revert VersaoInvalida(msg_.version);
        }
        return (address(this), VERSAO);
    }

    function onChanOpenTry(IIBCModule.MsgOnChanOpenTry calldata msg_)
        external
        view
        override
        onlyIBC
        returns (address, string memory)
    {
        _exigirCanal(msg_.order, msg_.counterparty.port_id);
        if (keccak256(bytes(msg_.counterpartyVersion)) != keccak256(bytes(VERSAO))) {
            revert VersaoInvalida(msg_.counterpartyVersion);
        }
        return (address(this), VERSAO);
    }

    function onChanCloseInit(IIBCModule.MsgOnChanCloseInit calldata) external view override onlyIBC {
        revert CanalNaoFecha();
    }

    // aceita (ack adiado, vazio) ou recusa na hora; nunca reverte, para o pacote
    // ter sempre ack
    function onRecvPacket(Packet calldata packet, address)
        external
        override
        onlyIBC
        returns (bytes memory acknowledgement)
    {
        (bool lido, EmissaoJSON.Solicitacao memory s) = EmissaoJSON.decodificar(packet.data);
        if (!lido) return _resposta(false, "SolicitaEmissaoCRLV fora do formato", "", "", bytes32(0));

        bytes32 id = keccak256(bytes(s.pedidoID));
        string memory motivo = _avaliar(s);
        if (bytes(motivo).length != 0) {
            emit EmissaoRecusada(id, s.pedidoID, motivo);
            return _resposta(false, motivo, s.pedidoID, "", bytes32(0));
        }

        _solicitacoes[id] = Solicitacao(
            Situacao.PENDENTE,
            packet.destinationPort,
            packet.destinationChannel,
            packet.sequence,
            keccak256(bytes(s.credDefCRLV))
        );
        emit EmissaoSolicitada(
            id, s.pedidoID, s.placa, s.didVendedor, s.didComprador, s.crlvAnterior, s.credDefCRLV, packet.sequence
        );
        return "";
    }

    function _exigirCanal(Channel.Order order, string calldata portaContraparte) private view {
        if (order != Channel.Order.ORDER_UNORDERED) revert OrdemInvalida();
        if (keccak256(bytes(portaContraparte)) != keccak256(bytes(portaFabric))) {
            revert PortaInvalida(portaContraparte);
        }
    }
}
