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
	agora, err := TempoTransacao(ctx)
	if err != nil {
		return res, err
	}
	segundos := agora.Unix()
	// Cabe em int64 para manter o mesmo limite de UnixNano usado no cc_ibc.
	if segundos < 0 || segundos >= 9223372036 || timeoutSeg == 0 || timeoutSeg > uint64(9223372036-segundos) {
		return res, fmt.Errorf("pagamento: prazo de transporte invalido")
	}
	timeoutNs := (uint64(segundos) + timeoutSeg) * 1_000_000_000
	bz, err := Invocar(ctx, CC_IBC, "EnviarPagamento", canal, vp, strconv.FormatUint(timeoutNs, 10))
	if err != nil {
		return res, err
	}
	return decodificarPagamento(bz)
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
