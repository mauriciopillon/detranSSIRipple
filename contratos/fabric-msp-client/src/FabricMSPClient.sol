// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
FabricMSPClient: o light client fabric-msp em Solidity, que deixa o Besu
verificar o Fabric. Implementa o ILightClient do yui-ibc-solidity e é
registrado no IBCHandler como "fabric-msp". Espelha o client Go
(bcs/cosmos/app/lightclients/fabric-msp): mesmas regras e mesmos bytes.

O que guarda por clientId:
  - o ClientState em 4 partes (id, ChaincodeHeader, ChaincodeInfo e
    MSPInfos), cada uma já em protobuf. Assim um update só reescreve a parte
    que mudou, e o getClientState só concatena as partes;
  - a última sequência (a "altura") e, por altura, o timestamp e quando ela
    foi aceita (para o delay period);
  - o hash dos MSPConfigs em uso, que indexa um cache de identidades de
    peers ja validadas (cadeia ate a CA e OUs). O cache e preenchido no
    updateClient e deixa cada pacote conferir so assinaturas, politica e
    escrita, sem reler o MSPConfig nem o certificado.
A verificação criptográfica fica no FabricEndorsementVerifier, chamado por
CALL.

Detalhe importante: o IBCHandler grava keccak(ClientState) na criação e
depois o hash do que getClientState devolve. Por isso o initializeClient
exige que o ClientState recebido já esteja na forma exata que o Go produz.
*/
import {ILightClient} from "yui-ibc-solidity/core/02-client/ILightClient.sol";
import {ILightClientErrors} from "yui-ibc-solidity/core/02-client/ILightClientErrors.sol";
import {IBCHeight} from "yui-ibc-solidity/core/02-client/IBCHeight.sol";
import {Height} from "yui-ibc-solidity/proto/Client.sol";
import {GoogleProtobufAny as Any} from "yui-ibc-solidity/proto/GoogleProtobufAny.sol";

import {
    ClientState,
    ConsensusState,
    Header,
    Sequence,
    ChaincodeInfo,
    CommitmentProof,
    MSPHeader,
    MSPHeaderType,
    MSPInfo,
    MSPInfos,
    ChaincodeHeader,
    FabricMSPTypeURLs,
    FabricProtoWire
} from "./proto/FabricMSPClientState.sol";
import {FabricEndorsementVerifier} from "./FabricEndorsementVerifier.sol";

contract FabricMSPClient is ILightClient, ILightClientErrors {
    using IBCHeight for Height.Data;

    bytes32 internal constant CLIENT_STATE_TYPE_URL_HASH = keccak256(bytes(FabricMSPTypeURLs.CLIENT_STATE));
    bytes32 internal constant CONSENSUS_STATE_TYPE_URL_HASH = keccak256(bytes(FabricMSPTypeURLs.CONSENSUS_STATE));
    bytes32 internal constant HEADER_TYPE_URL_HASH = keccak256(bytes(FabricMSPTypeURLs.HEADER));

    // header_verify.go: chave fixa onde o cc_ibc commita o Sequence
    bytes internal constant SEQUENCE_COMMITMENT_KEY = "fabric-msp/sequence";
    // membership.go: valor-sentinela da não-pertinência
    bytes internal constant NON_MEMBERSHIP_SENTINEL = hex"00";
    // membership.go (fabricStoreKeyIBC/fabricLedgerKey): prefixo do store
    // "ibc" no WorldState do cc_ibc, antes do hex-encoding
    bytes internal constant FABRIC_STORE_PREFIX = "s/k:ibc/";

    error FabricMSPClientInvalidClientState(); // ClientState.Validate
    error FabricMSPClientNonCanonicalClientState(); // bytes de entrada != remontagem
    error FabricMSPClientInvalidConsensusState(); // ConsensusState.ValidateBasic
    error FabricMSPClientEmptyHeader(); // Header.ValidateBasic
    error FabricMSPClientSequenceNotIncreasing(uint64 current, uint64 next);
    error FabricMSPClientSequenceCommitmentMismatch();
    error FabricMSPClientMissingProof();
    error FabricMSPClientMSPAlreadyExists();
    error FabricMSPClientMSPNotFound();
    error FabricMSPClientMSPFreezed();
    error FabricMSPClientUnknownMSPHeaderType();
    error FabricMSPClientMSPInfoWithoutConfig();

    address public immutable ibcHandler;
    FabricEndorsementVerifier public immutable verifier;

    struct ConsensusMeta {
        int64 timestamp; // ConsensusState.timestamp (segundos Unix)
        uint64 processedTime; // store.go: setConsensusMetadata
        uint64 processedHeight;
    }

    // ClientState serializado, por campo (conteúdo de cada sub-mensagem)
    struct StoredClientState {
        bytes id; // campo 1
        bytes chaincodeHeader; // campo 2
        bytes chaincodeInfo; // campo 3
        bytes mspInfos; // campo 4
    }

    mapping(string => StoredClientState) internal clientStates;
    mapping(string => uint64) internal latestSequences; // last_chaincode_header.sequence.value (0 = client não existe)
    mapping(string => mapping(uint128 => ConsensusMeta)) internal consensusStates;
    // hash dos MSPConfigs em uso (_configsHash), 0 = sem cache
    mapping(string => bytes32) internal mspConfigsHashes;
    // identidades ja validadas, por keccak(hash dos MSPConfigs, keccak(identidade))
    mapping(bytes32 => FabricEndorsementVerifier.CachedIdentity) internal identityCache;

    // onlyIBC: só o IBCHandler pode chamar as funções que criam o client.
    modifier onlyIBC() {
        if (msg.sender != ibcHandler) revert LightClientInvalidCaller(msg.sender);
        _;
    }

    // constructor guarda o IBCHandler e o FabricEndorsementVerifier.
    constructor(address ibcHandler_, FabricEndorsementVerifier verifier_) {
        ibcHandler = ibcHandler_;
        verifier = verifier_;
    }

    // ------------------------------------------------------------------
    // Criação (client_state.go: Validate + Initialize)
    // ------------------------------------------------------------------

    // initializeClient é o createClient: decodifica e valida o ClientState e o
    // ConsensusState (como o Validate do Go), guarda as 4 partes e confere que,
    // remontadas, dão exatamente os bytes recebidos.
    function initializeClient(
        string calldata clientId,
        bytes calldata protoClientState,
        bytes calldata protoConsensusState
    ) external override onlyIBC returns (Height.Data memory height) {
        bytes memory csBytes = _unpack(protoClientState, CLIENT_STATE_TYPE_URL_HASH);
        ClientState.Data memory cs = ClientState.decode(csBytes);
        ConsensusState.Data memory cons =
            ConsensusState.decode(_unpack(protoConsensusState, CONSENSUS_STATE_TYPE_URL_HASH));

        height = ClientState.latestHeight(cs);
        if (
            bytes(cs.id).length == 0 || bytes(cs.last_chaincode_info.channel_id).length == 0
                || height.revision_height == 0
        ) {
            revert FabricMSPClientInvalidClientState();
        }
        if (cons.timestamp == 0) revert FabricMSPClientInvalidConsensusState();

        StoredClientState storage st = clientStates[clientId];
        st.id = bytes(cs.id);
        st.chaincodeHeader = ChaincodeHeader.encode(cs.last_chaincode_header);
        st.chaincodeInfo = ChaincodeInfo.encode(cs.last_chaincode_info);
        st.mspInfos = MSPInfos.encode(cs.last_msp_infos);
        mspConfigsHashes[clientId] = _configsHash(cs.last_msp_infos);
        // o IBCHandler grava keccak(protoClientState) na criação e
        // keccak(getClientState) nas atualizações: os dois só coincidem se
        // a entrada já estiver na forma canônica do gogoproto
        if (keccak256(_assemble(st)) != keccak256(csBytes)) revert FabricMSPClientNonCanonicalClientState();
        latestSequences[clientId] = height.revision_height;
        // Initialize do Go grava só o ConsensusState, sem metadado de atraso
        consensusStates[clientId][height.toUint128()].timestamp = cons.timestamp;
    }

    // ------------------------------------------------------------------
    // Atualização (update.go: VerifyClientMessage + UpdateState)
    // ------------------------------------------------------------------

    // routeUpdateClient abre o Any do Header e diz ao IBCHandler para chamar
    // updateClient com ele.
    function routeUpdateClient(string calldata clientId, bytes calldata protoClientMessage)
        external
        pure
        override
        returns (bytes4, bytes memory)
    {
        return (this.updateClient.selector, abi.encode(clientId, _unpack(protoClientMessage, HEADER_TYPE_URL_HASH)));
    }

    // updateClient é o VerifyClientMessage + UpdateState do Go: verifica todas
    // as partes do Header contra o estado atual e só então aplica. É público
    // como o updateClient dos outros clients (ADR-001 do yui-ibc-solidity): a
    // segurança vem da verificação, e não de quem chama.
    function updateClient(string calldata clientId, bytes calldata protoHeader)
        external
        returns (Height.Data[] memory heights)
    {
        uint64 current = latestSequences[clientId];
        if (current == 0) revert LightClientClientStateNotFound(clientId);
        StoredClientState storage st = clientStates[clientId];
        ChaincodeInfo.Data memory ccInfo = _chaincodeInfo(st);

        Header.Data memory header = Header.decode(protoHeader);
        if (!header.has_chaincode_header && !header.has_chaincode_info && !header.has_msp_headers) {
            revert FabricMSPClientEmptyHeader();
        }

        // VerifyClientMessage: tudo contra o estado ATUAL, antes de aplicar
        // qualquer parte do header - igual ao Go.
        if (header.has_chaincode_header) {
            uint64 next = header.chaincode_header.sequence.value;
            if (current >= next) revert FabricMSPClientSequenceNotIncreasing(current, next);
            bool ok = _verifyCommitment(
                clientId,
                st,
                ccInfo,
                header.chaincode_header.proof,
                SEQUENCE_COMMITMENT_KEY,
                Sequence.encode(header.chaincode_header.sequence)
            );
            if (!ok) revert FabricMSPClientSequenceCommitmentMismatch();
        }
        // so ChaincodeInfo e MSPHeaders precisam ler as MSPInfos aqui
        MSPInfos.Data memory mspInfos;
        if (header.has_chaincode_info || header.has_msp_headers) {
            mspInfos = _mspInfos(st);
            bytes[] memory configs = _mspConfigs(mspInfos);
            if (header.has_chaincode_info) {
                ChaincodeInfo.Data memory info = header.chaincode_info;
                if (!info.has_proof) revert FabricMSPClientMissingProof();
                verifier.verifyEndorsedMessage(
                    configs, ccInfo.ibc_policy, info.proof.identities, info.proof.signatures, _signBytes(info)
                );
            }
            if (header.has_msp_headers) {
                for (uint256 i = 0; i < header.msp_headers.headers.length; i++) {
                    _verifyMSPHeader(ccInfo, mspInfos, configs, header.msp_headers.headers[i]);
                }
            }
        }

        // UpdateState: só reescreve as partes que mudaram
        if (header.has_chaincode_info) {
            st.chaincodeInfo = ChaincodeInfo.encode(header.chaincode_info);
        }
        if (header.has_msp_headers) {
            MSPInfos.Data memory updated = _applyMSPHeaders(mspInfos, header.msp_headers.headers);
            st.mspInfos = MSPInfos.encode(updated);
            // MSPConfig novo, org nova ou congelada: o cache antigo deixa de valer
            mspConfigsHashes[clientId] = _configsHash(updated);
        }
        heights = new Height.Data[](1);
        if (!header.has_chaincode_header) {
            heights[0] = Height.Data({revision_number: 0, revision_height: current});
            return heights;
        }
        st.chaincodeHeader = ChaincodeHeader.encode(header.chaincode_header);
        Height.Data memory newHeight = Header.height(header);
        latestSequences[clientId] = newHeight.revision_height;
        _setConsensusState(clientId, newHeight, header.chaincode_header.sequence.timestamp);
        heights[0] = newHeight;
        _cacheIdentities(clientId, st, header.chaincode_header.proof);
    }

    // _cacheIdentities guarda no cache as identidades que assinaram a prova
    // do header e ainda nao estao nele, validadas contra os MSPConfigs ja
    // atualizados. O verifier valida cada uma por completo e as invalidas nao
    // entram. Se a validacao reverter (ex.: MSPConfig fora do recorte), o
    // update segue sem cache e as verificacoes usam o caminho completo.
    function _cacheIdentities(string calldata clientId, StoredClientState storage st, CommitmentProof.Data memory proof)
        internal
    {
        bytes32 h = mspConfigsHashes[clientId];
        uint256 n = proof.signatures.length;
        if (h == 0 || proof.identities.length < n) return;
        bytes[] memory identities = new bytes[](n);
        bytes32[] memory keys = new bytes32[](n);
        bool missing;
        for (uint256 i = 0; i < n; i++) {
            identities[i] = proof.identities[i];
            keys[i] = _cacheKey(h, identities[i]);
            if (identityCache[keys[i]].flags == 0) missing = true;
        }
        if (!missing) return;
        try verifier.resolveIdentities(_mspConfigs(_mspInfos(st)), identities) returns (
            FabricEndorsementVerifier.CachedIdentity[] memory res
        ) {
            for (uint256 i = 0; i < n; i++) {
                if (res[i].flags != 0) identityCache[keys[i]] = res[i];
            }
        } catch {}
    }

    // _verifyMSPHeader confere um MSPHeader: a org não pode existir (CREATE) ou
    // precisa existir e não estar congelada (os outros tipos); a assinatura usa
    // a ibc_policy, ou a política da própria org no UPDATE_CONFIG.
    function _verifyMSPHeader(
        ChaincodeInfo.Data memory ccInfo,
        MSPInfos.Data memory mspInfos,
        bytes[] memory configs,
        MSPHeader.Data memory mh
    ) internal view {
        if (!mh.has_proof) revert FabricMSPClientMissingProof();
        bytes memory policy = ccInfo.ibc_policy;
        if (mh.header_type == MSPHeaderType.CREATE) {
            if (_indexOf(mspInfos, mh.msp_id) >= 0) revert FabricMSPClientMSPAlreadyExists();
        } else if (
            mh.header_type == MSPHeaderType.UPDATE_POLICY || mh.header_type == MSPHeaderType.UPDATE_CONFIG
                || mh.header_type == MSPHeaderType.FREEZE
        ) {
            int256 idx = _indexOf(mspInfos, mh.msp_id);
            if (idx < 0) revert FabricMSPClientMSPNotFound();
            MSPInfo.Data memory mi = mspInfos.infos[uint256(idx)];
            if (mi.freezed) revert FabricMSPClientMSPFreezed();
            // verifyMSPUpdateConfig usa a política da própria MSP
            if (mh.header_type == MSPHeaderType.UPDATE_CONFIG) policy = mi.policy;
        } else {
            revert FabricMSPClientUnknownMSPHeaderType();
        }
        verifier.verifyEndorsedMessage(configs, policy, mh.proof.identities, mh.proof.signatures, _signBytes(mh));
    }

    // _applyMSPHeaders aplica os MSPHeaders já verificados sobre uma cópia das
    // MSPInfos (o applyMSPHeaders do Go).
    function _applyMSPHeaders(MSPInfos.Data memory infos, MSPHeader.Data[] memory headers)
        internal
        pure
        returns (MSPInfos.Data memory)
    {
        for (uint256 i = 0; i < headers.length; i++) {
            MSPHeader.Data memory mh = headers[i];
            if (mh.header_type == MSPHeaderType.CREATE) {
                MSPInfo.Data[] memory grown = new MSPInfo.Data[](infos.infos.length + 1);
                for (uint256 j = 0; j < infos.infos.length; j++) {
                    grown[j] = infos.infos[j];
                }
                grown[infos.infos.length] =
                    MSPInfo.Data({msp_id: mh.msp_id, config: mh.config, policy: mh.policy, freezed: false});
                infos.infos = grown;
                continue;
            }
            int256 idx = _indexOf(infos, mh.msp_id);
            if (idx < 0) continue;
            MSPInfo.Data memory mi = infos.infos[uint256(idx)];
            if (mh.header_type == MSPHeaderType.UPDATE_POLICY) mi.policy = mh.policy;
            else if (mh.header_type == MSPHeaderType.UPDATE_CONFIG) mi.config = mh.config;
            else if (mh.header_type == MSPHeaderType.FREEZE) mi.freezed = true;
        }
        return infos;
    }

    // ------------------------------------------------------------------
    // Membership (membership.go)
    // ------------------------------------------------------------------

    // verifyMembership confere que value está gravado no caminho path do
    // cc_ibc. O prefix é ignorado, como no Go: a chave usa sempre a store
    // "ibc".
    function verifyMembership(
        string calldata clientId,
        Height.Data calldata height,
        uint64 delayTimePeriod,
        uint64 delayBlockPeriod,
        bytes calldata proof,
        bytes calldata, /* prefix: o Go ignora - a chave usa o store "ibc" fixo */
        bytes calldata path,
        bytes calldata value
    ) external view override returns (bool) {
        return _verifyCommitmentAtPath(clientId, height, delayTimePeriod, delayBlockPeriod, proof, path, value);
    }

    // verifyNonMembership confere que o caminho path foi gravado com o
    // sentinela 0x00 (a convenção de ausência do cc_ibc).
    function verifyNonMembership(
        string calldata clientId,
        Height.Data calldata height,
        uint64 delayTimePeriod,
        uint64 delayBlockPeriod,
        bytes calldata proof,
        bytes calldata,
        bytes calldata path
    ) external view override returns (bool) {
        return _verifyCommitmentAtPath(
            clientId, height, delayTimePeriod, delayBlockPeriod, proof, path, NON_MEMBERSHIP_SENTINEL
        );
    }

    // _verifyCommitmentAtPath é a parte comum das duas: checa a altura e o
    // delay period e chama o verifyEndorsedCommitment com a chave real do
    // ledger.
    function _verifyCommitmentAtPath(
        string calldata clientId,
        Height.Data calldata height,
        uint64 delayTimePeriod,
        uint64 delayBlockPeriod,
        bytes calldata proofBz,
        bytes calldata path,
        bytes memory expectedValue
    ) internal view returns (bool) {
        uint64 latest = latestSequences[clientId];
        if (latest == 0) revert LightClientClientStateNotFound(clientId);
        if (Height.Data({revision_number: 0, revision_height: latest}).lt(height)) return false;
        if (!_delayPeriodPassed(clientId, height, delayTimePeriod, delayBlockPeriod)) return false;
        StoredClientState storage st = clientStates[clientId];
        return _verifyCommitment(
            clientId, st, _chaincodeInfo(st), CommitmentProof.decode(proofBz), fabricLedgerKey(path), expectedValue
        );
    }

    // _verifyCommitment e o verifyEndorsedCommitment contra o estado atual.
    // Se todas as identidades que assinaram estao no cache dos MSPConfigs em
    // uso, o verifier so confere deduplicacao, assinaturas, politica e
    // escrita; senao valida tudo a partir dos MSPConfigs.
    function _verifyCommitment(
        string calldata clientId,
        StoredClientState storage st,
        ChaincodeInfo.Data memory ccInfo,
        CommitmentProof.Data memory proof,
        bytes memory key,
        bytes memory value
    ) internal view returns (bool) {
        (bool hit, FabricEndorsementVerifier.CachedIdentity[] memory ids) =
            _cachedIdentities(mspConfigsHashes[clientId], proof);
        if (hit) {
            return verifier.verifyEndorsedCommitmentCached(
                ccInfo.endorsement_policy, _ccID(ccInfo), proof, ids, key, value
            );
        }
        return verifier.verifyEndorsedCommitment(
            _mspConfigs(_mspInfos(st)), ccInfo.endorsement_policy, _ccID(ccInfo), proof, key, value
        );
    }

    // _cachedIdentities devolve do cache as identidades das assinaturas da
    // prova; hit so se houver assinatura e todas estiverem no cache.
    function _cachedIdentities(bytes32 configsHash, CommitmentProof.Data memory proof)
        internal
        view
        returns (bool, FabricEndorsementVerifier.CachedIdentity[] memory out)
    {
        uint256 n = proof.signatures.length;
        if (configsHash == 0 || n == 0 || proof.identities.length < n) return (false, out);
        out = new FabricEndorsementVerifier.CachedIdentity[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = identityCache[_cacheKey(configsHash, proof.identities[i])];
            if (out[i].flags == 0) return (false, out);
        }
        return (true, out);
    }

    // _cacheKey e a chave do cache: hash dos MSPConfigs e hash da identidade.
    function _cacheKey(bytes32 configsHash, bytes memory identity) internal pure returns (bytes32) {
        return keccak256(abi.encode(configsHash, keccak256(identity)));
    }

    // _configsHash e o hash dos MSPConfigs em uso (os de _mspConfigs). Da 0
    // (sem cache) se alguma org nao congelada estiver sem config: ai
    // _mspConfigs reverte e toda verificacao tem que passar por ele.
    function _configsHash(MSPInfos.Data memory mspInfos) internal pure returns (bytes32) {
        MSPInfo.Data[] memory infos = mspInfos.infos;
        for (uint256 i = 0; i < infos.length; i++) {
            if (!infos[i].freezed && infos[i].config.length == 0) return 0;
        }
        return keccak256(abi.encode(_mspConfigs(mspInfos)));
    }

    // fabricLedgerKey é o fabricLedgerKey do Go: hex minúsculo de "s/k:ibc/" +
    // path, a mesma transformação que o cc_ibc faz antes de gravar no
    // WorldState.
    function fabricLedgerKey(bytes memory path) public pure returns (bytes memory key) {
        bytes memory raw = bytes.concat(FABRIC_STORE_PREFIX, path);
        bytes16 digits = "0123456789abcdef";
        key = new bytes(raw.length * 2);
        for (uint256 i = 0; i < raw.length; i++) {
            key[2 * i] = digits[uint8(raw[i]) >> 4];
            key[2 * i + 1] = digits[uint8(raw[i]) & 0x0f];
        }
    }

    // _delayPeriodPassed confere o delay period em tempo e em blocos. Sem
    // metadado (ex.: a altura inicial) só falha se aquele atraso for pedido.
    function _delayPeriodPassed(
        string calldata clientId,
        Height.Data calldata height,
        uint64 delayTime,
        uint64 delayBlock
    ) internal view returns (bool) {
        ConsensusMeta storage meta = consensusStates[clientId][height.toUint128()];
        if (delayTime != 0) {
            if (meta.processedTime == 0) return false;
            if (block.timestamp * 1e9 < uint256(meta.processedTime) * 1e9 + delayTime) return false;
        }
        if (delayBlock != 0) {
            if (meta.processedHeight == 0) return false;
            if (block.number < uint256(meta.processedHeight) + delayBlock) return false;
        }
        return true;
    }

    // ------------------------------------------------------------------
    // Consultas
    // ------------------------------------------------------------------

    // getTimestampAtHeight devolve o timestamp da altura em nanossegundos.
    function getTimestampAtHeight(string calldata clientId, Height.Data calldata height)
        external
        view
        override
        returns (uint64)
    {
        return _timestampAt(clientId, height);
    }

    // _timestampAt lê o timestamp (segundos) da altura e converte para
    // nanossegundos.
    function _timestampAt(string calldata clientId, Height.Data memory height) internal view returns (uint64) {
        int64 ts = consensusStates[clientId][height.toUint128()].timestamp;
        if (ts == 0) revert LightClientConsensusStateNotFound(clientId, height);
        return uint64(ts) * 1e9;
    }

    // getLatestHeight devolve a última sequência aceita como altura.
    function getLatestHeight(string calldata clientId) public view override returns (Height.Data memory) {
        uint64 seq = latestSequences[clientId];
        if (seq == 0) revert LightClientClientStateNotFound(clientId);
        return Height.Data({revision_number: 0, revision_height: seq});
    }

    // getStatus devolve sempre Active (como o Go: o client não expira nem
    // congela).
    function getStatus(string calldata clientId) public view override returns (ClientStatus) {
        if (latestSequences[clientId] == 0) revert LightClientClientStateNotFound(clientId);
        return ClientStatus.Active;
    }

    // getLatestInfo devolve altura, timestamp e status numa chamada só.
    function getLatestInfo(string calldata clientId)
        external
        view
        override
        returns (Height.Data memory latestHeight, uint64 latestTimestamp, ClientStatus status)
    {
        latestHeight = getLatestHeight(clientId);
        latestTimestamp = _timestampAt(clientId, latestHeight);
        status = getStatus(clientId);
    }

    // getClientState remonta o ClientState a partir das 4 partes e devolve
    // dentro de um Any; é o que o IBCHandler usa para o commitment.
    function getClientState(string calldata clientId) external view override returns (bytes memory, bool) {
        if (latestSequences[clientId] == 0) return ("", false);
        return (
            Any.encode(Any.Data({type_url: FabricMSPTypeURLs.CLIENT_STATE, value: _assemble(clientStates[clientId])})),
            true
        );
    }

    // getConsensusState devolve o ConsensusState (timestamp) da altura dentro
    // de um Any.
    function getConsensusState(string calldata clientId, Height.Data calldata height)
        external
        view
        override
        returns (bytes memory, bool)
    {
        int64 ts = consensusStates[clientId][height.toUint128()].timestamp;
        if (ts == 0) return ("", false);
        return (
            Any.encode(
                Any.Data({
                    type_url: FabricMSPTypeURLs.CONSENSUS_STATE,
                    value: ConsensusState.encode(ConsensusState.Data({timestamp: ts}))
                })
            ),
            true
        );
    }

    // ------------------------------------------------------------------
    // Internos
    // ------------------------------------------------------------------

    // _assemble monta o ClientState em protobuf a partir das partes guardadas,
    // com as regras do gogoproto (id omitido se vazio, as três sub-mensagens
    // sempre presentes).
    function _assemble(StoredClientState storage st) internal view returns (bytes memory) {
        return abi.encodePacked(
            FabricProtoWire.bytesField(1, st.id),
            FabricProtoWire.message(2, st.chaincodeHeader),
            FabricProtoWire.message(3, st.chaincodeInfo),
            FabricProtoWire.message(4, st.mspInfos)
        );
    }

    // _chaincodeInfo decodifica o ChaincodeInfo guardado.
    function _chaincodeInfo(StoredClientState storage st) internal view returns (ChaincodeInfo.Data memory) {
        bytes memory bz = st.chaincodeInfo;
        return ChaincodeInfo._decode(32, bz, 32 + bz.length);
    }

    // _mspInfos decodifica as MSPInfos guardadas.
    function _mspInfos(StoredClientState storage st) internal view returns (MSPInfos.Data memory) {
        bytes memory bz = st.mspInfos;
        return MSPInfos._decode(32, bz, 32 + bz.length);
    }

    // _setConsensusState grava o timestamp da altura e quando ela foi aceita
    // (tempo e bloco do Besu).
    function _setConsensusState(string calldata clientId, Height.Data memory height, int64 timestamp) internal {
        consensusStates[clientId][height.toUint128()] = ConsensusMeta({
            timestamp: timestamp, processedTime: uint64(block.timestamp), processedHeight: uint64(block.number)
        });
    }

    // _mspConfigs devolve os MSPConfig das orgs não congeladas, na ordem (o
    // GetMSPPBConfigs do Go).
    function _mspConfigs(MSPInfos.Data memory mspInfos) internal pure returns (bytes[] memory configs) {
        MSPInfo.Data[] memory infos = mspInfos.infos;
        configs = new bytes[](infos.length);
        uint256 n;
        for (uint256 i = 0; i < infos.length; i++) {
            if (infos[i].freezed) continue;
            if (infos[i].config.length == 0) revert FabricMSPClientMSPInfoWithoutConfig();
            configs[n++] = infos[i].config;
        }
        assembly {
            mstore(configs, n)
        }
    }

    // _ccID converte o ChaincodeID para o formato do verificador.
    function _ccID(ChaincodeInfo.Data memory info)
        internal
        pure
        returns (FabricEndorsementVerifier.ChaincodeID memory)
    {
        return FabricEndorsementVerifier.ChaincodeID({
            path: info.chaincode_id.path, name: info.chaincode_id.name, version: info.chaincode_id.version
        });
    }

    // _indexOf devolve a posição da org com esse MSP ID, ou -1.
    function _indexOf(MSPInfos.Data memory infos, string memory mspID) internal pure returns (int256) {
        bytes32 h = keccak256(bytes(mspID));
        for (uint256 i = 0; i < infos.infos.length; i++) {
            if (keccak256(bytes(infos.infos[i].msp_id)) == h) return int256(i);
        }
        return -1;
    }

    // _signBytes devolve os bytes assinados de um ChaincodeInfo ou MSPHeader: a
    // mensagem em protobuf sem o campo proof.
    function _signBytes(ChaincodeInfo.Data memory info) internal pure returns (bytes memory) {
        bool had = info.has_proof;
        info.has_proof = false;
        bytes memory bz = ChaincodeInfo.encode(info);
        info.has_proof = had;
        return bz;
    }

    // _signBytes devolve os bytes assinados de um ChaincodeInfo ou MSPHeader: a
    // mensagem em protobuf sem o campo proof.
    function _signBytes(MSPHeader.Data memory mh) internal pure returns (bytes memory) {
        bool had = mh.has_proof;
        mh.has_proof = false;
        bytes memory bz = MSPHeader.encode(mh);
        mh.has_proof = had;
        return bz;
    }

    // _unpack abre o Any, confere o type_url e devolve o value.
    function _unpack(bytes calldata bz, bytes32 typeURLHash) internal pure returns (bytes memory) {
        Any.Data memory any = Any.decode(bz);
        if (keccak256(bytes(any.type_url)) != typeURLHash) revert LightClientUnexpectedProtoAnyTypeURL(any.type_url);
        return any.value;
    }
}
