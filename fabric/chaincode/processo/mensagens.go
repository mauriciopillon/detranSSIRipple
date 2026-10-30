package processo

import (
	"encoding/json"
	"fmt"
)

// ============== AuthN/Z ==============

// formatos de prova aceitos no pedido;
const FORMATO_ANONCREDS = "ANONCREDS"

// Fabric -> Indy: pede ao DetranVerifier que confira os DIDs das partes e as CredDefs
// das provas ja verificadas pelo servico do Detran fora da chain
type ConsultaPartes struct {
	PedidoID string   `json:"pedidoID"`
	Formato  string   `json:"formato"`
	DIDs     []string `json:"dids"`
	CredDefs []string `json:"credDefs"` // ids das CredDefs na indy_besu
}

// ack do DetranVerifier para o ConsultaPartes
type RespostaConsulta struct {
	Ok     bool     `json:"ok"`
	Motivo string   `json:"motivo"`
	Hashes []string `json:"hashes"` // keccak256 dos ids das CredDefs, na ordem pedida; vazio na recusa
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
