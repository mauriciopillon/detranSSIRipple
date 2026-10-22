/*
ClientState do light client fabric-msp: o que o Cosmos sabe sobre uma rede
Fabric e no que ele confia.

Diferente do 07-tendermint e do hb-qbft, aqui não há validator set nem uma
raiz de estado por altura. A confiança vem de:
  - LastMspInfos: os certificados (MSPs) de cada organização do Fabric;
  - LastChaincodeInfo: o chaincode cc_ibc e as políticas dele (quem precisa
    assinar);
  - LastChaincodeHeader: a última sequência aceita, que faz o papel de altura.

Cada valor provado é conferido por um endosso que satisfaz a política, e não
por uma prova Merkle contra uma raiz.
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

// ClientType é o mesmo client type usado em todo o projeto pra registrar
// esse light client
const ClientType = "fabric-msp"

var _ exported.ClientState = (*ClientState)(nil)

// NewClientState monta o ClientState com a sequência inicial, o chaincode e os
// MSPs.
func NewClientState(id string, chaincodeHeader ChaincodeHeader, chaincodeInfo ChaincodeInfo, mspInfos MSPInfos) *ClientState {
	return &ClientState{
		Id:                  id,
		LastChaincodeHeader: chaincodeHeader,
		LastChaincodeInfo:   chaincodeInfo,
		LastMspInfos:        mspInfos,
	}
}

// ClientType devolve "fabric-msp".
func (cs *ClientState) ClientType() string {
	return ClientType
}

// GetLatestHeight devolve a sequência do chaincode como altura (revision 0); o
// Fabric não tem uma altura de bloco que sirva aqui.
func (cs *ClientState) GetLatestHeight() exported.Height {
	return clienttypes.NewHeight(0, cs.LastChaincodeHeader.Sequence.Value)
}

// Validate confere o básico: id, channel e altura maior que zero.
func (cs *ClientState) Validate() error {
	if cs.Id == "" {
		return fmt.Errorf("client id cannot be blank")
	}
	if cs.LastChaincodeInfo.ChannelId == "" {
		return fmt.Errorf("channel id cannot be blank")
	}
	if cs.GetLatestHeight().IsZero() {
		return fmt.Errorf("latest height must be > 0")
	}
	return nil
}

// Status devolve sempre Active: este client ainda não tem expiração nem
// congelamento.
func (cs *ClientState) Status(ctx sdk.Context, clientStore storetypes.KVStore, cdc codec.BinaryCodec) exported.Status {
	return exported.Active
}

// ExportMetadata não tem metadata extra para exportar no genesis.
func (cs *ClientState) ExportMetadata(clientStore storetypes.KVStore) []exported.GenesisMetadata {
	return nil
}

// ZeroCustomFields devolve uma cópia do ClientState; não há campos que
// precisem ser zerados num upgrade.
func (cs *ClientState) ZeroCustomFields() exported.ClientState {
	return NewClientState(cs.Id, cs.LastChaincodeHeader, cs.LastChaincodeInfo, cs.LastMspInfos)
}

// GetTimestampAtHeight devolve o timestamp do ConsensusState guardado naquela
// altura (sequência).
func (cs *ClientState) GetTimestampAtHeight(ctx sdk.Context, clientStore storetypes.KVStore, cdc codec.BinaryCodec, height exported.Height) (uint64, error) {
	consState, found := getConsensusState(clientStore, cdc, height)
	if !found {
		return 0, fmt.Errorf("consensus state not found at height %s", height)
	}
	return consState.GetTimestamp(), nil
}

// Initialize é chamado no createClient: grava o ClientState e o ConsensusState
// inicial.
func (cs *ClientState) Initialize(ctx sdk.Context, cdc codec.BinaryCodec, clientStore storetypes.KVStore, consensusState exported.ConsensusState) error {
	consState, ok := consensusState.(*ConsensusState)
	if !ok {
		return fmt.Errorf("invalid initial consensus state. expected type: %T, got: %T", &ConsensusState{}, consensusState)
	}
	setClientState(clientStore, cdc, cs)
	setConsensusState(clientStore, cdc, consState, cs.GetLatestHeight())
	return nil
}

// CheckSubstituteAndUpdateState: trocar um client por outro (client recovery)
// não é suportado.
func (cs *ClientState) CheckSubstituteAndUpdateState(ctx sdk.Context, cdc codec.BinaryCodec, subjectClientStore, substituteClientStore storetypes.KVStore, substituteClient exported.ClientState) error {
	return fmt.Errorf("fabric-msp: client recovery not implemented")
}

// VerifyUpgradeAndUpdateState: upgrade de chain não é suportado.
func (cs *ClientState) VerifyUpgradeAndUpdateState(ctx sdk.Context, cdc codec.BinaryCodec, store storetypes.KVStore, newClient exported.ClientState, newConsState exported.ConsensusState, proofUpgradeClient, proofUpgradeConsState []byte) error {
	return fmt.Errorf("fabric-msp: chain upgrades not implemented")
}
