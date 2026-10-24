/*
Prover: a implementação de core.Prover do yui-relayer para o Fabric. Gera o
que o light client fabric-msp, na OUTRA chain, precisa:
  - o ClientState e o ConsensusState iniciais (CreateInitialLightClientState);
  - os Headers de atualização (SetupHeadersForUpdate): chama AdvanceSequence
    no cc_ibc e usa o endosso dessa transação como prova da sequência nova;
  - as provas de estado (ProveState), via ProveCommitment.

MSPInfos e ChaincodeInfo vêm dos arquivos indicados na config (gerados pelo
gen-fabric-config), e não são descobertos na rede.
*/
package fabric

import (
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"time"

	"github.com/cosmos/cosmos-sdk/codec"
	gogoproto "github.com/cosmos/gogoproto/proto"
	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"

	"github.com/hyperledger-labs/yui-relayer/core"

	fabricmsp "github.com/rianvalcanaia/cosmos-yui-app/lightclients/fabric-msp"
)

type Prover struct {
	chain  *Chain
	config ProverConfig
}

var _ core.Prover = (*Prover)(nil)

// NewProver cria o Prover ligado à Chain Fabric.
func NewProver(chain *Chain, config ProverConfig) *Prover {
	return &Prover{chain: chain, config: config}
}

// Init não tem nada a inicializar: a conexão pertence à Chain.
func (pr *Prover) Init(homePath string, timeout time.Duration, cdc codec.ProtoCodecMarshaler, debug bool) error {
	return nil
}

// SetRelayInfo não tem nada a guardar.
func (pr *Prover) SetRelayInfo(path *core.PathEnd, counterparty *core.ProvableChain, counterpartyPath *core.PathEnd) error {
	return nil
}

// SetupForRelay não tem nada a preparar.
func (pr *Prover) SetupForRelay(ctx context.Context) error {
	return nil
}

// GetLatestFinalizedHeader devolve um Header com a sequência atual. O Fabric
// não tem reorg, então o mais recente já é final.
func (pr *Prover) GetLatestFinalizedHeader(ctx context.Context) (core.Header, error) {
	ch, err := pr.currentChaincodeHeader()
	if err != nil {
		return nil, err
	}
	return fabricmsp.NewHeader(ch, nil, nil), nil
}

// CreateInitialLightClientState monta o ClientState e o ConsensusState
// iniciais com a sequência atual, os MSPs e o ChaincodeInfo da config. Se a
// sequência ainda for 0 (rede nova), chama AdvanceSequence antes, porque o
// ibc-go não aceita client com altura 0. O parâmetro height é ignorado.
func (pr *Prover) CreateInitialLightClientState(ctx context.Context, height exported.Height) (exported.ClientState, exported.ConsensusState, error) {
	ch, err := pr.currentChaincodeHeader()
	if err != nil {
		return nil, nil, err
	}
	// exported.ClientState exige LatestHeight > 0
	// (validação padrão do ibc-go, ValidateBasic de qualquer client) -
	// fabric-msp.sequence começa em 0 (nunca avançada) numa rede
	// recém-deployada, então o client inicial precisaria de altura 0,
	// sempre inválido. Avança a sequência uma vez antes de montar o
	// ClientState inicial se ainda estiver zerada.
	if ch.Sequence.Value == 0 {
		if _, err := pr.chain.gw.submit("AdvanceSequence"); err != nil {
			return nil, nil, fmt.Errorf("fabric: failed to advance initial sequence: %w", err)
		}
		ch, err = pr.currentChaincodeHeader()
		if err != nil {
			return nil, nil, err
		}
	}
	mspInfos, err := pr.loadMSPInfos()
	if err != nil {
		return nil, nil, err
	}
	ccInfo, err := pr.loadChaincodeInfo()
	if err != nil {
		return nil, nil, err
	}
	cs := fabricmsp.NewClientState(pr.chain.ChainID(), *ch, ccInfo, mspInfos)
	consState := fabricmsp.NewConsensusState(ch.Sequence.Timestamp)
	return cs, consState, nil
}

// SetupHeadersForUpdate chama AdvanceSequence no cc_ibc e monta um Header com
// a sequência nova e, como prova, o endosso dessa transação.
func (pr *Prover) SetupHeadersForUpdate(ctx context.Context, counterparty core.FinalityAwareChain, latestFinalizedHeader core.Header) (<-chan *core.HeaderOrError, error) {
	out := make(chan *core.HeaderOrError, 1)
	go func() {
		defer close(out)
		result, err := pr.chain.gw.submit("AdvanceSequence")
		if err != nil {
			out <- &core.HeaderOrError{Error: err}
			return
		}
		seqBz, err := base64.StdEncoding.DecodeString(string(result.Result))
		if err != nil {
			out <- &core.HeaderOrError{Error: err}
			return
		}
		var seq fabricmsp.Sequence
		if err := gogoproto.Unmarshal(seqBz, &seq); err != nil {
			out <- &core.HeaderOrError{Error: err}
			return
		}
		proofBz, err := marshalCommitmentProof(result)
		if err != nil {
			out <- &core.HeaderOrError{Error: err}
			return
		}
		var proof fabricmsp.CommitmentProof
		if err := gogoproto.Unmarshal(proofBz, &proof); err != nil {
			out <- &core.HeaderOrError{Error: err}
			return
		}
		chHeader := fabricmsp.ChaincodeHeader{Sequence: seq, Proof: proof}
		out <- &core.HeaderOrError{Header: fabricmsp.NewHeader(&chHeader, nil, nil)}
	}()
	return out, nil
}

// CheckRefreshRequired devolve sempre false: o fabric-msp não expira, então
// nunca é preciso atualizar o client só para mantê-lo vivo.
func (pr *Prover) CheckRefreshRequired(ctx context.Context, counterparty core.ChainInfoICS02Querier) (bool, error) {
	return false, nil
}

// ProveState gera a prova de um caminho (ProveCommitment) e confere que o
// valor provado é o esperado.
func (pr *Prover) ProveState(ctx core.QueryContext, path string, value []byte) ([]byte, clienttypes.Height, error) {
	got, proofBz, height, err := pr.chain.proveAndQuery(path)
	if err != nil {
		return nil, clienttypes.Height{}, err
	}
	if string(got) != string(value) {
		return nil, clienttypes.Height{}, fmt.Errorf("fabric: ProveState value mismatch at path %q", path)
	}
	return proofBz, height, nil
}

// ProveHostConsensusState devolve nil: este light client não usa a prova do
// próprio consensus state.
func (pr *Prover) ProveHostConsensusState(ctx core.QueryContext, height exported.Height, consensusState exported.ConsensusState) ([]byte, error) {
	return nil, nil
}

// currentChaincodeHeader lê a sequência atual e monta um ChaincodeHeader sem
// prova.
func (pr *Prover) currentChaincodeHeader() (*fabricmsp.ChaincodeHeader, error) {
	value, timestamp, err := pr.chain.querySequence()
	if err != nil {
		return nil, err
	}
	ch := fabricmsp.NewChaincodeHeader(value, timestamp)
	return &ch, nil
}

// loadMSPInfos lê do disco o MSPConfig (e a política, se houver) de cada org
// da config.
func (pr *Prover) loadMSPInfos() (fabricmsp.MSPInfos, error) {
	infos := make([]fabricmsp.MSPInfo, 0, len(pr.chain.config.MspInfos))
	for _, m := range pr.chain.config.MspInfos {
		configBz, err := os.ReadFile(m.ConfigPath)
		if err != nil {
			return fabricmsp.MSPInfos{}, fmt.Errorf("fabric: failed to read msp config_path for %s: %w", m.MspId, err)
		}
		var policyBz []byte
		if m.PolicyPath != "" {
			policyBz, err = os.ReadFile(m.PolicyPath)
			if err != nil {
				return fabricmsp.MSPInfos{}, fmt.Errorf("fabric: failed to read msp policy_path for %s: %w", m.MspId, err)
			}
		}
		infos = append(infos, fabricmsp.NewMSPInfo(m.MspId, configBz, policyBz))
	}
	return fabricmsp.NewMSPInfos(infos), nil
}

// loadChaincodeInfo lê do disco as políticas de endosso e de IBC e monta o
// ChaincodeInfo do cc_ibc.
func (pr *Prover) loadChaincodeInfo() (fabricmsp.ChaincodeInfo, error) {
	cc := pr.chain.config.ChaincodeInfo
	if cc == nil {
		return fabricmsp.ChaincodeInfo{}, fmt.Errorf("fabric: chaincode_info is required in ChainConfig")
	}
	endorsementPolicy, err := os.ReadFile(cc.EndorsementPolicyPath)
	if err != nil {
		return fabricmsp.ChaincodeInfo{}, fmt.Errorf("fabric: failed to read endorsement_policy_path: %w", err)
	}
	ibcPolicy, err := os.ReadFile(cc.IbcPolicyPath)
	if err != nil {
		return fabricmsp.ChaincodeInfo{}, fmt.Errorf("fabric: failed to read ibc_policy_path: %w", err)
	}
	ccID := fabricmsp.NewChaincodeID(cc.Path, cc.Name, cc.Version)
	return fabricmsp.NewChaincodeInfo(pr.chain.config.ChannelId, ccID, endorsementPolicy, ibcPolicy), nil
}
