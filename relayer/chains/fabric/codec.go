/*
Registro dos tipos do módulo Fabric no InterfaceRegistry do relayer.

Além da config (ChainConfig e ProverConfig) e do MsgID, registra os tipos do
light client fabric-msp (ClientState, ConsensusState e Header). O Prover deste
módulo cria esses tipos para montar o MsgCreateClient e o MsgUpdateClient
enviados à OUTRA chain, e o codec do relayer precisa saber colocá-los num Any.
*/
package fabric

import (
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"
	"github.com/hyperledger-labs/yui-relayer/core"

	fabricmsp "github.com/rianvalcanaia/cosmos-yui-app/lightclients/fabric-msp"
)

// RegisterInterfaces registra os tipos de config, o MsgID e os tipos do
// fabric-msp.
func RegisterInterfaces(registry codectypes.InterfaceRegistry) {
	registry.RegisterImplementations(
		(*core.ChainConfig)(nil),
		&ChainConfig{},
	)
	registry.RegisterImplementations(
		(*core.ProverConfig)(nil),
		&ProverConfig{},
	)
	registry.RegisterImplementations(
		(*core.MsgID)(nil),
		&MsgID{},
	)
	registry.RegisterImplementations(
		(*exported.ClientState)(nil),
		&fabricmsp.ClientState{},
	)
	registry.RegisterImplementations(
		(*exported.ConsensusState)(nil),
		&fabricmsp.ConsensusState{},
	)
	registry.RegisterImplementations(
		(*exported.ClientMessage)(nil),
		&fabricmsp.Header{},
	)
}
