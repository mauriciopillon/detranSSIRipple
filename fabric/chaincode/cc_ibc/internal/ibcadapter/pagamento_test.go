package ibcadapter_test

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"

	"github.com/rianvalcanaia/cc_ibc/internal/ibcadapter"
)

func vpPagamentoTeste() string {
	return `{"@context":["https://www.w3.org/ns/credentials/v2"],"type":["VerifiablePresentation"],"payment":{"id_pedido":"0x` + strings.Repeat("11", 32) + `","raw_transaction":"0xff"}}`
}

// TestPagamentoVP confere apenas a estrutura; 0xff nao e uma transacao EVM
// valida e cabe a XRPLEVM rejeita-la, nao ao Fabric verificar sua assinatura.
func TestPagamentoVP(t *testing.T) {
	raw := vpPagamentoTeste()
	vp, tx, err := ibcadapter.DecodificarVPPagamento([]byte(raw))
	if err != nil || len(tx) != 1 || tx[0] != 255 {
		t.Fatalf("VP: %v", err)
	}
	bz, err := ibcadapter.CodificarPacotePagamento(vp)
	if err != nil {
		t.Fatal(err)
	}
	var pacote ibcadapter.PacotePagamento
	if err := json.Unmarshal(bz, &pacote); err != nil {
		t.Fatal(err)
	}
	if pacote.Origem != "fabric_detran" || pacote.Versao != 3 || pacote.Acao != "executeTransaction" || pacote.IDPedido != vp.Pagamento.IDPedido {
		t.Fatalf("pacote inesperado: %+v", pacote)
	}
	for _, invalida := range []string{
		raw + `{}`,
		strings.Replace(raw, `"raw_transaction":`, `"raw_transaction":"0xff","RAW_TRANSACTION":`, 1),
		strings.Replace(raw, `"payment":`, `"extra":1,"payment":`, 1),
		strings.Replace(raw, strings.Repeat("11", 32), strings.Repeat("00", 32), 1),
		strings.Replace(raw, `"0xff"`, `"ff"`, 1),
		strings.Replace(raw, `"0xff"`, `"0x`+strings.Repeat("ff", 4097)+`"`, 1),
		strings.Repeat(" ", 10001),
	} {
		if _, _, err := ibcadapter.DecodificarVPPagamento([]byte(invalida)); err == nil {
			t.Fatal("VP invalida aceita")
		}
	}
}

func ackPagamentoTeste(id, status string) []byte {
	res, _ := json.Marshal(ibcadapter.ResultadoPagamento{IDPedido: id, Status: status, Hash: "0x" + strings.Repeat("22", 32)})
	bz, _ := json.Marshal(map[string]string{"result": base64.StdEncoding.EncodeToString(res)})
	return bz
}

// TestPagamentoAck distingue falha IBC, rejeicao, reversao e pagamento executado.
func TestPagamentoAck(t *testing.T) {
	id := "0x" + strings.Repeat("11", 32)
	for _, status := range []string{"success", "reverted", "rejected"} {
		res, erroIBC, err := ibcadapter.DecodificarAckPagamento(ackPagamentoTeste(id, status), id)
		if err != nil || erroIBC != "" || res == nil || res.Status != status {
			t.Fatalf("%s: %+v %v", status, res, err)
		}
	}
	res, erroIBC, err := ibcadapter.DecodificarAckPagamento([]byte(`{"error":"client nao autorizado"}`), id)
	if err != nil || res != nil || erroIBC == "" {
		t.Fatal("erro IBC nao separado do resultado EVM")
	}
	for _, ack := range [][]byte{
		ackPagamentoTeste("0x"+strings.Repeat("33", 32), "success"),
		ackPagamentoTeste(id, "desconhecido"),
		[]byte(`{"result":"AQ=="}`),
		[]byte(`{"error":"erro","result":"AQ=="}`),
		[]byte(`{"error":"erro","ERROR":"outro"}`),
	} {
		if _, _, err := ibcadapter.DecodificarAckPagamento(ack, id); err == nil {
			t.Fatal("ack invalido aceito")
		}
	}
}
