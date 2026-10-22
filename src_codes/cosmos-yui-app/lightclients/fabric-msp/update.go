/*
MsgUpdateClient no fabric-msp, em duas etapas (como em todo light client do
ibc-go):
 1. VerifyClientMessage confere cada parte do Header (header_verify.go);
 2. UpdateState, chamado só se a verificação passou, aplica as mudanças e
    grava o ConsensusState da nova sequência.
*/
package fabric_msp

import (
	"fmt"

	storetypes "cosmossdk.io/store/types"

	"github.com/cosmos/cosmos-sdk/codec"
	sdk "github.com/cosmos/cosmos-sdk/types"
	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"
)

// VerifyClientMessage verifica cada parte presente no Header: a sequência
// nova, a mudança de ChaincodeInfo e as mudanças de MSP.
func (cs *ClientState) VerifyClientMessage(ctx sdk.Context, cdc codec.BinaryCodec, clientStore storetypes.KVStore, clientMsg exported.ClientMessage) error {
	header, ok := clientMsg.(*Header)
	if !ok {
		return fmt.Errorf("fabric-msp: unexpected client message type %T", clientMsg)
	}
	if err := header.ValidateBasic(); err != nil {
		return err
	}
	if header.ChaincodeHeader != nil {
		if err := cs.verifyChaincodeHeader(*header.ChaincodeHeader); err != nil {
			return err
		}
	}
	if header.ChaincodeInfo != nil {
		if err := cs.verifyChaincodeInfo(*header.ChaincodeInfo); err != nil {
			return err
		}
	}
	if header.MspHeaders != nil {
		for _, mh := range header.MspHeaders.Headers {
			if err := cs.verifyMSPHeader(mh); err != nil {
				return err
			}
		}
	}
	return nil
}

// CheckForMisbehaviour devolve sempre false: detectar headers conflitantes não
// é suportado.
func (cs *ClientState) CheckForMisbehaviour(ctx sdk.Context, cdc codec.BinaryCodec, clientStore storetypes.KVStore, clientMsg exported.ClientMessage) bool {
	return false
}

// UpdateStateOnMisbehaviour nunca é chamado (CheckForMisbehaviour sempre
// devolve false); o panic deixa isso explícito.
func (cs *ClientState) UpdateStateOnMisbehaviour(ctx sdk.Context, cdc codec.BinaryCodec, clientStore storetypes.KVStore, clientMsg exported.ClientMessage) {
	panic("fabric-msp: misbehaviour handling not implemented")
}

// UpdateState aplica o Header já verificado: troca ChaincodeInfo e MSPs, se
// vierem; se houver sequência nova, grava o ConsensusState dela e os metadados
// do delay period. Devolve a nova altura.
func (cs *ClientState) UpdateState(ctx sdk.Context, cdc codec.BinaryCodec, clientStore storetypes.KVStore, clientMsg exported.ClientMessage) []exported.Height {
	header, ok := clientMsg.(*Header)
	if !ok {
		panic(fmt.Sprintf("fabric-msp: unexpected client message type %T", clientMsg))
	}

	updated := *cs
	if header.ChaincodeInfo != nil {
		updated.LastChaincodeInfo = *header.ChaincodeInfo
	}
	if header.MspHeaders != nil {
		updated.LastMspInfos = applyMSPHeaders(updated.LastMspInfos, header.MspHeaders.Headers)
	}

	if header.ChaincodeHeader == nil {
		setClientState(clientStore, cdc, &updated)
		*cs = updated
		return []exported.Height{cs.GetLatestHeight()}
	}

	updated.LastChaincodeHeader = *header.ChaincodeHeader
	newHeight := clienttypes.NewHeight(0, updated.LastChaincodeHeader.Sequence.Value)

	setClientState(clientStore, cdc, &updated)
	setConsensusState(clientStore, cdc, NewConsensusState(updated.LastChaincodeHeader.Sequence.Timestamp), newHeight)
	setConsensusMetadata(ctx, clientStore, newHeight)

	*cs = updated
	return []exported.Height{newHeight}
}
