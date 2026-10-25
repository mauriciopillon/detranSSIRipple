/*
Testes das regras de quem envia pelo app de mensagens: nome do chaincode lido
da proposta e lista de remetentes.
*/
package main

import (
	"slices"
	"testing"

	"github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"google.golang.org/protobuf/proto"
)

// propostaPara monta uma SignedProposal que invoca o chaincode informado.
func propostaPara(t *testing.T, chaincode string) *peer.SignedProposal {
	t.Helper()
	spec, err := proto.Marshal(&peer.ChaincodeInvocationSpec{
		ChaincodeSpec: &peer.ChaincodeSpec{
			ChaincodeId: &peer.ChaincodeID{Name: chaincode},
			Input:       &peer.ChaincodeInput{Args: [][]byte{[]byte("SolicitarTransferencia")}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	payload, err := proto.Marshal(&peer.ChaincodeProposalPayload{Input: spec})
	if err != nil {
		t.Fatal(err)
	}
	prop, err := proto.Marshal(&peer.Proposal{Payload: payload})
	if err != nil {
		t.Fatal(err)
	}
	return &peer.SignedProposal{ProposalBytes: prop}
}

// TestChaincodeDaProposta le o chaincode chamado (num C2C, quem chamou o cc_ibc).
func TestChaincodeDaProposta(t *testing.T) {
	for _, cc := range []string{"cc_transferencia", "cc_ibc"} {
		nome, err := chaincodeDaProposta(propostaPara(t, cc))
		if err != nil || nome != cc {
			t.Fatalf("esperava %s, veio %q (err=%v)", cc, nome, err)
		}
	}
}

// TestChaincodeDaPropostaInvalida recusa proposta ausente, corrompida ou sem nome.
func TestChaincodeDaPropostaInvalida(t *testing.T) {
	casos := map[string]*peer.SignedProposal{
		"ausente":    nil,
		"corrompida": {ProposalBytes: []byte{0xff, 0xff}},
		"sem nome":   propostaPara(t, ""),
	}
	for nome, sp := range casos {
		if _, err := chaincodeDaProposta(sp); err == nil {
			t.Fatalf("%s: esperava erro", nome)
		}
	}
}

// TestParseLista tira espacos e itens vazios da lista de remetentes.
func TestParseLista(t *testing.T) {
	got := parseLista(" cc_transferencia, ,cc_ibc ,")
	if !slices.Equal(got, []string{"cc_transferencia", "cc_ibc"}) {
		t.Fatalf("lista inesperada: %v", got)
	}
	if got := parseLista(" , "); len(got) != 0 {
		t.Fatalf("esperava lista vazia, veio %v", got)
	}
}
