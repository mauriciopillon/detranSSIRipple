/*
ConsensusState do fabric-msp: o que fica guardado para cada sequência aceita.

Só tem o timestamp em que a sequência foi gravada. Não há app hash nem raiz
Merkle, porque as provas do Fabric são endossos de transações, e não caminhos
numa árvore.
*/
package fabric_msp

import (
	"fmt"
	"time"

	"github.com/cosmos/ibc-go/v8/modules/core/exported"
)

var _ exported.ConsensusState = (*ConsensusState)(nil)

// NewConsensusState cria o ConsensusState com o timestamp (em segundos) da
// sequência.
func NewConsensusState(timestamp int64) *ConsensusState {
	return &ConsensusState{Timestamp: timestamp}
}

// ClientType devolve "fabric-msp".
func (cs *ConsensusState) ClientType() string {
	return ClientType
}

// GetTimestamp devolve o timestamp em nanossegundos, como o ibc-go espera.
func (cs *ConsensusState) GetTimestamp() uint64 {
	return uint64(time.Unix(cs.Timestamp, 0).UnixNano())
}

// ValidateBasic exige um timestamp diferente de zero.
func (cs *ConsensusState) ValidateBasic() error {
	if cs.Timestamp == 0 {
		return fmt.Errorf("timestamp cannot be zero")
	}
	return nil
}
