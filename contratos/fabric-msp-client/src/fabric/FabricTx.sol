// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Leitura do write-set de uma transação endossada do Fabric.

O ProposalResponsePayload (o que os peers assinam) contém a ChaincodeAction,
que contém o read-write set da transação. writeAt navega por essas mensagens
protobuf e devolve o chaincode que executou e uma escrita específica (chave e
valor), apontada pelos índices da CommitmentProof.
*/
import {ProtoBufRuntime} from "yui-ibc-solidity/proto/ProtoBufRuntime.sol";
import {FabricProtoWire} from "../proto/FabricMSPClientState.sol";

library FabricTx {
    error FabricTxNsIndexOutOfRange(uint256 index, uint256 length);
    error FabricTxWriteIndexOutOfRange(uint256 index, uint256 length);

    struct ChaincodeID {
        bytes path;
        bytes name;
        bytes version;
    }

    // writeAt devolve o chaincode_id da transação e a escrita writes[wsIndex]
    // do namespace ns_rwset[nsIndex]. Índice fora do intervalo reverte.
    function writeAt(bytes memory proposal, uint256 nsIndex, uint256 wsIndex)
        internal
        pure
        returns (ChaincodeID memory ccID, bytes memory key, bytes memory value)
    {
        bytes memory extension = _field(proposal, 2);
        bytes memory results = _field(extension, 1);
        ccID = _chaincodeID(extension);

        uint256 end = 32 + results.length;
        uint256 nsCount = FabricProtoWire.count(32, results, end, 2);
        if (nsIndex >= nsCount) revert FabricTxNsIndexOutOfRange(nsIndex, nsCount);
        bytes memory rwset = _field(_nth(results, 2, nsIndex), 2);

        end = 32 + rwset.length;
        uint256 wCount = FabricProtoWire.count(32, rwset, end, 3);
        if (wsIndex >= wCount) revert FabricTxWriteIndexOutOfRange(wsIndex, wCount);
        bytes memory w = _nth(rwset, 3, wsIndex);
        key = _field(w, 1);
        value = _field(w, 3);
    }

    // _chaincodeID lê o chaincode_id da ChaincodeAction; ausente vira um id
    // vazio, como no Go.
    function _chaincodeID(bytes memory extension) private pure returns (ChaincodeID memory id) {
        bytes memory b = _field(extension, 4);
        id.path = _field(b, 1);
        id.name = _field(b, 2);
        id.version = _field(b, 3);
    }

    // _field devolve o último valor de um campo de bytes (regra do proto3 para
    // campo único); vazio se não existir.
    function _field(bytes memory bs, uint256 fieldId) private pure returns (bytes memory v) {
        uint256 end = 32 + bs.length;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == fieldId) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (v, p) = FabricProtoWire.readBytes(p, bs, end);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // _nth devolve a n-ésima ocorrência (a partir de 0) de um campo repeated.
    function _nth(bytes memory bs, uint256 fieldId, uint256 n) private pure returns (bytes memory v) {
        uint256 end = 32 + bs.length;
        uint256 p = 32;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 i;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == fieldId) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                if (i == n) {
                    (v,) = FabricProtoWire.readBytes(p, bs, end);
                    return v;
                }
                i++;
            }
            p = FabricProtoWire.skip(wt, p, bs, end);
        }
    }
}
