// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
DetranVerifier: app IBC da porta detran na indy_besu

Recebe o ConsultaPartes (formato ANONCREDS) do cc_transferencia e confere nos
registros do indy-besu:
  - cada DID pelo UniversalDidResolver (DID valido, nao desativado, com dono);
  - cada CredDef pelo CredentialDefinitionRegistry (gravada, emitida pelo DID
    do Detran), pela chave keccak256(id).

Responde no ack {"ok":bool,"motivo":"...","hashes":["0x...",...]}, com os
hashes das CredDefs na ordem pedida (vazio se recusado). A prova AnonCreds e a
revogacao de cada credencial ficam com o servico do Detran: o registro de
revogacao so guarda as entradas em eventos, que um contrato nao le.
*/
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IBCAppBase} from "yui-ibc-solidity/apps/commons/IBCAppBase.sol";
import {Packet} from "yui-ibc-solidity/core/04-channel/IIBCChannel.sol";
import {IIBCModule} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {Channel} from "yui-ibc-solidity/proto/Channel.sol";
import {CredentialDefinitionRecord} from "indy-besu/anoncreds/CredentialDefinitionTypes.sol";
import {UniversalDidResolverInterface} from "indy-besu/did/UniversalDidResolverInterface.sol";
import {DidMetadata} from "indy-besu/did/DidTypes.sol";
import {ConsultaCredenciaisJSON} from "./ConsultaCredenciaisJSON.sol";

// leitura do CredentialDefinitionRegistry (o resolve e view na implementacao)
interface CredDefRegistryLeitura {
    function resolveCredentialDefinition(bytes32 id) external view returns (CredentialDefinitionRecord memory);
}

contract DetranVerifier is IBCAppBase, Ownable {
    string public constant VERSAO = "detran-anoncreds-1";
    string public constant FORMATO = "ANONCREDS";

    address public immutable ibcHandler;
    CredDefRegistryLeitura public immutable credDefRegistry;
    UniversalDidResolverInterface public immutable didResolver;

    // emissor exigido de todas as CredDefs
    string public didDetran;

    event DidDetranDefinido(string did);
    event ConsultaRespondida(string pedidoID, uint64 sequencia, bool ok, string motivo);

    error VersaoInvalida(string versao);
    error OrdemInvalida();
    error CanalNaoFecha();

    constructor(address ibcHandler_, address credDefRegistry_, address didResolver_, string memory didDetran_)
        Ownable(msg.sender)
    {
        ibcHandler = ibcHandler_;
        credDefRegistry = CredDefRegistryLeitura(credDefRegistry_);
        didResolver = UniversalDidResolverInterface(didResolver_);
        didDetran = didDetran_;
        emit DidDetranDefinido(didDetran_);
    }

    function ibcAddress() public view override returns (address) {
        return ibcHandler;
    }

    function definirDidDetran(string calldata did) external onlyOwner {
        didDetran = did;
        emit DidDetranDefinido(did);
    }

    // ============== Consulta ==============

    // mesma resposta do onRecvPacket, para conferir a rede sem IBC (cast call)
    function consultar(bytes calldata dados) external view returns (bytes memory) {
        (,, bool ok, string memory motivo, bytes32[] memory hashes) = _avaliar(dados);
        return _resposta(ok, motivo, hashes);
    }

    function _avaliar(bytes memory dados)
        private
        view
        returns (bool formatoOk, string memory pedidoID, bool ok, string memory motivo, bytes32[] memory hashes)
    {
        (bool lido, ConsultaCredenciaisJSON.Consulta memory c) = ConsultaCredenciaisJSON.decodificar(dados);
        if (!lido) return (false, "", false, "ConsultaPartes fora do formato", hashes);
        pedidoID = c.pedidoID;
        formatoOk = true;
        if (keccak256(bytes(c.formato)) != keccak256(bytes(FORMATO))) {
            return (true, pedidoID, false, string.concat("formato ", c.formato, " nao suportado"), hashes);
        }
        if (bytes(didDetran).length == 0) return (true, pedidoID, false, "DID do Detran nao configurado", hashes);
        if (c.dids.length == 0) return (true, pedidoID, false, "consulta sem DIDs", hashes);
        if (c.credDefs.length == 0) return (true, pedidoID, false, "consulta sem CredDefs", hashes);

        motivo = _conferirDID(didDetran);
        if (bytes(motivo).length != 0) return (true, pedidoID, false, string.concat("Detran: ", motivo), hashes);
        for (uint256 k = 0; k < c.dids.length; k++) {
            motivo = _conferirDID(c.dids[k]);
            if (bytes(motivo).length != 0) return (true, pedidoID, false, motivo, new bytes32[](0));
        }

        hashes = new bytes32[](c.credDefs.length);
        for (uint256 k = 0; k < c.credDefs.length; k++) {
            (hashes[k], motivo) = _conferirCredDef(c.credDefs[k]);
            if (bytes(motivo).length != 0) return (true, pedidoID, false, motivo, new bytes32[](0));
        }
        return (true, pedidoID, true, "", hashes);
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

    // hash da CredDef (chave no registro) e "" se for do Detran, senao o motivo
    function _conferirCredDef(string memory id) private view returns (bytes32 hash, string memory) {
        hash = keccak256(bytes(id));
        try credDefRegistry.resolveCredentialDefinition(hash) returns (CredentialDefinitionRecord memory r) {
            (bool ok, string memory emissor) = ConsultaCredenciaisJSON.issuerId(r.credDef);
            if (!ok) return (hash, string.concat("CredDef sem issuerId: ", id));
            if (keccak256(bytes(emissor)) != keccak256(bytes(didDetran))) {
                return (hash, string.concat("CredDef ", id, " emitida por ", emissor, ", nao pelo Detran"));
            }
            return (hash, "");
        } catch {
            return (hash, string.concat("CredDef desconhecida: ", id));
        }
    }

    // {"ok":true,"motivo":"","hashes":["0x...",...]}
    function _resposta(bool ok, string memory motivo, bytes32[] memory hashes)
        private
        pure
        returns (bytes memory out)
    {
        out = abi.encodePacked('{"ok":', ok ? "true" : "false", ',"motivo":"', motivo, '","hashes":[');
        for (uint256 k = 0; k < hashes.length; k++) {
            out = abi.encodePacked(
                out, k == 0 ? "" : ",", '"', Strings.toHexString(uint256(hashes[k]), 32), '"'
            );
        }
        out = abi.encodePacked(out, "]}");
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

    // responde o ConsultaPartes; nunca reverte, para o pacote ter sempre ack
    function onRecvPacket(Packet calldata packet, address)
        external
        override
        onlyIBC
        returns (bytes memory acknowledgement)
    {
        (bool formatoOk, string memory pedidoID, bool ok, string memory motivo, bytes32[] memory hashes) =
            _avaliar(packet.data);
        if (formatoOk) emit ConsultaRespondida(pedidoID, packet.sequence, ok, motivo);
        return _resposta(ok, motivo, hashes);
    }

    function _exigirOrdem(Channel.Order order) private pure {
        if (order != Channel.Order.ORDER_UNORDERED) revert OrdemInvalida();
    }
}
