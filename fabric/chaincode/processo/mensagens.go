package processo

import (
	"encoding/json"
	"fmt"
)

// Mensagens IBC entre o Fabric e o Indy-Besu na etapa AuthN/Z. A codificacao (JSON)
// fica toda neste arquivo: trocar para ABI (proposta 15.5 do worklog) mexe so aqui.
// As mensagens de pagamento e de execucao entram quando essas etapas forem feitas.

// ============== AuthN/Z ==============

// Fabric -> Indy: pergunta o status dos DIDs e das VCs do pedido
type ConsultaPartes struct {
	PedidoID string   `json:"pedidoID"`
	DIDs     []string `json:"dids"`
	VCs      []string `json:"vcs"`
}

// ack do Indy para o ConsultaPartes
type RespostaConsulta struct {
	DIDs []StatusDID `json:"dids"`
	VCs  []StatusVC  `json:"vcs"`
	Erro string      `json:"erro"` // ack de erro do app do Indy (F3)
}

type StatusDID struct {
	DID     string `json:"did"`
	Ativo   bool   `json:"ativo"`
	HashDoc string `json:"hashDoc"` // keccak256 do documento como gravado no Indy
}

type StatusVC struct {
	ID      string `json:"id"`
	Ativa   bool   `json:"ativa"`   // false se revogada ou desconhecida
	Emissor string `json:"emissor"` // DID de quem emitiu
}

// ============== Codificacao ==============

// Codificacao das mensagens em json para enviar por IBC.
func Codificar(
	msg any,
) ([]byte, error) {
	bz, err := json.Marshal(msg)
	if err != nil {
		return nil, fmt.Errorf("erro ao codificar mensagem IBC: %v", err)
	}
	return bz, nil
}

// Decodificar decodifica uma mensagem IBC em json para a struct apropriada
func Decodificar(
	bz []byte,
	msg any,
) error {
	if err := json.Unmarshal(bz, msg); err != nil {
		return fmt.Errorf("erro ao decodificar mensagem IBC: %v", err)
	}
	return nil
}
