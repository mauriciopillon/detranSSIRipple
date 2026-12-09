package main

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
	"github.com/rianvalcanaia/cc_ibc/internal/fabricstore"
	"github.com/rianvalcanaia/cc_ibc/internal/ibcadapter"
)

// TestPagamentoReenvio nao permite trocar a transacao nem repetir uma execucao.
func TestPagamentoReenvio(t *testing.T) {
	antigo := registroPagamento{IDPedido: "id", Identidade: "detran", Canal: "channel-0", Sequencia: 1, Digest: "tx"}
	novo := antigo
	novo.Sequencia = 0
	for _, estado := range []ibcadapter.EstadoAck{ibcadapter.AckPendente, ibcadapter.AckRecebido} {
		if permitirReenvioPagamento(antigo, novo, consultaPagamento{Estado: estado}) == nil {
			t.Fatal("reenvio sem falha aceito")
		}
	}
	for _, status := range []string{"success", "reverted"} {
		if permitirReenvioPagamento(antigo, novo, consultaPagamento{Estado: ibcadapter.AckRecebido, Resultado: &ibcadapter.ResultadoPagamento{Status: status}}) == nil {
			t.Fatal("execucao repetida")
		}
	}
	for _, consulta := range []consultaPagamento{
		{Estado: ibcadapter.AckTimeout},
		{Estado: ibcadapter.AckRecebido, ErroIBC: "erro"},
		{Estado: ibcadapter.AckRecebido, Resultado: &ibcadapter.ResultadoPagamento{Status: "rejected"}},
	} {
		if err := permitirReenvioPagamento(antigo, novo, consulta); err != nil {
			t.Fatal(err)
		}
		for _, alterar := range []func(*registroPagamento){
			func(r *registroPagamento) { r.Identidade = "outro" },
			func(r *registroPagamento) { r.Canal = "channel-1" },
			func(r *registroPagamento) { r.Digest = "outra-tx" },
		} {
			r := novo
			alterar(&r)
			if permitirReenvioPagamento(antigo, r, consulta) == nil {
				t.Fatal("substituicao de envio aceita")
			}
		}
	}
}

// stubPagamento implementa somente o WorldState usado na consulta.
// PutState separado permite conferir que ConsultarPagamento nao escreve.
type stubPagamento struct {
	shim.ChaincodeStubInterface
	estado   map[string][]byte
	escritas int
}

func (s *stubPagamento) GetState(chave string) ([]byte, error) { return s.estado[chave], nil }
func (s *stubPagamento) PutState(chave string, valor []byte) error {
	s.escritas++
	s.estado[chave] = valor
	return nil
}

// TestPagamentoConsulta le a ultima tentativa sem reenviar ou mudar o ledger.
func TestPagamentoConsulta(t *testing.T) {
	stub := &stubPagamento{estado: map[string][]byte{}}
	ctx := &contractapi.TransactionContext{}
	ctx.SetStub(stub)
	id := "0x" + strings.Repeat("11", 32)
	reg := registroPagamento{IDPedido: id, Canal: "channel-4", Sequencia: 2, Digest: "tx"}
	bz, _ := json.Marshal(reg)
	stub.estado[chavePagamento(id)] = bz
	acks := ibcadapter.NewAckStore(fabricstore.NewFabricDB(stub))
	for _, estado := range []ibcadapter.EstadoAck{ibcadapter.AckPendente, ibcadapter.AckTimeout, ibcadapter.AckRecebido} {
		ack := ibcadapter.RegistroAck{Estado: estado}
		if estado == ibcadapter.AckRecebido {
			res, _ := json.Marshal(ibcadapter.ResultadoPagamento{IDPedido: id, Status: "success", Hash: "0x" + strings.Repeat("22", 32), GasUsado: 30000})
			ack.Ack, _ = json.Marshal(map[string][]byte{"result": res})
		}
		if err := acks.Put(ibcadapter.PortaPagamento, reg.Canal, reg.Sequencia, ack); err != nil {
			t.Fatal(err)
		}
		antes := stub.escritas
		out, err := (&SmartContract{}).ConsultarPagamento(ctx, id)
		if err != nil {
			t.Fatal(err)
		}
		var consulta consultaPagamento
		if err := json.Unmarshal([]byte(out), &consulta); err != nil {
			t.Fatal(err)
		}
		if stub.escritas != antes || consulta.Estado != estado || consulta.Sequencia != 2 {
			t.Fatal("consulta alterou estado ou leu tentativa incorreta")
		}
		if estado == ibcadapter.AckRecebido && (consulta.Resultado == nil || consulta.Resultado.Status != "success") {
			t.Fatal("resultado EVM ausente")
		}
	}
	if _, err := (&SmartContract{}).ConsultarPagamento(ctx, "id-invalido"); err == nil {
		t.Fatal("ID invalido aceito")
	}
}

func vpComID(b string) string {
	return `{"@context":["https://www.w3.org/ns/credentials/v2"],"type":["VerifiablePresentation"],"payment":{"id_pedido":"0x` + strings.Repeat(b, 32) + `","raw_transaction":"0xff"}}`
}

// TestPagamentosIDsUnicos: o lote nao leva o mesmo id_pedido duas vezes (a
// segunda VP nao veria o registro gravado pela primeira) nem VP invalida.
func TestPagamentosIDsUnicos(t *testing.T) {
	if err := exigirIDsUnicos([]string{vpComID("11"), vpComID("22"), vpComID("33")}); err != nil {
		t.Fatal(err)
	}
	if err := exigirIDsUnicos([]string{vpComID("11"), vpComID("22"), vpComID("11")}); err == nil || !strings.Contains(err.Error(), "repetido") {
		t.Fatalf("id repetido aceito: %v", err)
	}
	if err := exigirIDsUnicos([]string{vpComID("11"), "{}"}); err == nil || !strings.Contains(err.Error(), "VP 1") {
		t.Fatalf("VP invalida aceita: %v", err)
	}
}

// TestPagamentosListaInvalida: lista que nao e JSON, vazia ou maior que o
// limite e recusada antes de qualquer leitura ou escrita.
func TestPagamentosListaInvalida(t *testing.T) {
	stub := &stubPagamento{estado: map[string][]byte{}}
	ctx := &contractapi.TransactionContext{}
	ctx.SetStub(stub)
	grande, _ := json.Marshal(make([]string, maxPagamentosLote+1))
	for _, lista := range []string{"", "nao e json", "[]", string(grande)} {
		if _, err := (&SmartContract{}).EnviarPagamentos(ctx, "channel-0", lista, 1); err == nil {
			t.Fatalf("lista %.20q aceita", lista)
		}
	}
	if stub.escritas != 0 {
		t.Fatal("lista invalida escreveu no ledger")
	}
}
