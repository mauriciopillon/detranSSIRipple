package processo

import (
	"encoding/json"
	"fmt"
)

// ============== Execucao do contrato ==============

// Fabric -> Indy: pede ao DetranEmissor a nova CRLV do comprador e a revogacao
// da anterior
type SolicitaEmissaoCRLV struct {
	PedidoID     string `json:"pedidoID"`
	Placa        string `json:"placa"`
	DIDVendedor  string `json:"didVendedor"`
	DIDComprador string `json:"didComprador"`
	CRLVAnterior string `json:"crlvAnterior"` // id da CRLV vigente, a revogar
	CredDefCRLV  string `json:"credDefCRLV"`  // CredDef em que a nova CRLV e emitida
}

// ack do DetranEmissor, gravado depois que o emissor do Detran emite a CRLV
type RespostaEmissao struct {
	Ok          bool   `json:"ok"`
	Motivo      string `json:"motivo"`
	PedidoID    string `json:"pedidoID"`
	IDCRLV      string `json:"idCRLV"`      // id da nova CRLV
	HashCredDef string `json:"hashCredDef"` // keccak256 do id da CredDef da nova CRLV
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
