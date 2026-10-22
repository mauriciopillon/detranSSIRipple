/*
Leitura e escrita do estado do client no store que o ibc-go reserva para ele.

Guarda o ClientState, um ConsensusState por altura e, para cada altura,
quando ela foi aceita (tempo e altura da chain Cosmos). Esses dois últimos
servem ao delay period da connection: uma prova só pode ser usada depois que
passar o tempo, ou o número de blocos, configurado desde que a altura foi
aceita.

Segue o mesmo padrão do store.go do 07-tendermint.
*/
package fabric_msp

import (
	storetypes "cosmossdk.io/store/types"

	"github.com/cosmos/cosmos-sdk/codec"
	sdk "github.com/cosmos/cosmos-sdk/types"
	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	host "github.com/cosmos/ibc-go/v8/modules/core/24-host"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"
)

// setClientState grava o ClientState.
func setClientState(clientStore storetypes.KVStore, cdc codec.BinaryCodec, clientState *ClientState) {
	clientStore.Set(host.ClientStateKey(), clienttypes.MustMarshalClientState(cdc, clientState))
}

// getConsensusState lê o ConsensusState de uma altura.
func getConsensusState(clientStore storetypes.KVStore, cdc codec.BinaryCodec, height exported.Height) (*ConsensusState, bool) {
	bz := clientStore.Get(host.ConsensusStateKey(height))
	if len(bz) == 0 {
		return nil, false
	}
	consensusStateI := clienttypes.MustUnmarshalConsensusState(cdc, bz)
	consensusState, ok := consensusStateI.(*ConsensusState)
	if !ok {
		return nil, false
	}
	return consensusState, true
}

// setConsensusState grava o ConsensusState de uma altura.
func setConsensusState(clientStore storetypes.KVStore, cdc codec.BinaryCodec, consensusState *ConsensusState, height exported.Height) {
	clientStore.Set(host.ConsensusStateKey(height), clienttypes.MustMarshalConsensusState(cdc, consensusState))
}

var (
	keyProcessedTime   = []byte("/processedTime")
	keyProcessedHeight = []byte("/processedHeight")
)

// processedTimeKey monta a chave do tempo em que a altura foi aceita.
func processedTimeKey(height exported.Height) []byte {
	return append(host.ConsensusStateKey(height), keyProcessedTime...)
}

// processedHeightKey monta a chave da altura da chain Cosmos em que a altura
// foi aceita.
func processedHeightKey(height exported.Height) []byte {
	return append(host.ConsensusStateKey(height), keyProcessedHeight...)
}

// setProcessedTime grava o tempo em que a altura foi aceita.
func setProcessedTime(clientStore storetypes.KVStore, height exported.Height, timeNs uint64) {
	clientStore.Set(processedTimeKey(height), sdk.Uint64ToBigEndian(timeNs))
}

// getProcessedTime lê o tempo em que a altura foi aceita.
func getProcessedTime(clientStore storetypes.KVStore, height exported.Height) (uint64, bool) {
	bz := clientStore.Get(processedTimeKey(height))
	if len(bz) == 0 {
		return 0, false
	}
	return sdk.BigEndianToUint64(bz), true
}

// setProcessedHeight grava a altura da chain Cosmos em que a altura foi
// aceita.
func setProcessedHeight(clientStore storetypes.KVStore, consHeight, processedHeight exported.Height) {
	clientStore.Set(processedHeightKey(consHeight), []byte(processedHeight.String()))
}

// getProcessedHeight lê a altura da chain Cosmos em que a altura foi aceita.
func getProcessedHeight(clientStore storetypes.KVStore, height exported.Height) (exported.Height, bool) {
	bz := clientStore.Get(processedHeightKey(height))
	if len(bz) == 0 {
		return nil, false
	}
	h, err := clienttypes.ParseHeight(string(bz))
	if err != nil {
		return nil, false
	}
	return h, true
}

// setConsensusMetadata registra quando (tempo e altura da chain Cosmos) uma
// altura do client foi aceita.
func setConsensusMetadata(ctx sdk.Context, clientStore storetypes.KVStore, height exported.Height) {
	setProcessedTime(clientStore, height, uint64(ctx.BlockTime().UnixNano()))
	setProcessedHeight(clientStore, height, clienttypes.GetSelfHeight(ctx))
}

// verifyDelayPeriodPassed devolve erro se ainda não passou o delay period (em
// tempo ou em blocos) desde que a altura da prova foi aceita.
func verifyDelayPeriodPassed(ctx sdk.Context, clientStore storetypes.KVStore, proofHeight exported.Height, delayTimePeriod, delayBlockPeriod uint64) error {
	if delayTimePeriod != 0 {
		processedTime, ok := getProcessedTime(clientStore, proofHeight)
		if !ok {
			return ErrProcessedTimeNotFound
		}
		currentTimestamp := uint64(ctx.BlockTime().UnixNano())
		if validTime := processedTime + delayTimePeriod; currentTimestamp < validTime {
			return ErrDelayPeriodNotPassed
		}
	}
	if delayBlockPeriod != 0 {
		processedHeight, ok := getProcessedHeight(clientStore, proofHeight)
		if !ok {
			return ErrProcessedHeightNotFound
		}
		currentHeight := clienttypes.GetSelfHeight(ctx)
		validHeight := clienttypes.NewHeight(processedHeight.GetRevisionNumber(), processedHeight.GetRevisionHeight()+delayBlockPeriod)
		if currentHeight.LT(validHeight) {
			return ErrDelayPeriodNotPassed
		}
	}
	return nil
}
