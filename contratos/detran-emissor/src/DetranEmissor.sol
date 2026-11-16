// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
DetranEmissor: app IBC da porta emissao na indy_besu

Recebe o SolicitaEmissaoCRLV do cc_transferencia depois do pagamento. O
pagamento ja foi feito, entao a nova CRLV tem de sair: DIDs e CredDef da CRLV
foram conferidos na AuthN/Z e aqui nada e recusado por regra de negocio. So o
pacote com defeito volta recusado na hora: fora do formato, sem pedido, placa ou
CRLV anterior, ou pedido ja recebido (o reenvio so acontece depois de um
timeout, que prova que o pacote anterior nao chegou).

Aceito: guarda a solicitacao, emite EmissaoSolicitada e nao devolve ack (ack
adiado). O emissor do Detran, fora da chain e com as chaves da CredDef, escuta o
evento, revoga a CRLV anterior, emite a nova na carteira do comprador e chama
confirmarEmissao, que grava o ack (o unico ack de pedido aceito):

	{"ok":true,"motivo":"","pedidoID":"...","idCRLV":"...","hashCredDef":"0x..."}
*/
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IBCAppBase} from "yui-ibc-solidity/apps/commons/IBCAppBase.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {Channel} from "yui-ibc-solidity/proto/Channel.sol";
import {EmissaoJSON} from "./EmissaoJSON.sol";

contract DetranEmissor is IBCAppBase, Ownable {
    string public constant VERSAO = "detran-emissao-1";

    enum Situacao {
        NENHUMA,
        PENDENTE,
        CONFIRMADA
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

    // porta do cc_ibc que envia as solicitacoes (contraparte do canal)
    string public portaFabric;
    // conta do emissor do Detran, a unica que confirma; sem ela, as solicitacoes
    // ficam pendentes ate o dono definir o emissor
    address public emissor;

    // keccak256(pedidoID) -> solicitacao
    mapping(bytes32 => Solicitacao) private _solicitacoes;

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
    // pacote com defeito, recusado na chegada
    event PacoteRecusado(bytes32 indexed idPedido, string pedidoID, string motivo);

    error VersaoInvalida(string versao);
    error OrdemInvalida();
    error PortaInvalida(string porta);
    error CanalNaoFecha();
    error SoEmissor(address conta);
    error EmissaoNaoPendente(string pedidoID, Situacao situacao);
    error TextoInvalido(string texto);

    constructor(address ibcHandler_, string memory portaFabric_, address emissor_) Ownable(msg.sender) {
        ibcHandler = ibcHandler_;
        portaFabric = portaFabric_;
        emissor = emissor_;
        emit EmissorDefinido(emissor_);
    }

    modifier soEmissor() {
        if (msg.sender != emissor) revert SoEmissor(msg.sender);
        _;
    }

    function ibcAddress() public view override returns (address) {
        return ibcHandler;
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

    function _pendente(bytes32 id, string calldata pedidoID) private view returns (Solicitacao storage s) {
        s = _solicitacoes[id];
        if (s.situacao != Situacao.PENDENTE) revert EmissaoNaoPendente(pedidoID, s.situacao);
    }

    // ============== Validacoes ==============

    // "" se o pacote pode ser aceito, senao o defeito
    function _defeito(EmissaoJSON.Solicitacao memory s) private view returns (string memory) {
        if (bytes(s.pedidoID).length == 0 || bytes(s.placa).length == 0 || bytes(s.crlvAnterior).length == 0) {
            return "solicitacao sem pedido, placa ou CRLV anterior";
        }
        if (_solicitacoes[keccak256(bytes(s.pedidoID))].situacao != Situacao.NENHUMA) {
            return string.concat("pedido ", s.pedidoID, " ja recebido");
        }
        return "";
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

    // aceita (ack adiado, vazio) ou, so para pacote com defeito, recusa na hora;
    // nunca reverte, para o pacote ter sempre ack
    function onRecvPacket(Packet calldata packet, address)
        external
        override
        onlyIBC
        returns (bytes memory acknowledgement)
    {
        (bool lido, EmissaoJSON.Solicitacao memory s) = EmissaoJSON.decodificar(packet.data);
        if (!lido) return _resposta(false, "SolicitaEmissaoCRLV fora do formato", "", "", bytes32(0));

        bytes32 id = keccak256(bytes(s.pedidoID));
        string memory motivo = _defeito(s);
        if (bytes(motivo).length != 0) {
            emit PacoteRecusado(id, s.pedidoID, motivo);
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
