package processo

import (
	"encoding/json"
	"fmt"
	"strconv"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
)

// ResultadoPagamento espelha o resultado EVM devolvido pelo cc_ibc.
// ACK confirma a entrega; so status=success confirma a execucao do pagamento.
type ResultadoPagamento struct {
	IDPedido string `json:"id_pedido"`
	Status   string `json:"status"`
	Hash     string `json:"hash,omitempty"`
	Motivo   string `json:"reason,omitempty"`
	GasUsado uint64 `json:"gas_used,omitempty"`
}

// PagamentoIBC permite aos chaincodes do processo acompanhar um pagamento
// sem depender das implementacoes internas do cc_ibc.
type PagamentoIBC struct {
	IDPedido  string              `json:"id_pedido"`
	Porta     string              `json:"porta"`
	Canal     string              `json:"canal"`
	Sequencia uint64              `json:"sequencia"`
	Estado    EstadoAck           `json:"estado"`
	Resultado *ResultadoPagamento `json:"resultado,omitempty"`
	ErroIBC   string              `json:"erro_ibc,omitempty"`
}

// EnviarPagamento encaminha por C2C a VP pronta e devolve o registro de envio.
// O chaincode chamador precisa estar na lista de remetentes da porta.
// timeoutSeg e somente o prazo de transporte, nao a validade da assinatura EVM.
func EnviarPagamento(
	ctx contractapi.TransactionContextInterface,
	canal,
	vp string,
	timeoutSeg uint64,
) (PagamentoIBC, error) {
	var res PagamentoIBC
	timeoutNs, err := prazoPagamento(ctx, timeoutSeg)
	if err != nil {
		return res, err
	}
	bz, err := Invocar(ctx, CC_IBC, "EnviarPagamento", canal, vp, timeoutNs)
	if err != nil {
		return res, err
	}
	return decodificarPagamento(bz)
}

// EnviarPagamentos e o EnviarPagamento de varias VPs numa chamada so ao cc_ibc
// (sequencias seguidas no mesmo canal). Devolve os registros na ordem das VPs.
func EnviarPagamentos(
	ctx contractapi.TransactionContextInterface,
	canal string,
	vps []string,
	timeoutSeg uint64,
) ([]PagamentoIBC, error) {
	timeoutNs, err := prazoPagamento(ctx, timeoutSeg)
	if err != nil {
		return nil, err
	}
	lista, err := json.Marshal(vps)
	if err != nil {
		return nil, err
	}
	bz, err := Invocar(ctx, CC_IBC, "EnviarPagamentos", canal, string(lista), timeoutNs)
	if err != nil {
		return nil, err
	}
	var brutos []json.RawMessage
	if err := json.Unmarshal(bz, &brutos); err != nil {
		return nil, fmt.Errorf("pagamento: resposta invalida do cc_ibc: %w", err)
	}
	if len(brutos) != len(vps) {
		return nil, fmt.Errorf("pagamento: o cc_ibc devolveu %d registros para %d VPs", len(brutos), len(vps))
	}
	res := make([]PagamentoIBC, len(brutos))
	for i, b := range brutos {
		if res[i], err = decodificarPagamento(b); err != nil {
			return nil, err
		}
	}
	return res, nil
}

// prazoPagamento devolve o timeout do transporte em nanossegundos Unix (texto).
func prazoPagamento(ctx contractapi.TransactionContextInterface, timeoutSeg uint64) (string, error) {
	agora, err := TempoTransacao(ctx)
	if err != nil {
		return "", err
	}
	segundos := agora.Unix()
	// Cabe em int64 para manter o mesmo limite de UnixNano usado no cc_ibc.
	if segundos < 0 || segundos >= 9223372036 || timeoutSeg == 0 || timeoutSeg > uint64(9223372036-segundos) {
		return "", fmt.Errorf("pagamento: prazo de transporte invalido")
	}
	return strconv.FormatUint((uint64(segundos)+timeoutSeg)*1_000_000_000, 10), nil
}

// ConsultarPagamento consulta por C2C sem mudar o pedido ou reenviar a VP.
func ConsultarPagamento(
	ctx contractapi.TransactionContextInterface,
	idPedido string,
) (PagamentoIBC, error) {
	var res PagamentoIBC
	bz, err := Invocar(ctx, CC_IBC, "ConsultarPagamento", idPedido)
	if err != nil {
		return res, err
	}
	return decodificarPagamento(bz)
}

func decodificarPagamento(bz []byte) (PagamentoIBC, error) {
	var res PagamentoIBC
	if err := json.Unmarshal(bz, &res); err != nil {
		return res, fmt.Errorf("pagamento: resposta invalida do cc_ibc: %w", err)
	}
	if res.IDPedido == "" || res.Porta != "fabric-events" || res.Canal == "" || res.Sequencia == 0 {
		return res, fmt.Errorf("pagamento: registro incompleto devolvido pelo cc_ibc")
	}
	switch res.Estado {
	case ACK_PENDENTE, ACK_RECEBIDO, ACK_TIMEOUT:
		return res, nil
	default:
		return res, fmt.Errorf("pagamento: estado desconhecido devolvido pelo cc_ibc")
	}
}
