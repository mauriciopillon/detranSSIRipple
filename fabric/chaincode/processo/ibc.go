package processo

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
)

// Cliente do cc_ibc por C2C
//
// Interface do cc_ibc, app de mensagens, cc_ibc/mensagens.go:
//   SendPacket(porta, canal, dadosBase64, timeoutTimestampNs) -> sequencia
//   SendPackets(porta, canal, dadosJSON, timeoutTimestampNs) -> sequencias (csv)
//   QueryAck(porta, canal, sequencia) -> {"estado": PENDENTE|ACK|TIMEOUT, "ack": base64}

const CC_IBC = "cc_ibc"

type EstadoAck string

const (
	ACK_PENDENTE EstadoAck = "PENDENTE"
	ACK_RECEBIDO EstadoAck = "ACK"
	ACK_TIMEOUT  EstadoAck = "TIMEOUT"
)

type ResultadoAck struct {
	Estado EstadoAck `json:"estado"`
	Ack    []byte    `json:"ack"` // base64 no JSON; preenchido so em ACK
}

// EnviarPacote envia dados por IBC e devolve a sequencia do pacote.
func EnviarPacote(
	ctx contractapi.TransactionContextInterface,
	porta,
	canal string,
	dados []byte,
	timeoutSeg uint64,
) (uint64, error) {
	agora, err := TempoTransacao(ctx)
	if err != nil {
		return 0, err
	}
	timeoutNs := uint64(agora.Unix()+int64(timeoutSeg)) * 1_000_000_000

	resp, err := Invocar(ctx, CC_IBC, "SendPacket", porta, canal, base64.StdEncoding.EncodeToString(dados), strconv.FormatUint(timeoutNs, 10))
	if err != nil {
		return 0, err
	}
	seq, err := strconv.ParseUint(string(resp), 10, 64)
	if err != nil {
		return 0, fmt.Errorf("sequencia invalida devolvida pelo cc_ibc: %q", resp)
	}
	return seq, nil
}

// EnviarPacotes envia varios pacotes pelo mesmo canal numa chamada so ao
// cc_ibc e devolve as sequencias na ordem de dados. Dois EnviarPacote na mesma
// transacao sairiam com a mesma sequencia (o GetState nao ve as escritas da
// propria tx entre chamadas C2C).
func EnviarPacotes(
	ctx contractapi.TransactionContextInterface,
	porta,
	canal string,
	dados [][]byte,
	timeoutSeg uint64,
) ([]uint64, error) {
	agora, err := TempoTransacao(ctx)
	if err != nil {
		return nil, err
	}
	timeoutNs := uint64(agora.Unix()+int64(timeoutSeg)) * 1_000_000_000

	lista := make([]string, len(dados))
	for i, d := range dados {
		lista[i] = base64.StdEncoding.EncodeToString(d)
	}
	listaJSON, err := json.Marshal(lista)
	if err != nil {
		return nil, err
	}
	resp, err := Invocar(ctx, CC_IBC, "SendPackets", porta, canal, string(listaJSON), strconv.FormatUint(timeoutNs, 10))
	if err != nil {
		return nil, err
	}
	partes := strings.Split(string(resp), ",")
	if len(partes) != len(dados) {
		return nil, fmt.Errorf("o cc_ibc devolveu %d sequencias para %d pacotes", len(partes), len(dados))
	}
	seqs := make([]uint64, len(partes))
	for i, parte := range partes {
		seqs[i], err = strconv.ParseUint(parte, 10, 64)
		if err != nil {
			return nil, fmt.Errorf("sequencia invalida devolvida pelo cc_ibc: %q", resp)
		}
	}
	return seqs, nil
}

// ConsultarAck le o resultado de um pacote enviado: PENDENTE, ACK (com os bytes) ou TIMEOUT
func ConsultarAck(
	ctx contractapi.TransactionContextInterface,
	porta,
	canal string,
	seq uint64,
) (ResultadoAck, error) {
	var res ResultadoAck
	resp, err := Invocar(ctx, CC_IBC, "QueryAck", porta, canal, strconv.FormatUint(seq, 10))
	if err != nil {
		return res, err
	}
	if err := json.Unmarshal(resp, &res); err != nil {
		return res, fmt.Errorf("resposta invalida do QueryAck: %v", err)
	}
	switch res.Estado {
	case ACK_PENDENTE, ACK_RECEBIDO, ACK_TIMEOUT:
		return res, nil
	}
	return res, fmt.Errorf("estado de ack desconhecido: %q", res.Estado)
}

// Invocar chama uma funcao de outro chaincode do mesmo channel (C2C, mesma transacao).
func Invocar(
	ctx contractapi.TransactionContextInterface,
	chaincode,
	funcao string,
	args ...string, // permite passar 0 ou mais argumentos
) ([]byte, error) {
	argsByte := make([][]byte, 0, len(args)+1)
	argsByte = append(argsByte, []byte(funcao))
	for _, a := range args {
		argsByte = append(argsByte, []byte(a))
	}

	resp := ctx.GetStub().InvokeChaincode(chaincode, argsByte, "")
	if resp.Status >= 400 {
		return nil, fmt.Errorf("%s.%s: %s", chaincode, funcao, resp.Message)
	}
	return resp.Payload, nil
}
