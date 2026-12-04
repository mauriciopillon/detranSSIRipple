/*
Pagamento pela XRPLEVM, sem vinculo com veiculo ou frontend.

EnviarPagamento(canal, vp, timeoutNs) envia a VP pela porta fabric-events.
ConsultarPagamento(idPedido) le o ack e devolve o resultado EVM, quando existir.

Usa o app de mensagens existente: mesmas capabilities, autorizacao por porta
e AckStore. A identidade Fabric identifica quem enviou; quem autoriza o debito
e a assinatura Ethereum, verificada somente na XRPLEVM.
*/
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"

	channeltypes "github.com/cosmos/ibc-go/v8/modules/core/04-channel/types"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
	"github.com/rianvalcanaia/cc_ibc/internal/fabricstore"
	"github.com/rianvalcanaia/cc_ibc/internal/ibcadapter"
)

// registroPagamento fica no WorldState. O digest impede substituir a transacao
// de um id_pedido ja enviado, inclusive depois de um erro ou timeout.
type registroPagamento struct {
	IDPedido   string `json:"id_pedido"`
	Identidade string `json:"identidade"`
	Canal      string `json:"canal"`
	Sequencia  uint64 `json:"sequencia"`
	Digest     string `json:"digest"`
}

// consultaPagamento separa entrega IBC (estado) de execucao EVM (resultado).
type consultaPagamento struct {
	IDPedido  string                         `json:"id_pedido"`
	Porta     string                         `json:"porta"`
	Canal     string                         `json:"canal"`
	Sequencia uint64                         `json:"sequencia"`
	Estado    ibcadapter.EstadoAck           `json:"estado"`
	Resultado *ibcadapter.ResultadoPagamento `json:"resultado,omitempty"`
	ErroIBC   string                         `json:"erro_ibc,omitempty"`
}

func chavePagamento(id string) string { return "pagamento/" + id }

// EnviarPagamento exige a mesma autorizacao do SendPacket. Para envio direto,
// o administrador deve incluir cc_ibc nos remetentes da porta fabric-events.
// timeoutTimestamp e o prazo de transporte IBC em nanossegundos Unix.
func (s *SmartContract) EnviarPagamento(ctx contractapi.TransactionContextInterface, canal, vp string, timeoutTimestamp uint64) (string, error) {
	if err := exigirDetran(ctx); err != nil {
		return "", err
	}
	if err := exigirRemetente(ctx.GetStub(), ibcadapter.PortaPagamento); err != nil {
		return "", err
	}
	envelope, raw, err := ibcadapter.DecodificarVPPagamento([]byte(vp))
	if err != nil {
		return "", err
	}
	dados, err := ibcadapter.CodificarPacotePagamento(envelope)
	if err != nil {
		return "", err
	}
	identidade, err := ctx.GetClientIdentity().GetID()
	if err != nil {
		return "", fmt.Errorf("pagamento: erro ao ler identidade: %w", err)
	}
	digest := sha256.Sum256(raw)
	registro := registroPagamento{IDPedido: envelope.Pagamento.IDPedido, Identidade: identidade, Canal: canal, Digest: hex.EncodeToString(digest[:])}
	anterior, err := lerPagamento(ctx, registro.IDPedido)
	if err != nil {
		return "", err
	}
	if anterior != nil {
		consulta, err := consultarRegistroPagamento(ctx, *anterior)
		if err != nil {
			return "", err
		}
		if err := permitirReenvioPagamento(*anterior, registro, consulta); err != nil {
			return "", err
		}
	}
	// Usa o timestamp da proposta, igual em todos os endossantes, nao o relogio local.
	tempo, err := ctx.GetStub().GetTxTimestamp()
	if err != nil {
		return "", err
	}
	if tempo == nil || tempo.CheckValid() != nil || tempo.Seconds < 0 || tempo.Seconds > 9223372036 {
		return "", fmt.Errorf("pagamento: timestamp da proposta invalido")
	}
	agora := tempo.AsTime()
	if timeoutTimestamp == 0 || timeoutTimestamp <= uint64(agora.UnixNano()) {
		return "", fmt.Errorf("pagamento: timeout IBC deve estar no futuro")
	}
	k, sdkCtx := newKeeperEnvio(ctx.GetStub())
	sdkCtx = sdkCtx.WithBlockTime(agora)
	ch, found := k.ChannelKeeper.GetChannel(sdkCtx, ibcadapter.PortaPagamento, canal)
	if !found || ch.State != channeltypes.OPEN || ch.Ordering != channeltypes.UNORDERED || ch.Version != ibcadapter.VersaoPagamento || ch.Counterparty.PortId != ibcadapter.PortaPagamento {
		return "", fmt.Errorf("pagamento: exige canal OPEN/UNORDERED fabric-events / fabric-events-1")
	}
	seq, err := k.SendMensagem(sdkCtx, ibcadapter.PortaPagamento, canal, dados, timeoutTimestamp)
	if err != nil {
		return "", err
	}
	registro.Sequencia = seq
	bz, err := json.Marshal(registro)
	if err != nil {
		return "", err
	}
	if err := ctx.GetStub().PutState(chavePagamento(registro.IDPedido), bz); err != nil {
		return "", err
	}
	consulta := consultaPagamento{IDPedido: registro.IDPedido, Porta: ibcadapter.PortaPagamento, Canal: canal, Sequencia: seq, Estado: ibcadapter.AckPendente}
	bz, err = json.Marshal(consulta)
	if err != nil {
		return "", err
	}
	if err := ctx.GetStub().SetEvent("PagamentoEnviado", bz); err != nil {
		return "", err
	}
	return string(bz), nil
}

// ConsultarPagamento apenas le o registro e o AckStore; nao reenvia nem paga.
func (s *SmartContract) ConsultarPagamento(ctx contractapi.TransactionContextInterface, idPedido string) (string, error) {
	registro, err := lerPagamento(ctx, idPedido)
	if err != nil {
		return "", err
	}
	if registro == nil {
		return "", fmt.Errorf("pagamento: id_pedido nao encontrado")
	}
	consulta, err := consultarRegistroPagamento(ctx, *registro)
	if err != nil {
		return "", err
	}
	bz, err := json.Marshal(consulta)
	return string(bz), err
}

func lerPagamento(ctx contractapi.TransactionContextInterface, id string) (*registroPagamento, error) {
	if !ibcadapter.IDPagamentoValido(id) {
		return nil, fmt.Errorf("pagamento: id_pedido deve ser hash bytes32 minusculo nao nulo")
	}
	bz, err := ctx.GetStub().GetState(chavePagamento(id))
	if err != nil || bz == nil {
		return nil, err
	}
	var reg registroPagamento
	if err := json.Unmarshal(bz, &reg); err != nil {
		return nil, fmt.Errorf("pagamento: registro invalido: %w", err)
	}
	return &reg, nil
}

func consultarRegistroPagamento(ctx contractapi.TransactionContextInterface, reg registroPagamento) (consultaPagamento, error) {
	consulta := consultaPagamento{IDPedido: reg.IDPedido, Porta: ibcadapter.PortaPagamento, Canal: reg.Canal, Sequencia: reg.Sequencia}
	acks := ibcadapter.NewAckStore(fabricstore.NewFabricDB(ctx.GetStub()))
	ack, found, err := acks.Get(consulta.Porta, reg.Canal, reg.Sequencia)
	if err != nil {
		return consulta, err
	}
	if !found {
		return consulta, fmt.Errorf("pagamento: registro sem sequencia no AckStore")
	}
	consulta.Estado = ack.Estado
	switch ack.Estado {
	case ibcadapter.AckPendente, ibcadapter.AckTimeout:
		return consulta, nil
	case ibcadapter.AckRecebido:
		consulta.Resultado, consulta.ErroIBC, err = ibcadapter.DecodificarAckPagamento(ack.Ack, reg.IDPedido)
		return consulta, err
	default:
		return consulta, fmt.Errorf("pagamento: estado de entrega desconhecido")
	}
}

// permitirReenvioPagamento aceita so a mesma identidade, canal e transacao,
// depois de timeout, erro IBC ou rejeicao EVM. Execucao revertida nao e rejeicao.
func permitirReenvioPagamento(anterior, novo registroPagamento, consulta consultaPagamento) error {
	if anterior.IDPedido != novo.IDPedido || anterior.Identidade != novo.Identidade || anterior.Canal != novo.Canal || anterior.Digest != novo.Digest {
		return fmt.Errorf("pagamento: id_pedido pertence a outra identidade, canal ou transacao")
	}
	if consulta.Estado == ibcadapter.AckTimeout || (consulta.Estado == ibcadapter.AckRecebido && (consulta.ErroIBC != "" || consulta.Resultado != nil && consulta.Resultado.Status == "rejected")) {
		return nil
	}
	return fmt.Errorf("pagamento: transacao ja pendente ou executada")
}
