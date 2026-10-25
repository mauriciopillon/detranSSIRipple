// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
ConsultaPartesTeste: app IBC de teste no Besu que faz o papel do Indy

Recebe o ConsultaPartes do cc_transferencia e responde, no ack, uma
RespostaConsulta com o status de cada DID e VC pedidos, lido de um registro 
que o dono grava, no lugar dos registros do Indy. DID ou VC fora do registro
volta inativo. Quem decide se o pedido e aprovado e o cc_transferencia.

*/
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IBCAppBase} from "yui-ibc-solidity/apps/commons/IBCAppBase.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {Channel} from "yui-ibc-solidity/proto/Channel.sol";
import {ConsultaPartesJSON} from "./ConsultaPartesJSON.sol";

contract ConsultaPartesTeste is IBCAppBase, Ownable {
    string public constant VERSAO = "detran-1";

    bytes internal constant ACK_FORMATO_INVALIDO = bytes('{"erro":"ConsultaPartes fora do formato"}');

    struct RegistroDID {
        bool ativo;
        string hashDoc; 
    }

    struct RegistroVC {
        bool ativa;
        string emissor; // DID de quem emitiu
    }

    address public immutable ibcHandler;

    mapping(string => RegistroDID) public registroDID;
    mapping(string => RegistroVC) public registroVC;

    event ConsultaRespondida(string pedidoID, uint64 sequencia);
    // registro gravado; o front lista DIDs e VCs pelos logs (mappings nao enumeram)
    event DIDGravado(string did, bool ativo, string hashDoc);
    event VCGravada(string id, bool ativa, string emissor);

    error VersaoInvalida(string versao);
    error OrdemInvalida();
    error ValorComEscape(string valor);
    error CanalNaoFecha();

    constructor(address ibcHandler_) Ownable(msg.sender) {
        ibcHandler = ibcHandler_;
    }

    function ibcAddress() public view override returns (address) {
        return ibcHandler;
    }

    // ============== Registro (simula o Indy) ==============

    function setDID(string calldata did, bool ativo, string calldata hashDoc) external onlyOwner {
        _exigirSemEscape(did);
        _exigirSemEscape(hashDoc);
        registroDID[did] = RegistroDID(ativo, hashDoc);
        emit DIDGravado(did, ativo, hashDoc);
    }

    function setVC(string calldata id, bool ativa, string calldata emissor) external onlyOwner {
        _exigirSemEscape(id);
        _exigirSemEscape(emissor);
        registroVC[id] = RegistroVC(ativa, emissor);
        emit VCGravada(id, ativa, emissor);
    }

    // ============== IBC ==============

    function onChanOpenInit(IIBCModule.MsgOnChanOpenInit calldata msg_)
        external
        view
        override
        onlyIBC
        returns (address, string memory)
    {
        _exigirOrdem(msg_.order);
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
        _exigirOrdem(msg_.order);
        if (keccak256(bytes(msg_.counterpartyVersion)) != keccak256(bytes(VERSAO))) {
            revert VersaoInvalida(msg_.counterpartyVersion);
        }
        return (address(this), VERSAO);
    }

    function onChanCloseInit(IIBCModule.MsgOnChanCloseInit calldata) external view override onlyIBC {
        revert CanalNaoFecha();
    }

    // responde o ConsultaPartes com o status de cada DID e VC pedidos
    function onRecvPacket(Packet calldata packet, address)
        external
        override
        onlyIBC
        returns (bytes memory acknowledgement)
    {
        (bool ok, ConsultaPartesJSON.Consulta memory c) = ConsultaPartesJSON.decodificar(packet.data);
        if (!ok) {
            return ACK_FORMATO_INVALIDO;
        }
        emit ConsultaRespondida(c.pedidoID, packet.sequence);
        return resposta(c.dids, c.vcs);
    }

    // RespostaConsulta em JSON:
    // {"dids":[{"did","ativo","hashDoc"}],"vcs":[{"id","ativa","emissor"}],"erro":""}
    function resposta(string[] memory dids, string[] memory vcs) public view returns (bytes memory out) {
        out = '{"dids":[';
        for (uint256 k = 0; k < dids.length; k++) {
            RegistroDID storage r = registroDID[dids[k]];
            out = abi.encodePacked(
                out,
                k == 0 ? "" : ",",
                '{"did":"',
                dids[k],
                '","ativo":',
                r.ativo ? "true" : "false",
                ',"hashDoc":"',
                r.hashDoc,
                '"}'
            );
        }
        out = abi.encodePacked(out, '],"vcs":[');
        for (uint256 k = 0; k < vcs.length; k++) {
            RegistroVC storage r = registroVC[vcs[k]];
            out = abi.encodePacked(
                out,
                k == 0 ? "" : ",",
                '{"id":"',
                vcs[k],
                '","ativa":',
                r.ativa ? "true" : "false",
                ',"emissor":"',
                r.emissor,
                '"}'
            );
        }
        out = abi.encodePacked(out, '],"erro":""}');
    }

    function _exigirOrdem(Channel.Order order) private pure {
        if (order != Channel.Order.ORDER_UNORDERED) revert OrdemInvalida();
    }

    function _exigirSemEscape(string calldata valor) private pure {
        if (!ConsultaPartesJSON.semEscape(bytes(valor))) revert ValorComEscape(valor);
    }
}
