/*
Transacoes do app de mensagens, chamadas pelos chaincodes do processo por C2C.

	BindPortaMensagens(porta, remetentes)            so o Detran
	SendPacket(porta, canal, dadosBase64, timeoutNs) -> sequencia
	SendPackets(porta, canal, dadosJSON, timeoutNs)  -> sequencias (csv)
	QueryAck(porta, canal, sequencia)                -> {"estado", "ack"}
*/
package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"slices"
	"strings"

	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
	"github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"github.com/rianvalcanaia/cc_ibc/internal/fabricstore"
	"github.com/rianvalcanaia/cc_ibc/internal/ibcadapter"
	"google.golang.org/protobuf/proto"
)

// MSP da org do Detran, a mesma do processo.ExigirDetran
const mspDetran = "DetranMSP"

// remetentesKey monta a chave msgapp/remetentes/<porta>.
func remetentesKey(porta string) string {
	return "msgapp/remetentes/" + porta
}

// BindPortaMensagens liga a porta ao app de mensagens e grava os chaincodes
// que podem enviar por ela. Pode ser chamada de novo para trocar a lista.
func (s *SmartContract) BindPortaMensagens(ctx contractapi.TransactionContextInterface, porta, remetentes string) error {
	if err := exigirDetran(ctx); err != nil {
		return err
	}
	lista := parseLista(remetentes)
	if len(lista) == 0 {
		return fmt.Errorf("cc_ibc: lista de remetentes vazia")
	}
	k, sdkCtx := newKeeper(ctx.GetStub())
	if err := k.BindMessagePort(sdkCtx, porta); err != nil {
		return err
	}
	bz, err := json.Marshal(lista)
	if err != nil {
		return err
	}
	return ctx.GetStub().PutState(remetentesKey(porta), bz)
}

// SendPacket envia dadosBase64 pelo canal de mensagens e devolve a sequencia
// do pacote. timeoutTimestamp em nanossegundos (Unix).
func (s *SmartContract) SendPacket(ctx contractapi.TransactionContextInterface, porta, canal, dadosBase64 string, timeoutTimestamp uint64) (string, error) {
	if err := exigirDetran(ctx); err != nil {
		return "", err
	}
	if err := exigirRemetente(ctx.GetStub(), porta); err != nil {
		return "", err
	}
	dados, err := base64.StdEncoding.DecodeString(dadosBase64)
	if err != nil {
		return "", fmt.Errorf("cc_ibc: dados em base64 invalidos: %w", err)
	}
	k, sdkCtx := newKeeperEnvio(ctx.GetStub())
	seq, err := k.SendMensagem(sdkCtx, porta, canal, dados, timeoutTimestamp)
	if err != nil {
		return "", err
	}
	return fmt.Sprint(seq), nil
}

// maxPacotesLote limita os pacotes de um SendPackets (tamanho da tx e do
// endosso).
const maxPacotesLote = 64

// SendPackets envia varios pacotes pelo mesmo canal numa transacao e devolve
// as sequencias, separadas por virgula, na ordem de dadosJSON (lista JSON de
// dados em base64). Tem de ser uma chamada so: o GetState do Fabric nao ve as
// escritas da propria transacao entre chamadas C2C, e dois SendPacket na mesma
// tx leriam a mesma nextSequenceSend; aqui o keeper e um so e le a sequencia
// gravada pelo pacote anterior.
func (s *SmartContract) SendPackets(ctx contractapi.TransactionContextInterface, porta, canal, dadosJSON string, timeoutTimestamp uint64) (string, error) {
	if err := exigirDetran(ctx); err != nil {
		return "", err
	}
	if err := exigirRemetente(ctx.GetStub(), porta); err != nil {
		return "", err
	}
	var lista []string
	if err := json.Unmarshal([]byte(dadosJSON), &lista); err != nil {
		return "", fmt.Errorf("cc_ibc: lista de dados invalida: %w", err)
	}
	if len(lista) == 0 || len(lista) > maxPacotesLote {
		return "", fmt.Errorf("cc_ibc: o lote deve ter de 1 a %d pacotes, veio com %d", maxPacotesLote, len(lista))
	}
	k, sdkCtx := newKeeperEnvio(ctx.GetStub())
	seqs := make([]string, 0, len(lista))
	for i, item := range lista {
		dados, err := base64.StdEncoding.DecodeString(item)
		if err != nil {
			return "", fmt.Errorf("cc_ibc: dados %d em base64 invalidos: %w", i, err)
		}
		seq, err := k.SendMensagem(sdkCtx, porta, canal, dados, timeoutTimestamp)
		if err != nil {
			return "", err
		}
		seqs = append(seqs, fmt.Sprint(seq))
	}
	return strings.Join(seqs, ","), nil
}

// QueryAck devolve, em JSON, o estado do pacote (PENDENTE, ACK ou TIMEOUT) e,
// em ACK, os bytes do ack em base64. Le so o AckStore, sem montar o keeper: o
// newKeeper le a sequencia do Fabric, e quem consulta o ack (o
// ConcluirTransferencia) entraria em conflito MVCC com o AdvanceSequence dos
// relayers no mesmo bloco.
func (s *SmartContract) QueryAck(ctx contractapi.TransactionContextInterface, porta, canal string, sequencia uint64) (string, error) {
	acks := ibcadapter.NewAckStore(fabricstore.NewFabricDB(ctx.GetStub()))
	reg, found, err := acks.Get(porta, canal, sequencia)
	if err != nil {
		return "", err
	}
	if !found {
		return "", fmt.Errorf("cc_ibc: nenhuma mensagem enviada em %s/%s/%d", porta, canal, sequencia)
	}
	bz, err := json.Marshal(&reg)
	if err != nil {
		return "", err
	}
	return string(bz), nil
}

// exigirRemetente confere se o chaincode que iniciou a transacao pode enviar
// pela porta.
func exigirRemetente(stub shim.ChaincodeStubInterface, porta string) error {
	bz, err := stub.GetState(remetentesKey(porta))
	if err != nil {
		return err
	}
	if bz == nil {
		return fmt.Errorf("cc_ibc: porta %s nao e uma porta de mensagens", porta)
	}
	var lista []string
	if err := json.Unmarshal(bz, &lista); err != nil {
		return err
	}
	sp, err := stub.GetSignedProposal()
	if err != nil {
		return err
	}
	chamado, err := chaincodeDaProposta(sp)
	if err != nil {
		return err
	}
	if !slices.Contains(lista, chamado) {
		return fmt.Errorf("NAO_AUTORIZADO: %s nao pode enviar pela porta %s", chamado, porta)
	}
	return nil
}

// chaincodeDaProposta devolve o nome do chaincode chamado na proposta. Num
// C2C o cc_ibc recebe a proposta original, entao e o chaincode que chamou.
func chaincodeDaProposta(sp *peer.SignedProposal) (string, error) {
	if sp == nil {
		return "", fmt.Errorf("cc_ibc: proposta ausente")
	}
	var prop peer.Proposal
	if err := proto.Unmarshal(sp.ProposalBytes, &prop); err != nil {
		return "", fmt.Errorf("cc_ibc: proposta invalida: %w", err)
	}
	var payload peer.ChaincodeProposalPayload
	if err := proto.Unmarshal(prop.Payload, &payload); err != nil {
		return "", fmt.Errorf("cc_ibc: payload da proposta invalido: %w", err)
	}
	var spec peer.ChaincodeInvocationSpec
	if err := proto.Unmarshal(payload.Input, &spec); err != nil {
		return "", fmt.Errorf("cc_ibc: invocacao da proposta invalida: %w", err)
	}
	nome := spec.GetChaincodeSpec().GetChaincodeId().GetName()
	if nome == "" {
		return "", fmt.Errorf("cc_ibc: proposta sem nome de chaincode")
	}
	return nome, nil
}

// exigirDetran aceita o atributo papel=detran ou um admin da DetranMSP (mesma
// regra do processo.ExigirDetran, repetida para o cc_ibc nao depender do
// modulo processo).
func exigirDetran(ctx contractapi.TransactionContextInterface) error {
	id := ctx.GetClientIdentity()
	if valor, ok, err := id.GetAttributeValue("papel"); err == nil && ok && valor == "detran" {
		return nil
	}
	msp, err := id.GetMSPID()
	if err != nil {
		return fmt.Errorf("NAO_AUTORIZADO: erro ao ler o MSP de quem chamou: %v", err)
	}
	cert, err := id.GetX509Certificate()
	if err != nil {
		return fmt.Errorf("NAO_AUTORIZADO: erro ao ler o certificado de quem chamou: %v", err)
	}
	if msp == mspDetran && slices.Contains(cert.Subject.OrganizationalUnit, "admin") {
		return nil
	}
	return fmt.Errorf("NAO_AUTORIZADO: exige o atributo papel=detran ou um admin da %s", mspDetran)
}

// parseLista separa uma lista por virgula, sem espacos e sem itens vazios.
func parseLista(csv string) []string {
	var lista []string
	for _, item := range strings.Split(csv, ",") {
		if item = strings.TrimSpace(item); item != "" {
			lista = append(lista, item)
		}
	}
	return lista
}
