/*
Registro dos tipos do fabric-msp no InterfaceRegistry.

ClientState, ConsensusState e Header chegam dentro de um Any (por exemplo no
MsgCreateClient e no MsgUpdateClient). Para o simd, ou o cc_ibc, abrir esses
Any, os tipos precisam estar registrados. O Header entra como ClientMessage;
sem ele, o MsgUpdateClient falha com "unable to resolve type URL".
*/
package fabric_msp

import (
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"
)

// RegisterInterfaces registra ClientState, ConsensusState e Header nas
// interfaces do ibc-go.
func RegisterInterfaces(registry codectypes.InterfaceRegistry) {
	registry.RegisterImplementations(
		(*exported.ClientState)(nil),
		&ClientState{},
	)
	registry.RegisterImplementations(
		(*exported.ConsensusState)(nil),
		&ConsensusState{},
	)
	registry.RegisterImplementations(
		(*exported.ClientMessage)(nil),
		&Header{},
	)
}
