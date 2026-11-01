package processo

import (
	"encoding/json"
	"fmt"
)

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
