package main

import (
	"encoding/hex"

	"golang.org/x/crypto/sha3"
)

// Pagamento do pedido na XRPLEVM, pelo cc_ibc (porta fabric-events).

// id do pagamento: keccak256 do id textual do pedido
func idPagamento(pedidoID string) string {
	h := sha3.NewLegacyKeccak256()
	h.Write([]byte(pedidoID))
	return "0x" + hex.EncodeToString(h.Sum(nil))
}
