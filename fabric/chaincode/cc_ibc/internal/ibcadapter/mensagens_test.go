/*
Testes do app de mensagens: porta ligada ao modulo mensagens, channel aberto
pela ConnectionOpenInit + ChannelOpenInit reais (o estado OPEN e forcado, ja
que nao ha outra chain para dar as provas), envio, ack, timeout e eventos.
*/
package ibcadapter_test

import (
	"encoding/json"
	"testing"
	"time"

	sdk "github.com/cosmos/cosmos-sdk/types"

	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	connectiontypes "github.com/cosmos/ibc-go/v8/modules/core/03-connection/types"
	channeltypes "github.com/cosmos/ibc-go/v8/modules/core/04-channel/types"
	porttypes "github.com/cosmos/ibc-go/v8/modules/core/05-port/types"
	commitmenttypes "github.com/cosmos/ibc-go/v8/modules/core/23-commitment/types"
	ibctesting "github.com/cosmos/ibc-go/v8/testing"

	"github.com/rianvalcanaia/cc_ibc/internal/ibcadapter"
)

const (
	portaTeste  = "detran"
	versaoTeste = "mockapp-1"
)

type eventoEmitido struct {
	nome    string
	payload ibcadapter.EventoPacote
}

// cenarioMensagens monta o keeper com client, connection e um channel OPEN na
// porta detran, e captura os eventos emitidos.
type cenarioMensagens struct {
	k        *ibcadapter.Keeper
	ctx      sdk.Context
	canal    string
	timeout  uint64 // timestamp (ns) ainda no futuro para o client
	eventos  []eventoEmitido
	cbs      porttypes.IBCModule
	consTime time.Time
}

func novoCenarioMensagens(t *testing.T) *cenarioMensagens {
	t.Helper()
	c := &cenarioMensagens{}

	coord := ibctesting.NewCoordinator(t, 1)
	chain := coord.GetChain(ibctesting.GetChainID(1))

	k, ctx := newTestKeeper(t)
	// router de novo, agora capturando os eventos (o do newTestKeeper e sem emissor)
	k.SetupRouter(func(nome string, payload []byte) error {
		var ev ibcadapter.EventoPacote
		if err := json.Unmarshal(payload, &ev); err != nil {
			t.Fatalf("payload de evento invalido: %v", err)
		}
		c.eventos = append(c.eventos, eventoEmitido{nome: nome, payload: ev})
		return nil
	})
	k.InitCapabilities(ctx)
	if err := k.BindTransferPort(ctx); err != nil {
		t.Fatal(err)
	}

	header := chain.CurrentTMClientHeader()
	clientState, consensusState := newRealTendermintClientAndConsensusState(t, chain, header)
	ctx = ctx.WithBlockTime(header.GetTime())
	anyClientState, _ := clienttypes.PackClientState(clientState)
	anyConsState, _ := clienttypes.PackConsensusState(consensusState)
	if _, err := k.CreateClient(ctx, &clienttypes.MsgCreateClient{ClientState: anyClientState, ConsensusState: anyConsState}); err != nil {
		t.Fatal(err)
	}
	if _, err := k.ConnectionOpenInit(ctx, &connectiontypes.MsgConnectionOpenInit{
		ClientId: "07-tendermint-0",
		Counterparty: connectiontypes.Counterparty{
			ClientId: "fabric-msp-0",
			Prefix:   commitmenttypes.NewMerklePrefix([]byte("ibc")),
		},
		Signer: "fabric-chaincode",
	}); err != nil {
		t.Fatal(err)
	}

	if err := k.BindMessagePort(ctx, portaTeste); err != nil {
		t.Fatalf("BindMessagePort: %v", err)
	}
	resp, err := k.ChannelOpenInit(ctx, &channeltypes.MsgChannelOpenInit{
		PortId: portaTeste,
		Channel: channeltypes.NewChannel(channeltypes.INIT, channeltypes.UNORDERED,
			channeltypes.NewCounterparty("mockapp", ""), []string{"connection-0"}, versaoTeste),
		Signer: "fabric-chaincode",
	})
	if err != nil {
		t.Fatalf("ChannelOpenInit na porta de mensagens: %v", err)
	}
	if resp.Version != versaoTeste {
		t.Fatalf("versao esperada %s, veio %s", versaoTeste, resp.Version)
	}

	// sem a outra chain nao ha como dar as provas do Try/Ack: abre na mao
	ch, _ := k.ChannelKeeper.GetChannel(ctx, portaTeste, resp.ChannelId)
	ch.State = channeltypes.OPEN
	ch.Counterparty.ChannelId = "channel-7"
	k.ChannelKeeper.SetChannel(ctx, portaTeste, resp.ChannelId, ch)

	cbs, ok := k.Router.GetRoute(ibcadapter.ModuloMensagens)
	if !ok {
		t.Fatal("esperava rota do modulo mensagens")
	}

	c.k, c.ctx, c.canal, c.cbs = k, ctx, resp.ChannelId, cbs
	c.consTime = header.GetTime()
	c.timeout = uint64(header.GetTime().Add(time.Hour).UnixNano())
	return c
}

// enviar manda uma mensagem e devolve o pacote gravado para o relayer.
func (c *cenarioMensagens) enviar(t *testing.T, dados string) channeltypes.Packet {
	t.Helper()
	seq, err := c.k.SendMensagem(c.ctx, portaTeste, c.canal, []byte(dados), c.timeout)
	if err != nil {
		t.Fatalf("SendMensagem: %v", err)
	}
	packet, found, err := c.k.Sent.Get(portaTeste, c.canal, seq)
	if err != nil || !found {
		t.Fatalf("esperava pacote %d no SentPacketStore (found=%v, err=%v)", seq, found, err)
	}
	return packet
}

func (c *cenarioMensagens) registro(t *testing.T, seq uint64) ibcadapter.RegistroAck {
	t.Helper()
	reg, found, err := c.k.Acks.Get(portaTeste, c.canal, seq)
	if err != nil || !found {
		t.Fatalf("esperava registro da sequencia %d (found=%v, err=%v)", seq, found, err)
	}
	return reg
}

// TestMensagem_EnvioFicaPendente confere o pacote enviado: dados, destino,
// commitment gravado e estado PENDENTE.
func TestMensagem_EnvioFicaPendente(t *testing.T) {
	c := novoCenarioMensagens(t)
	packet := c.enviar(t, "consulta")

	if packet.Sequence != 1 || string(packet.Data) != "consulta" {
		t.Fatalf("pacote inesperado: seq=%d data=%q", packet.Sequence, packet.Data)
	}
	if packet.DestinationPort != "mockapp" || packet.DestinationChannel != "channel-7" {
		t.Fatalf("destino inesperado: %s/%s", packet.DestinationPort, packet.DestinationChannel)
	}
	if len(c.k.ChannelKeeper.GetPacketCommitment(c.ctx, portaTeste, c.canal, 1)) == 0 {
		t.Fatal("esperava commitment do pacote 1")
	}
	if reg := c.registro(t, 1); reg.Estado != ibcadapter.AckPendente || reg.Ack != nil {
		t.Fatalf("esperava PENDENTE sem ack, veio %+v", reg)
	}
	if module, _, err := c.k.ChannelKeeper.LookupModuleByChannel(c.ctx, portaTeste, c.canal); err != nil || module != ibcadapter.ModuloMensagens {
		t.Fatalf("channel deveria pertencer ao modulo mensagens: %s, %v", module, err)
	}
}

// TestMensagem_LoteNoMesmoKeeper: varios envios no mesmo keeper (o
// SendPackets) saem em sequencias seguidas, cada um com commitment e PENDENTE.
func TestMensagem_LoteNoMesmoKeeper(t *testing.T) {
	c := novoCenarioMensagens(t)
	for i, dados := range []string{"a", "b", "c"} {
		packet := c.enviar(t, dados)
		if packet.Sequence != uint64(i+1) || string(packet.Data) != dados {
			t.Fatalf("pacote %d inesperado: seq=%d data=%q", i, packet.Sequence, packet.Data)
		}
		if reg := c.registro(t, packet.Sequence); reg.Estado != ibcadapter.AckPendente {
			t.Fatalf("esperava PENDENTE na sequencia %d, veio %+v", packet.Sequence, reg)
		}
	}
	if n := len(c.k.ChannelKeeper.GetAllPacketCommitmentsAtChannel(c.ctx, portaTeste, c.canal)); n != 3 {
		t.Fatalf("esperava 3 commitments, veio %d", n)
	}
}

// TestMensagem_AckGuardadoComEvento confere que o ack fica guardado como veio
// e emite AckRecebido.
func TestMensagem_AckGuardadoComEvento(t *testing.T) {
	c := novoCenarioMensagens(t)
	packet := c.enviar(t, "consulta")

	if err := c.cbs.OnAcknowledgementPacket(c.ctx, packet, []byte("mock packet data"), nil); err != nil {
		t.Fatalf("OnAcknowledgementPacket: %v", err)
	}
	reg := c.registro(t, packet.Sequence)
	if reg.Estado != ibcadapter.AckRecebido || string(reg.Ack) != "mock packet data" {
		t.Fatalf("esperava ACK com os bytes do ack, veio %+v", reg)
	}
	esperado := eventoEmitido{ibcadapter.EventoAckRecebido, ibcadapter.EventoPacote{Porta: portaTeste, Canal: c.canal, Sequencia: 1}}
	if len(c.eventos) != 1 || c.eventos[0] != esperado {
		t.Fatalf("esperava o evento %+v, veio %+v", esperado, c.eventos)
	}
}

// TestMensagem_TimeoutComEvento confere TIMEOUT e o evento PacoteTimeout, sem
// mexer nas outras sequencias.
func TestMensagem_TimeoutComEvento(t *testing.T) {
	c := novoCenarioMensagens(t)
	p1 := c.enviar(t, "primeira")
	p2 := c.enviar(t, "segunda")

	if err := c.cbs.OnTimeoutPacket(c.ctx, p2, nil); err != nil {
		t.Fatalf("OnTimeoutPacket: %v", err)
	}
	if reg := c.registro(t, p2.Sequence); reg.Estado != ibcadapter.AckTimeout {
		t.Fatalf("esperava TIMEOUT, veio %+v", reg)
	}
	if reg := c.registro(t, p1.Sequence); reg.Estado != ibcadapter.AckPendente {
		t.Fatalf("a sequencia 1 deveria seguir PENDENTE, veio %+v", reg)
	}
	if len(c.eventos) != 1 || c.eventos[0].nome != ibcadapter.EventoPacoteTimeout || c.eventos[0].payload.Sequencia != 2 {
		t.Fatalf("esperava PacoteTimeout da sequencia 2, veio %+v", c.eventos)
	}
}

// TestMensagem_SequenciaDesconhecida: QueryAck nao acha o que nao foi enviado.
func TestMensagem_SequenciaDesconhecida(t *testing.T) {
	c := novoCenarioMensagens(t)
	if _, found, err := c.k.Acks.Get(portaTeste, c.canal, 99); err != nil || found {
		t.Fatalf("nao esperava registro para a sequencia 99 (found=%v, err=%v)", found, err)
	}
}

// TestMensagem_EnvioRecusado: canal ICS-20, mensagem vazia, sem timeout e
// timeout ja vencido.
func TestMensagem_EnvioRecusado(t *testing.T) {
	c := novoCenarioMensagens(t)
	casos := []struct {
		nome    string
		porta   string
		dados   []byte
		timeout uint64
	}{
		{"porta transfer", "transfer", []byte("x"), c.timeout},
		{"mensagem vazia", portaTeste, nil, c.timeout},
		{"sem timeout", portaTeste, []byte("x"), 0},
		{"timeout vencido", portaTeste, []byte("x"), uint64(c.consTime.Add(-time.Minute).UnixNano())},
	}
	for _, caso := range casos {
		t.Run(caso.nome, func(t *testing.T) {
			if _, err := c.k.SendMensagem(c.ctx, caso.porta, c.canal, caso.dados, caso.timeout); err == nil {
				t.Fatal("esperava erro no envio")
			}
		})
	}
}

// TestMensagem_PortaTransferNaoViraMensagens: a porta do ICS-20 nao pode ser
// religada ao app de mensagens; religar a mesma porta de mensagens nao falha.
func TestMensagem_PortaTransferNaoViraMensagens(t *testing.T) {
	c := novoCenarioMensagens(t)
	if err := c.k.BindMessagePort(c.ctx, "transfer"); err == nil {
		t.Fatal("esperava erro ao ligar a porta transfer ao app de mensagens")
	}
	if err := c.k.BindMessagePort(c.ctx, portaTeste); err != nil {
		t.Fatalf("religar a porta de mensagens deveria ser idempotente: %v", err)
	}
}

// TestMensagem_CallbacksDoCanal: so UNORDERED com versao, recebimento vira ack
// de erro e o canal nao fecha.
func TestMensagem_CallbacksDoCanal(t *testing.T) {
	c := novoCenarioMensagens(t)

	cp := channeltypes.NewCounterparty("mockapp", "")
	if _, err := c.cbs.OnChanOpenInit(c.ctx, channeltypes.ORDERED, nil, portaTeste, "channel-9", nil, cp, versaoTeste); err == nil {
		t.Fatal("esperava recusa de canal ORDERED")
	}
	if _, err := c.cbs.OnChanOpenTry(c.ctx, channeltypes.UNORDERED, nil, portaTeste, "channel-9", nil, cp, ""); err == nil {
		t.Fatal("esperava recusa de versao vazia")
	}
	if ack := c.cbs.OnRecvPacket(c.ctx, channeltypes.Packet{}, nil); ack == nil || ack.Success() {
		t.Fatal("esperava ack de erro ao receber pacote")
	}
	if err := c.cbs.OnChanCloseInit(c.ctx, portaTeste, c.canal); err == nil {
		t.Fatal("esperava recusa ao fechar o canal")
	}
}
