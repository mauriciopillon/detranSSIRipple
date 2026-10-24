/*
Validação e construção do módulo Fabric a partir do JSON de config
(relayer/configs/chains/fabric_detran.json).

O yui-relayer lê o JSON, abre cada bloco pelo "@type" e chama Validate e
Build: o ChainConfig vira a Chain (chain.go) e o ProverConfig vira o Prover
(prover.go).
*/
package fabric

import (
	"fmt"
	"strings"

	"github.com/hyperledger-labs/yui-relayer/core"
)

var (
	_ core.ChainConfig  = (*ChainConfig)(nil)
	_ core.ProverConfig = (*ProverConfig)(nil)
)

// isEmpty devolve true se a string está vazia ou só tem espaços.
func isEmpty(s string) bool { return strings.TrimSpace(s) == "" }

// Build cria a Chain com a config; a conexão com o gateway só é aberta no
// Init.
func (c ChainConfig) Build() (core.Chain, error) {
	return &Chain{config: c}, nil
}

// Validate confere os campos obrigatórios e junta todos os problemas numa
// mensagem só.
func (c ChainConfig) Validate() error {
	var errs []error
	req := func(name, v string) {
		if isEmpty(v) {
			errs = append(errs, fmt.Errorf("config attribute %q is empty", name))
		}
	}
	req("chain_id", c.ChainId)
	req("channel_id", c.ChannelId)
	req("chaincode_name", c.ChaincodeName)
	req("gateway_endpoint", c.GatewayEndpoint)
	req("msp_id", c.MspId)
	req("cert_path", c.CertPath)
	req("key_path", c.KeyPath)
	if len(c.MspInfos) == 0 {
		errs = append(errs, fmt.Errorf("config attribute \"msp_infos\" is empty"))
	}
	if c.ChaincodeInfo == nil {
		errs = append(errs, fmt.Errorf("config attribute \"chaincode_info\" is required"))
	}
	if c.AverageBlockTimeMsec == 0 {
		errs = append(errs, fmt.Errorf("config attribute \"average_block_time_msec\" is zero"))
	}
	return joinErrors(errs)
}

// Build cria o Prover ligado à Chain Fabric.
func (c ProverConfig) Build(chain core.Chain) (core.Prover, error) {
	fabChain, ok := chain.(*Chain)
	if !ok {
		return nil, fmt.Errorf("fabric: ProverConfig.Build expects a *fabric.Chain, got %T", chain)
	}
	return NewProver(fabChain, c), nil
}

// Validate exige trusting_period_sec e max_clock_drift_sec positivos.
func (c ProverConfig) Validate() error {
	if c.TrustingPeriodSec <= 0 {
		return fmt.Errorf("config attribute \"trusting_period_sec\" must be positive")
	}
	if c.MaxClockDriftSec <= 0 {
		return fmt.Errorf("config attribute \"max_clock_drift_sec\" must be positive")
	}
	return nil
}

// joinErrors junta vários erros numa mensagem só, separados por "; ".
func joinErrors(errs []error) error {
	if len(errs) == 0 {
		return nil
	}
	msgs := make([]string, len(errs))
	for i, e := range errs {
		msgs[i] = e.Error()
	}
	return fmt.Errorf("%s", strings.Join(msgs, "; "))
}
