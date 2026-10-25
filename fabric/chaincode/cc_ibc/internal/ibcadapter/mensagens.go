/*
MensagemApp: a aplicacao IBC de mensagens do Fabric

O pacote leva bytes que os chaincodes do processo montam e o ack volta como bytes
crus definidos pelo app do outro lado. Este app so faz o transporte:
  - envio: SendMensagem grava o pacote e marca
    a sequencia como PENDENTE no AckStore;
  - ack: OnAcknowledgementPacket guarda os bytes do ack e emite o
    evento AckRecebido;
  - timeout: OnTimeoutPacket marca TIMEOUT e emite o evento PacoteTimeout.

Quem enviou le o resultado depois pelo QueryAck do cc_ibc.go.
*/
package ibcadapter

import (
	"encoding/json"
	"fmt"

	sdk "github.com/cosmos/cosmos-sdk/types"

	capabilitykeeper "github.com/cosmos/ibc-go/modules/capability/keeper"
	capabilitytypes "github.com/cosmos/ibc-go/modules/capability/types"
	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	channeltypes "github.com/cosmos/ibc-go/v8/modules/core/04-channel/types"
	porttypes "github.com/cosmos/ibc-go/v8/modules/core/05-port/types"
	host "github.com/cosmos/ibc-go/v8/modules/core/24-host"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"

	"github.com/rianvalcanaia/cc_ibc/internal/fabricstore"
)

// ModuloMensagens e o nome do modulo (capability scope e rota do router) dono
// das portas de mensagens.
const ModuloMensagens = "mensagens"

// Eventos emitidos pelo app
const (
	EventoAckRecebido   = "AckRecebido"
	EventoPacoteTimeout = "PacoteTimeout"
)

// EstadoAck e o resultado de um pacote enviado.
type EstadoAck string

const (
	AckPendente EstadoAck = "PENDENTE"
	AckRecebido EstadoAck = "ACK"
	AckTimeout  EstadoAck = "TIMEOUT"
)

// RegistroAck e o que o QueryAck devolve: o estado e, em ACK, os bytes do ack
type RegistroAck struct {
	Estado EstadoAck `json:"estado"`
	Ack    []byte    `json:"ack,omitempty"`
}

// EventoPacote e o payload dos eventos AckRecebido e PacoteTimeout.
type EventoPacote struct {
	Porta     string `json:"porta"`
	Canal     string `json:"canal"`
	Sequencia uint64 `json:"sequencia"`
}

// Emissor emite um evento da transacao (no chaincode, o stub.SetEvent).
type Emissor func(nome string, payload []byte) error

// AckStore guarda o RegistroAck de cada pacote enviado pelas portas de
// mensagens, por (port, channel, sequence).
type AckStore struct {
	db *fabricstore.FabricDB
}

// NewAckStore cria o store sobre o FabricDB.
func NewAckStore(db *fabricstore.FabricDB) AckStore {
	return AckStore{db: db}
}

// ackKey monta a chave msgapp/ack/<port>/<channel>/<sequence>.
func ackKey(portID, channelID string, sequence uint64) []byte {
	return []byte(fmt.Sprintf("msgapp/ack/%s/%s/%d", portID, channelID, sequence))
}

// Put grava o registro da sequencia.
func (s AckStore) Put(portID, channelID string, sequence uint64, reg RegistroAck) error {
	bz, err := json.Marshal(&reg)
	if err != nil {
		return err
	}
	return s.db.Set(ackKey(portID, channelID, sequence), bz)
}

// Get devolve o registro da sequencia; found e false se nada foi enviado
// nela por uma porta de mensagens.
func (s AckStore) Get(portID, channelID string, sequence uint64) (RegistroAck, bool, error) {
	bz, err := s.db.Get(ackKey(portID, channelID, sequence))
	if err != nil {
		return RegistroAck{}, false, err
	}
	if bz == nil {
		return RegistroAck{}, false, nil
	}
	var reg RegistroAck
	if err := json.Unmarshal(bz, &reg); err != nil {
		return RegistroAck{}, false, err
	}
	return reg, true, nil
}

// MensagemApp e a porttypes.IBCModule das portas de mensagens (ver o topo do
// arquivo).
type MensagemApp struct {
	Scope  capabilitykeeper.ScopedKeeper
	Acks   AckStore
	Emitir Emissor // nil: nao emite eventos (testes)
}

var _ porttypes.IBCModule = MensagemApp{}

// validarCanalMensagens exige channel UNORDERED (num ORDERED um timeout fecha o
// channel) e versao nao vazia (combinada com o app do outro lado).
func validarCanalMensagens(order channeltypes.Order, version string) error {
	if order != channeltypes.UNORDERED {
		return fmt.Errorf("ibcadapter: canal de mensagens precisa ser %s, veio %s", channeltypes.UNORDERED, order)
	}
	if version == "" {
		return fmt.Errorf("ibcadapter: versao do canal de mensagens vazia")
	}
	return nil
}

// OnChanOpenInit valida o channel, guarda a capability e mantem a versao
// pedida.
func (a MensagemApp) OnChanOpenInit(ctx sdk.Context, order channeltypes.Order, _ []string, portID string, channelID string, chanCap *capabilitytypes.Capability, _ channeltypes.Counterparty, version string) (string, error) {
	if err := validarCanalMensagens(order, version); err != nil {
		return "", err
	}
	if err := a.Scope.ClaimCapability(ctx, chanCap, host.ChannelCapabilityPath(portID, channelID)); err != nil {
		return "", err
	}
	return version, nil
}

// OnChanOpenTry valida o channel, guarda a capability e aceita a versao do
// outro lado.
func (a MensagemApp) OnChanOpenTry(ctx sdk.Context, order channeltypes.Order, _ []string, portID, channelID string, chanCap *capabilitytypes.Capability, _ channeltypes.Counterparty, counterpartyVersion string) (string, error) {
	if err := validarCanalMensagens(order, counterpartyVersion); err != nil {
		return "", err
	}
	if err := a.Scope.ClaimCapability(ctx, chanCap, host.ChannelCapabilityPath(portID, channelID)); err != nil {
		return "", err
	}
	return counterpartyVersion, nil
}

// OnChanOpenAck nao tem nada a fazer.
func (MensagemApp) OnChanOpenAck(_ sdk.Context, _, _ string, _ string, _ string) error { return nil }

// OnChanOpenConfirm nao tem nada a fazer.
func (MensagemApp) OnChanOpenConfirm(_ sdk.Context, _, _ string) error { return nil }

// OnChanCloseInit recusa: fechar o channel deixaria pedidos sem resposta.
func (MensagemApp) OnChanCloseInit(_ sdk.Context, _, _ string) error {
	return fmt.Errorf("ibcadapter: canal de mensagens nao pode ser fechado")
}

// OnChanCloseConfirm nao tem nada a fazer.
func (MensagemApp) OnChanCloseConfirm(_ sdk.Context, _, _ string) error { return nil }

// OnRecvPacket devolve ack de erro: o Fabric so envia nas portas de mensagens.
func (MensagemApp) OnRecvPacket(_ sdk.Context, _ channeltypes.Packet, _ sdk.AccAddress) exported.Acknowledgement {
	return channeltypes.NewErrorAcknowledgement(fmt.Errorf("ibcadapter: porta de mensagens nao recebe pacotes"))
}

// OnAcknowledgementPacket guarda os bytes do ack, como vieram, e emite
// AckRecebido. Se o ack e de sucesso ou de erro e decidido por quem enviou.
func (a MensagemApp) OnAcknowledgementPacket(_ sdk.Context, packet channeltypes.Packet, acknowledgement []byte, _ sdk.AccAddress) error {
	reg := RegistroAck{Estado: AckRecebido, Ack: acknowledgement}
	if err := a.Acks.Put(packet.SourcePort, packet.SourceChannel, packet.Sequence, reg); err != nil {
		return err
	}
	return a.emitir(EventoAckRecebido, packet)
}

// OnTimeoutPacket marca a sequencia como TIMEOUT e emite PacoteTimeout.
func (a MensagemApp) OnTimeoutPacket(_ sdk.Context, packet channeltypes.Packet, _ sdk.AccAddress) error {
	reg := RegistroAck{Estado: AckTimeout}
	if err := a.Acks.Put(packet.SourcePort, packet.SourceChannel, packet.Sequence, reg); err != nil {
		return err
	}
	return a.emitir(EventoPacoteTimeout, packet)
}

// emitir emite o evento com porta, canal e sequencia do pacote.
func (a MensagemApp) emitir(nome string, packet channeltypes.Packet) error {
	if a.Emitir == nil {
		return nil
	}
	bz, err := json.Marshal(EventoPacote{Porta: packet.SourcePort, Canal: packet.SourceChannel, Sequencia: packet.Sequence})
	if err != nil {
		return err
	}
	return a.Emitir(nome, bz)
}

// BindMessagePort liga a porta ao modulo de mensagens, se ainda nao estiver
// ligada. Falha se a porta ja pertence a outro modulo (ex.: transfer).
func (k *Keeper) BindMessagePort(ctx sdk.Context, portID string) error {
	if err := host.PortIdentifierValidator(portID); err != nil {
		return err
	}
	if k.PortKeeper.IsBound(ctx, portID) {
		module, _, err := k.PortKeeper.LookupModuleByPort(ctx, portID)
		if err != nil {
			return err
		}
		if module != ModuloMensagens {
			return fmt.Errorf("ibcadapter: porta %s ja pertence ao modulo %s", portID, module)
		}
		return nil
	}
	capability := k.PortKeeper.BindPort(ctx, portID)
	return k.mensagensScope.ClaimCapability(ctx, capability, host.PortPath(portID))
}

// SendMensagem envia dados por uma porta de mensagens: cria o pacote pelo
// ChannelKeeper.SendPacket (commitment), guarda o pacote completo para o
// relayer e marca a sequencia como PENDENTE. Devolve a sequencia.
func (k *Keeper) SendMensagem(ctx sdk.Context, portID, channelID string, data []byte, timeoutTimestamp uint64) (uint64, error) {
	if len(data) == 0 {
		return 0, fmt.Errorf("ibcadapter: mensagem vazia")
	}
	if timeoutTimestamp == 0 {
		return 0, fmt.Errorf("ibcadapter: timeout da mensagem nao informado")
	}

	// a capability do channel so existe neste scope se o channel foi aberto
	// numa porta de mensagens
	chanCap, ok := k.mensagensScope.GetCapability(ctx, host.ChannelCapabilityPath(portID, channelID))
	if !ok {
		return 0, fmt.Errorf("ibcadapter: %s/%s nao e um canal de mensagens", portID, channelID)
	}

	channel, found := k.ChannelKeeper.GetChannel(ctx, portID, channelID)
	if !found {
		return 0, fmt.Errorf("ibcadapter: channel not found for %s/%s", portID, channelID)
	}

	timeoutHeight := clienttypes.ZeroHeight()
	sequence, err := k.ChannelKeeper.SendPacket(ctx, chanCap, portID, channelID, timeoutHeight, timeoutTimestamp, data)
	if err != nil {
		return 0, err
	}

	// mesmo motivo do SendTransfer: o relayer precisa do pacote completo,
	// identico ao usado no commitment
	packet := channeltypes.NewPacket(data, sequence, portID, channelID, channel.Counterparty.PortId, channel.Counterparty.ChannelId, timeoutHeight, timeoutTimestamp)
	if err := k.Sent.Put(portID, channelID, packet); err != nil {
		return 0, err
	}
	if err := k.Acks.Put(portID, channelID, sequence, RegistroAck{Estado: AckPendente}); err != nil {
		return 0, err
	}
	return sequence, nil
}
