// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Protobuf do light client fabric-msp em Solidity: o mesmo schema
ibc.lightclients.fabricmsp.v1 da versão Go
(bcs/cosmos/app/lightclients/fabric-msp/proto/.../fabricmsp.proto).

O relayer monta o ClientState, o Header e as provas em Go e os entrega ao
IBCHandler do Besu como bytes protobuf. Este arquivo lê esses bytes e, quando
precisa devolver um ClientState (getClientState), grava-o de volta exatamente
como o Go gravaria, byte a byte, porque o IBCHandler compara hashes desses
bytes.

Duas diferenças em relação ao protobuf-solidity gerado:
  - campos opcionais (ponteiros no Go) têm uma flag has_*: ChaincodeInfo.proof,
    MSPHeader.proof e as três partes do Header. Sem ela não daria para saber se
    o campo veio ou não, e o encode sairia diferente do Go;
  - o encode é feito por concatenação (FabricProtoWire), mais simples de
    conferir. O decode confere os limites e o wire type de cada campo, já que
    os bytes vêm do relayer, que não é confiável.

Testado contra bytes gerados pelo Go (gen-sol-fixtures) em
test/FabricMSPClientState.t.sol.
*/
import {ProtoBufRuntime} from "yui-ibc-solidity/proto/ProtoBufRuntime.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";

library FabricProtoWire {
    error FabricProtoInvalidWireType(uint256 fieldId);
    error FabricProtoOutOfBounds();
    error FabricProtoUnsupportedWireType();

    // ------------------------------------------------------------------
    // decode
    // ------------------------------------------------------------------

    // readKey lê a chave de um campo (número do campo + wire type) e confere
    // que não passou do fim.
    function readKey(uint256 p, bytes memory bs, uint256 end)
        internal
        pure
        returns (uint256 fieldId, ProtoBufRuntime.WireType wt, uint256 next)
    {
        uint256 n;
        (fieldId, wt, n) = ProtoBufRuntime._decode_key(p, bs);
        next = p + n;
        if (next > end) revert FabricProtoOutOfBounds();
    }

    // expect reverte se o wire type do campo não for o esperado.
    function expect(ProtoBufRuntime.WireType got, ProtoBufRuntime.WireType want, uint256 fieldId) internal pure {
        if (got != want) revert FabricProtoInvalidWireType(fieldId);
    }

    // readVarint lê um varint e confere que não passou do fim.
    function readVarint(uint256 p, bytes memory bs, uint256 end) internal pure returns (uint256 v, uint256 next) {
        uint256 n;
        (v, n) = ProtoBufRuntime._decode_varint(p, bs);
        next = p + n;
        if (next > end) revert FabricProtoOutOfBounds();
    }

    // readBytes lê um campo de bytes (tamanho + dados) e confere que não passou
    // do fim.
    function readBytes(uint256 p, bytes memory bs, uint256 end) internal pure returns (bytes memory v, uint256 next) {
        uint256 n;
        (v, n) = ProtoBufRuntime._decode_bytes(p, bs);
        next = p + n;
        if (next > end) revert FabricProtoOutOfBounds();
    }

    // readString lê um campo de texto (igual ao readBytes).
    function readString(uint256 p, bytes memory bs, uint256 end) internal pure returns (string memory v, uint256 next) {
        bytes memory b;
        (b, next) = readBytes(p, bs, end);
        v = string(b);
    }

    // readEmbedded devolve o trecho [start, start+size) de uma sub-mensagem,
    // conferindo que ele cabe dentro da mensagem-pai.
    function readEmbedded(uint256 p, bytes memory bs, uint256 end)
        internal
        pure
        returns (uint256 start, uint256 size, uint256 next)
    {
        (size, start) = readVarint(p, bs, end);
        next = start + size;
        if (next > end) revert FabricProtoOutOfBounds();
    }

    // skip pula um campo desconhecido, usando o wire type para saber o tamanho.
    function skip(ProtoBufRuntime.WireType wt, uint256 p, bytes memory bs, uint256 end)
        internal
        pure
        returns (uint256 next)
    {
        if (wt == ProtoBufRuntime.WireType.Varint) {
            (, next) = readVarint(p, bs, end);
        } else if (wt == ProtoBufRuntime.WireType.LengthDelim) {
            (,, next) = readEmbedded(p, bs, end);
        } else if (wt == ProtoBufRuntime.WireType.Fixed64) {
            next = p + 8;
        } else if (wt == ProtoBufRuntime.WireType.Fixed32) {
            next = p + 4;
        } else {
            revert FabricProtoUnsupportedWireType();
        }
        if (next > end) revert FabricProtoOutOfBounds();
    }

    // count conta quantas vezes o campo fieldId aparece, para alocar o array de
    // um campo repeated antes de lê-lo (arrays em memória não têm push).
    function count(uint256 p, bytes memory bs, uint256 end, uint256 fieldId) internal pure returns (uint256 n) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        while (p < end) {
            (f, wt, p) = readKey(p, bs, end);
            if (f == fieldId) {
                n++;
            }
            p = skip(wt, p, bs, end);
        }
    }

    // ------------------------------------------------------------------
    // encode (mesmas regras do gogoproto: escalar zero/vazio é omitido)
    // ------------------------------------------------------------------

    // varint codifica um número como varint do protobuf.
    function varint(uint256 v) internal pure returns (bytes memory b) {
        b = new bytes(ProtoBufRuntime._sz_varint(v));
        ProtoBufRuntime._encode_varint(v, 32, b);
    }

    // key monta a chave de um campo: (número << 3) | wire type.
    function key(uint256 fieldId, ProtoBufRuntime.WireType wt) internal pure returns (bytes memory) {
        return varint((fieldId << 3) | uint256(wt));
    }

    // message grava uma sub-mensagem (chave + tamanho + conteúdo), sempre,
    // mesmo vazia: é o comportamento do gogoproto para campos nullable=false.
    function message(uint256 fieldId, bytes memory encoded) internal pure returns (bytes memory) {
        return abi.encodePacked(key(fieldId, ProtoBufRuntime.WireType.LengthDelim), varint(encoded.length), encoded);
    }

    // bytesField grava um campo de bytes; vazio é omitido.
    function bytesField(uint256 fieldId, bytes memory v) internal pure returns (bytes memory) {
        if (v.length == 0) {
            return "";
        }
        return message(fieldId, v);
    }

    // stringField grava um campo de texto; vazio é omitido.
    function stringField(uint256 fieldId, string memory v) internal pure returns (bytes memory) {
        return bytesField(fieldId, bytes(v));
    }

    // uintField grava um campo varint; zero é omitido.
    function uintField(uint256 fieldId, uint256 v) internal pure returns (bytes memory) {
        if (v == 0) {
            return "";
        }
        return abi.encodePacked(key(fieldId, ProtoBufRuntime.WireType.Varint), varint(v));
    }

    // int64Field grava um int64; negativo vira varint de 10 bytes (complemento
    // de dois), como no Go.
    function int64Field(uint256 fieldId, int64 v) internal pure returns (bytes memory) {
        return uintField(fieldId, uint64(v));
    }

    // boolField grava um bool; false é omitido.
    function boolField(uint256 fieldId, bool v) internal pure returns (bytes memory) {
        return uintField(fieldId, v ? 1 : 0);
    }

    // repeatedBytes grava um campo repeated bytes, inclusive os elementos
    // vazios.
    function repeatedBytes(uint256 fieldId, bytes[] memory vs) internal pure returns (bytes memory out) {
        for (uint256 i = 0; i < vs.length; i++) {
            // repeated bytes emite até elemento vazio (sem omissão)
            out = abi.encodePacked(out, message(fieldId, vs[i]));
        }
    }
}

// message Sequence { uint64 value = 1; int64 timestamp = 2; }
library Sequence {
    struct Data {
        uint64 value;
        int64 timestamp;
    }

    // decode lê os bytes protobuf de a Sequence (valor + timestamp).
    function decode(bytes memory bs) internal pure returns (Data memory) {
        return _decode(32, bs, 32 + bs.length);
    }

    // _decode lê os campos de a Sequence (valor + timestamp) no trecho [p,
    // end): campo desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                r.value = uint64(v);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                r.timestamp = int64(uint64(v));
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava a Sequence (valor + timestamp) em protobuf, com as regras do
    // gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(FabricProtoWire.uintField(1, r.value), FabricProtoWire.int64Field(2, r.timestamp));
    }
}

// message ChaincodeID { string path = 1; string name = 2; string version = 3; }
library ChaincodeID {
    struct Data {
        string path;
        string name;
        string version;
    }

    // _decode lê os campos de o ChaincodeID (path, nome e versão) no trecho [p,
    // end): campo desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1 || f == 2 || f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                string memory s;
                (s, p) = FabricProtoWire.readString(p, bs, end);
                if (f == 1) {
                    r.path = s;
                } else if (f == 2) {
                    r.name = s;
                } else {
                    r.version = s;
                }
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o ChaincodeID (path, nome e versão) em protobuf, com as
    // regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.stringField(1, r.path),
            FabricProtoWire.stringField(2, r.name),
            FabricProtoWire.stringField(3, r.version)
        );
    }
}

// message CommitmentProof {
//   bytes proposal = 1; uint32 ns_index = 2; uint32 write_set_index = 3;
//   repeated bytes identities = 4; repeated bytes signatures = 5;
// }
// É também o formato do `proof` que o prover Fabric devolve em
// ProveState (relayer/chains/fabric/chain.go, marshalCommitmentProof) -
// é o que o verifyMembership recebe.
library CommitmentProof {
    struct Data {
        bytes proposal;
        uint32 ns_index;
        uint32 write_set_index;
        bytes[] identities;
        bytes[] signatures;
    }

    // decode lê os bytes protobuf de a CommitmentProof (proposal, índices,
    // identidades e assinaturas).
    function decode(bytes memory bs) internal pure returns (Data memory) {
        return _decode(32, bs, 32 + bs.length);
    }

    // _decode lê os campos de a CommitmentProof (proposal, índices, identidades
    // e assinaturas) no trecho [p, end): campo desconhecido é pulado e wire
    // type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        r.identities = new bytes[](FabricProtoWire.count(p, bs, end, 4));
        r.signatures = new bytes[](FabricProtoWire.count(p, bs, end, 5));
        uint256 i4;
        uint256 i5;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.proposal, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 2 || f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                if (f == 2) {
                    r.ns_index = uint32(v);
                } else {
                    r.write_set_index = uint32(v);
                }
            } else if (f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.identities[i4++], p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 5) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.signatures[i5++], p) = FabricProtoWire.readBytes(p, bs, end);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava a CommitmentProof (proposal, índices, identidades e
    // assinaturas) em protobuf, com as regras do gogoproto (campo zero ou vazio
    // é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.bytesField(1, r.proposal),
            FabricProtoWire.uintField(2, r.ns_index),
            FabricProtoWire.uintField(3, r.write_set_index),
            FabricProtoWire.repeatedBytes(4, r.identities),
            FabricProtoWire.repeatedBytes(5, r.signatures)
        );
    }
}

// message MessageProof { repeated bytes identities = 1; repeated bytes signatures = 2; }
library MessageProof {
    struct Data {
        bytes[] identities;
        bytes[] signatures;
    }

    // _decode lê os campos de a MessageProof (identidades e assinaturas) no
    // trecho [p, end): campo desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        r.identities = new bytes[](FabricProtoWire.count(p, bs, end, 1));
        r.signatures = new bytes[](FabricProtoWire.count(p, bs, end, 2));
        uint256 i1;
        uint256 i2;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.identities[i1++], p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.signatures[i2++], p) = FabricProtoWire.readBytes(p, bs, end);
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava a MessageProof (identidades e assinaturas) em protobuf, com
    // as regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.repeatedBytes(1, r.identities), FabricProtoWire.repeatedBytes(2, r.signatures)
        );
    }
}

// message ChaincodeHeader {
//   Sequence sequence = 1 [nullable=false]; CommitmentProof proof = 2 [nullable=false];
// }
library ChaincodeHeader {
    struct Data {
        Sequence.Data sequence;
        CommitmentProof.Data proof;
    }

    // _decode lê os campos de o ChaincodeHeader (sequência + prova) no trecho
    // [p, end): campo desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1 || f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                if (f == 1) {
                    r.sequence = Sequence._decode(start, bs, next);
                } else {
                    r.proof = CommitmentProof._decode(start, bs, next);
                }
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o ChaincodeHeader (sequência + prova) em protobuf, com as
    // regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.message(1, Sequence.encode(r.sequence)),
            FabricProtoWire.message(2, CommitmentProof.encode(r.proof))
        );
    }
}

// message ChaincodeInfo {
//   string channel_id = 1; ChaincodeID chaincode_id = 2 [nullable=false];
//   bytes endorsement_policy = 3; bytes ibc_policy = 4; MessageProof proof = 5;
// }
library ChaincodeInfo {
    struct Data {
        string channel_id;
        ChaincodeID.Data chaincode_id;
        bytes endorsement_policy;
        bytes ibc_policy;
        bool has_proof;
        MessageProof.Data proof;
    }

    // _decode lê os campos de o ChaincodeInfo (channel, chaincode, políticas e
    // prova opcional) no trecho [p, end): campo desconhecido é pulado e wire
    // type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.channel_id, p) = FabricProtoWire.readString(p, bs, end);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                r.chaincode_id = ChaincodeID._decode(start, bs, next);
                p = next;
            } else if (f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.endorsement_policy, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.ibc_policy, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 5) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                r.proof = MessageProof._decode(start, bs, next);
                r.has_proof = true;
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o ChaincodeInfo (channel, chaincode, políticas e prova
    // opcional) em protobuf, com as regras do gogoproto (campo zero ou vazio é
    // omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.stringField(1, r.channel_id),
            FabricProtoWire.message(2, ChaincodeID.encode(r.chaincode_id)),
            FabricProtoWire.bytesField(3, r.endorsement_policy),
            FabricProtoWire.bytesField(4, r.ibc_policy),
            r.has_proof ? FabricProtoWire.message(5, MessageProof.encode(r.proof)) : bytes("")
        );
    }
}

// enum MSPHeaderType - mesmos valores numéricos do .proto.
enum MSPHeaderType {
    UNSPECIFIED,
    CREATE,
    UPDATE_POLICY,
    UPDATE_CONFIG,
    FREEZE
}

// message MSPHeader {
//   MSPHeaderType type = 1; string msp_id = 2; bytes config = 3;
//   bytes policy = 4; MessageProof proof = 5;
// }
library MSPHeader {
    error FabricProtoUnknownMSPHeaderType(uint256 value);

    struct Data {
        MSPHeaderType header_type; // `type` é palavra reservada em Solidity
        string msp_id;
        bytes config;
        bytes policy;
        bool has_proof;
        MessageProof.Data proof;
    }

    // _decode lê os campos de o MSPHeader (tipo, org, config, política e prova
    // opcional) no trecho [p, end): campo desconhecido é pulado e wire type
    // errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        uint256 v;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                // proto3 aceitaria valor desconhecido; aqui não existe
                // semântica pra ele, então recusa em vez de converter (a
                // conversão pra enum Solidity daria panic).
                if (v > uint256(type(MSPHeaderType).max)) revert FabricProtoUnknownMSPHeaderType(v);
                r.header_type = MSPHeaderType(v);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.msp_id, p) = FabricProtoWire.readString(p, bs, end);
            } else if (f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.config, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.policy, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 5) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                r.proof = MessageProof._decode(start, bs, next);
                r.has_proof = true;
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o MSPHeader (tipo, org, config, política e prova opcional)
    // em protobuf, com as regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.uintField(1, uint256(r.header_type)),
            FabricProtoWire.stringField(2, r.msp_id),
            FabricProtoWire.bytesField(3, r.config),
            FabricProtoWire.bytesField(4, r.policy),
            r.has_proof ? FabricProtoWire.message(5, MessageProof.encode(r.proof)) : bytes("")
        );
    }
}

// message MSPHeaders { repeated MSPHeader headers = 1 [nullable=false]; }
library MSPHeaders {
    struct Data {
        MSPHeader.Data[] headers;
    }

    // _decode lê os campos de a lista de MSPHeaders no trecho [p, end): campo
    // desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        r.headers = new MSPHeader.Data[](FabricProtoWire.count(p, bs, end, 1));
        uint256 i;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                r.headers[i++] = MSPHeader._decode(start, bs, next);
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava a lista de MSPHeaders em protobuf, com as regras do
    // gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory out) {
        for (uint256 i = 0; i < r.headers.length; i++) {
            out = abi.encodePacked(out, FabricProtoWire.message(1, MSPHeader.encode(r.headers[i])));
        }
    }
}

// message MSPInfo { string msp_id = 1; bytes config = 2; bytes policy = 3; bool freezed = 4; }
library MSPInfo {
    struct Data {
        string msp_id;
        bytes config;
        bytes policy;
        bool freezed;
    }

    // _decode lê os campos de o MSPInfo (org, MSPConfig, política e se está
    // congelada) no trecho [p, end): campo desconhecido é pulado e wire type
    // errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.msp_id, p) = FabricProtoWire.readString(p, bs, end);
            } else if (f == 2) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.config, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.policy, p) = FabricProtoWire.readBytes(p, bs, end);
            } else if (f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                r.freezed = v != 0;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o MSPInfo (org, MSPConfig, política e se está congelada) em
    // protobuf, com as regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.stringField(1, r.msp_id),
            FabricProtoWire.bytesField(2, r.config),
            FabricProtoWire.bytesField(3, r.policy),
            FabricProtoWire.boolField(4, r.freezed)
        );
    }
}

// message MSPInfos { repeated MSPInfo infos = 1 [nullable=false]; }
library MSPInfos {
    struct Data {
        MSPInfo.Data[] infos;
    }

    // _decode lê os campos de a lista de MSPInfos no trecho [p, end): campo
    // desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        r.infos = new MSPInfo.Data[](FabricProtoWire.count(p, bs, end, 1));
        uint256 i;
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                r.infos[i++] = MSPInfo._decode(start, bs, next);
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava a lista de MSPInfos em protobuf, com as regras do gogoproto
    // (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory out) {
        for (uint256 i = 0; i < r.infos.length; i++) {
            out = abi.encodePacked(out, FabricProtoWire.message(1, MSPInfo.encode(r.infos[i])));
        }
    }
}

// message Header {
//   ChaincodeHeader chaincode_header = 1; ChaincodeInfo chaincode_info = 2;
//   MSPHeaders msp_headers = 3;
// }  (os três nullable - ValidateBasic do Go exige pelo menos um)
library Header {
    struct Data {
        bool has_chaincode_header;
        ChaincodeHeader.Data chaincode_header;
        bool has_chaincode_info;
        ChaincodeInfo.Data chaincode_info;
        bool has_msp_headers;
        MSPHeaders.Data msp_headers;
    }

    // decode lê os bytes protobuf de o Header (as três partes opcionais, com
    // flags has_*).
    function decode(bytes memory bs) internal pure returns (Data memory) {
        return _decode(32, bs, 32 + bs.length);
    }

    // _decode lê os campos de o Header (as três partes opcionais, com flags
    // has_*) no trecho [p, end): campo desconhecido é pulado e wire type errado
    // reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1 || f == 2 || f == 3) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                if (f == 1) {
                    r.chaincode_header = ChaincodeHeader._decode(start, bs, next);
                    r.has_chaincode_header = true;
                } else if (f == 2) {
                    r.chaincode_info = ChaincodeInfo._decode(start, bs, next);
                    r.has_chaincode_info = true;
                } else {
                    r.msp_headers = MSPHeaders._decode(start, bs, next);
                    r.has_msp_headers = true;
                }
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o Header (as três partes opcionais, com flags has_*) em
    // protobuf, com as regras do gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            r.has_chaincode_header ? FabricProtoWire.message(1, ChaincodeHeader.encode(r.chaincode_header)) : bytes(""),
            r.has_chaincode_info ? FabricProtoWire.message(2, ChaincodeInfo.encode(r.chaincode_info)) : bytes(""),
            r.has_msp_headers ? FabricProtoWire.message(3, MSPHeaders.encode(r.msp_headers)) : bytes("")
        );
    }

    // height é o GetHeight do Go: só um ChaincodeHeader avança a altura; um
    // Header só com ChaincodeInfo ou MSPHeaders devolve altura zero.
    function height(Data memory r) internal pure returns (Height.Data memory) {
        if (!r.has_chaincode_header) {
            return Height.Data({revision_number: 0, revision_height: 0});
        }
        return Height.Data({revision_number: 0, revision_height: r.chaincode_header.sequence.value});
    }
}

// message ClientState {
//   string id = 1; ChaincodeHeader last_chaincode_header = 2 [nullable=false];
//   ChaincodeInfo last_chaincode_info = 3 [nullable=false];
//   MSPInfos last_msp_infos = 4 [nullable=false];
// }
library ClientState {
    struct Data {
        string id;
        ChaincodeHeader.Data last_chaincode_header;
        ChaincodeInfo.Data last_chaincode_info;
        MSPInfos.Data last_msp_infos;
    }

    // decode lê os bytes protobuf de o ClientState (id, ChaincodeHeader,
    // ChaincodeInfo e MSPInfos).
    function decode(bytes memory bs) internal pure returns (Data memory) {
        return _decode(32, bs, 32 + bs.length);
    }

    // _decode lê os campos de o ClientState (id, ChaincodeHeader, ChaincodeInfo
    // e MSPInfos) no trecho [p, end): campo desconhecido é pulado e wire type
    // errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 start;
        uint256 next;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (r.id, p) = FabricProtoWire.readString(p, bs, end);
            } else if (f == 2 || f == 3 || f == 4) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.LengthDelim, f);
                (start,, next) = FabricProtoWire.readEmbedded(p, bs, end);
                if (f == 2) {
                    r.last_chaincode_header = ChaincodeHeader._decode(start, bs, next);
                } else if (f == 3) {
                    r.last_chaincode_info = ChaincodeInfo._decode(start, bs, next);
                } else {
                    r.last_msp_infos = MSPInfos._decode(start, bs, next);
                }
                p = next;
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o ClientState (id, ChaincodeHeader, ChaincodeInfo e
    // MSPInfos) em protobuf, com as regras do gogoproto (campo zero ou vazio é
    // omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.stringField(1, r.id),
            FabricProtoWire.message(2, ChaincodeHeader.encode(r.last_chaincode_header)),
            FabricProtoWire.message(3, ChaincodeInfo.encode(r.last_chaincode_info)),
            FabricProtoWire.message(4, MSPInfos.encode(r.last_msp_infos))
        );
    }

    // latestHeight é o GetLatestHeight do Go: a sequência do cc_ibc faz o papel
    // de altura (revision_number sempre 0).
    function latestHeight(Data memory r) internal pure returns (Height.Data memory) {
        return Height.Data({revision_number: 0, revision_height: r.last_chaincode_header.sequence.value});
    }
}

// message ConsensusState { int64 timestamp = 1; }  (segundos Unix)
library ConsensusState {
    struct Data {
        int64 timestamp;
    }

    // decode lê os bytes protobuf de o ConsensusState (timestamp).
    function decode(bytes memory bs) internal pure returns (Data memory) {
        return _decode(32, bs, 32 + bs.length);
    }

    // _decode lê os campos de o ConsensusState (timestamp) no trecho [p, end):
    // campo desconhecido é pulado e wire type errado reverte.
    function _decode(uint256 p, bytes memory bs, uint256 end) internal pure returns (Data memory r) {
        uint256 f;
        ProtoBufRuntime.WireType wt;
        uint256 v;
        while (p < end) {
            (f, wt, p) = FabricProtoWire.readKey(p, bs, end);
            if (f == 1) {
                FabricProtoWire.expect(wt, ProtoBufRuntime.WireType.Varint, f);
                (v, p) = FabricProtoWire.readVarint(p, bs, end);
                r.timestamp = int64(uint64(v));
            } else {
                p = FabricProtoWire.skip(wt, p, bs, end);
            }
        }
    }

    // encode grava o ConsensusState (timestamp) em protobuf, com as regras do
    // gogoproto (campo zero ou vazio é omitido).
    function encode(Data memory r) internal pure returns (bytes memory) {
        return FabricProtoWire.int64Field(1, r.timestamp);
    }
}

// Type URLs exatos que chegam no Any (registrados por
// fabricmsp.RegisterInterfaces no Go).
library FabricMSPTypeURLs {
    string internal constant CLIENT_STATE = "/ibc.lightclients.fabricmsp.v1.ClientState";
    string internal constant CONSENSUS_STATE = "/ibc.lightclients.fabricmsp.v1.ConsensusState";
    string internal constant HEADER = "/ibc.lightclients.fabricmsp.v1.Header";
}
