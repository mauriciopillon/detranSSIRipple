/*
Chain: a implementação de core.Chain do yui-relayer para o Fabric.

Tudo passa pelo cc_ibc, via gateway.go:
  - envio: cada sdk.Msg vira uma transação do cc_ibc com o mesmo nome
    (MsgRecvPacket -> RecvPacket...), com a Msg em protobuf/base64;
  - "altura": é a sequência do cc_ibc (QuerySequence), e não um número de
    bloco;
  - consultas com prova (QueryClientState, QueryConnection...): cada uma
    chama a transação ProveCommitment, que regrava a chave e devolve o
    endosso como prova (proveAndQuery);
  - descoberta de pacotes e acks: o Fabric não oferece busca de eventos ao
    relayer, então os pacotes vêm dos stores do cc_ibc (QuerySentPacket e
    QueryReceivedPacket).

O Fabric confirma a transação na hora (não há reorg), então o resultado de
cada Msg já fica guardado no próprio SendMsgs.
*/
package fabric

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/cosmos/cosmos-sdk/codec"
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	sdk "github.com/cosmos/cosmos-sdk/types"
	gogoproto "github.com/cosmos/gogoproto/proto"
	transfertypes "github.com/cosmos/ibc-go/v8/modules/apps/transfer/types"
	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	conntypes "github.com/cosmos/ibc-go/v8/modules/core/03-connection/types"
	chantypes "github.com/cosmos/ibc-go/v8/modules/core/04-channel/types"
	host "github.com/cosmos/ibc-go/v8/modules/core/24-host"
	ibcexported "github.com/cosmos/ibc-go/v8/modules/core/exported"

	"github.com/hyperledger-labs/yui-relayer/core"
	"github.com/hyperledger-labs/yui-relayer/log"

	fabricmsp "github.com/rianvalcanaia/cosmos-yui-app/lightclients/fabric-msp"
)

type Chain struct {
	config ChainConfig

	gw       *gatewayConn
	PathEnd  *core.PathEnd
	codec    codec.ProtoCodecMarshaler
	listener core.MsgEventListener

	mu      sync.Mutex
	results map[string]*msgResult
}

var _ core.Chain = (*Chain)(nil)

// ChainID devolve o chain_id da config.
func (c *Chain) ChainID() string { return c.config.ChainId }

// Codec devolve o codec do relayer recebido no Init.
func (c *Chain) Codec() codec.ProtoCodecMarshaler { return c.codec }

// Path devolve o lado Fabric do path (client, connection e channel).
func (c *Chain) Path() *core.PathEnd { return c.PathEnd }

// GetAddress: o Fabric não tem conta sdk.AccAddress, então usa os bytes do
// msp_id como um endereço fixo.
func (c *Chain) GetAddress() (sdk.AccAddress, error) {
	// Fabric não tem uma conta sdk.AccAddress nativa - deriva um
	// endereço estável a partir do msp_id
	return sdk.AccAddress([]byte(c.config.MspId)), nil
}

// GetAddressString devolve o msp_id.
func (c *Chain) GetAddressString() (string, error) {
	return c.config.MspId, nil
}

// Init conecta ao gateway e prepara o mapa de resultados.
func (c *Chain) Init(homePath string, timeout time.Duration, cdc codec.ProtoCodecMarshaler, debug bool) error {
	gw, err := connectGateway(c.config)
	if err != nil {
		return err
	}
	c.gw = gw
	c.codec = cdc
	c.results = make(map[string]*msgResult)
	return nil
}

// SetRelayInfo valida e guarda o lado Fabric do path.
func (c *Chain) SetRelayInfo(p *core.PathEnd, _ *core.ProvableChain, _ *core.PathEnd) error {
	if err := p.Validate(); err != nil {
		return fmt.Errorf("path on chain %s failed to set: %w", c.ChainID(), err)
	}
	c.PathEnd = p
	return nil
}

// SetupForRelay não tem nada a preparar.
func (c *Chain) SetupForRelay(ctx context.Context) error {
	return nil
}

// RegisterMsgEventListener guarda quem deve ser avisado depois de cada envio.
func (c *Chain) RegisterMsgEventListener(l core.MsgEventListener) {
	c.listener = l
}

// AverageBlockTime devolve o tempo médio entre blocos da config; o core usa
// nas esperas.
func (c *Chain) AverageBlockTime() time.Duration {
	return time.Duration(c.config.AverageBlockTimeMsec) * time.Millisecond
}

// LatestHeight devolve a sequência atual do cc_ibc como altura.
func (c *Chain) LatestHeight(ctx context.Context) (ibcexported.Height, error) {
	value, _, err := c.querySequence()
	if err != nil {
		return nil, err
	}
	return clienttypes.NewHeight(0, value), nil
}

// Timestamp devolve o timestamp da sequência; só funciona para a sequência
// atual, porque o cc_ibc não guarda histórico.
func (c *Chain) Timestamp(ctx context.Context, height ibcexported.Height) (time.Time, error) {
	value, timestamp, err := c.querySequence()
	if err != nil {
		return time.Time{}, err
	}
	if height.GetRevisionHeight() != value {
		return time.Time{}, fmt.Errorf("fabric: historical timestamps not supported - requested height %d, latest is %d", height.GetRevisionHeight(), value)
	}
	return time.Unix(timestamp, 0), nil
}

// querySequence chama QuerySequence no cc_ibc e devolve (valor, timestamp).
func (c *Chain) querySequence() (value uint64, timestamp int64, err error) {
	bz, err := c.gw.evaluate("QuerySequence")
	if err != nil {
		return 0, 0, err
	}
	parts := strings.SplitN(string(bz), ",", 2)
	if len(parts) != 2 {
		return 0, 0, fmt.Errorf("fabric: unexpected QuerySequence response %q", bz)
	}
	value, err = strconv.ParseUint(parts[0], 10, 64)
	if err != nil {
		return 0, 0, err
	}
	timestamp, err = strconv.ParseInt(parts[1], 10, 64)
	if err != nil {
		return 0, 0, err
	}
	return value, timestamp, nil
}

// --- SendMsgs / GetMsgResult ---

type msgResult struct {
	height  clienttypes.Height
	success bool
	errMsg  string
	events  []core.MsgEventLog
}

// BlockHeight devolve a altura (sequência) em que a Msg foi executada.
func (r *msgResult) BlockHeight() clienttypes.Height { return r.height }

// Status devolve se a Msg deu certo e a mensagem de erro.
func (r *msgResult) Status() (bool, string) { return r.success, r.errMsg }

// Events devolve os eventos gerados (só os ids criados no handshake).
func (r *msgResult) Events() []core.MsgEventLog { return r.events }

var _ core.MsgResult = (*msgResult)(nil)

// SendMsgs envia as Msgs (cada uma e uma transacao, ver enviarMsgs) e avisa o
// listener.
func (c *Chain) SendMsgs(ctx context.Context, msgs []sdk.Msg) ([]core.MsgID, error) {
	ids, err := enviarMsgs(ctx, msgs, c.sendMsg)
	if err != nil {
		return nil, err
	}
	if c.listener != nil {
		if err := c.listener.OnSentMsg(ctx, msgs); err != nil {
			return nil, err
		}
	}
	return ids, nil
}

// sendMsg escolhe a transação do cc_ibc pelo tipo da Msg, envia e guarda o
// resultado (sequência atual e ids gerados) pelo id da transação.
func (c *Chain) sendMsg(ctx context.Context, msg sdk.Msg) (core.MsgID, error) {
	bz, err := c.codec.Marshal(msg)
	if err != nil {
		return nil, err
	}
	arg := base64.StdEncoding.EncodeToString(bz)

	var txName string
	switch msg.(type) {
	case *clienttypes.MsgCreateClient:
		txName = "CreateClient"
	case *clienttypes.MsgUpdateClient:
		txName = "UpdateClient"
	case *conntypes.MsgConnectionOpenInit:
		txName = "ConnectionOpenInit"
	case *conntypes.MsgConnectionOpenTry:
		txName = "ConnectionOpenTry"
	case *conntypes.MsgConnectionOpenAck:
		txName = "ConnectionOpenAck"
	case *conntypes.MsgConnectionOpenConfirm:
		txName = "ConnectionOpenConfirm"
	case *chantypes.MsgChannelOpenInit:
		txName = "ChannelOpenInit"
	case *chantypes.MsgChannelOpenTry:
		txName = "ChannelOpenTry"
	case *chantypes.MsgChannelOpenAck:
		txName = "ChannelOpenAck"
	case *chantypes.MsgChannelOpenConfirm:
		txName = "ChannelOpenConfirm"
	case *chantypes.MsgRecvPacket:
		txName = "RecvPacket"
	case *chantypes.MsgAcknowledgement:
		txName = "Acknowledgement"
	case *chantypes.MsgTimeout:
		txName = "Timeout"
	default:
		return nil, fmt.Errorf("fabric: unsupported msg type %T", msg)
	}

	result, err := c.gw.submit(txName, arg)
	if err != nil {
		c.mu.Lock()
		c.results[""] = &msgResult{success: false, errMsg: err.Error()}
		c.mu.Unlock()
		return nil, err
	}

	value, _, seqErr := c.querySequence()
	height := clienttypes.NewHeight(0, value)
	if seqErr != nil {
		height = clienttypes.NewHeight(0, 0)
	}

	events, err := parseGeneratedIdentifierEvent(msg, result.Result)
	if err != nil {
		return nil, err
	}

	c.mu.Lock()
	c.results[result.TxID] = &msgResult{height: height, success: true, events: events}
	c.mu.Unlock()

	// uma linha por transacao, como o Cosmos (success-tx) e o Besu
	// (successfully sent tx) ja registram
	log.GetLogger().WithChain(c.ChainID()).WithModule("fabric.chain").InfoContext(ctx,
		"successfully sent tx",
		"msg_type", txName,
		"tx_id", result.TxID,
		"sequence", height.GetRevisionHeight(),
	)

	return NewMsgID(result.TxID), nil
}

// parseGeneratedIdentifierEvent transforma o retorno do cc_ibc no evento de id
// gerado (client, connection ou channel) que o core do yui-relayer usa para
// preencher o path.
func parseGeneratedIdentifierEvent(msg sdk.Msg, result []byte) ([]core.MsgEventLog, error) {
	switch msg.(type) {
	case *clienttypes.MsgCreateClient:
		return []core.MsgEventLog{&core.EventGenerateClientIdentifier{ID: string(result)}}, nil
	case *conntypes.MsgConnectionOpenInit, *conntypes.MsgConnectionOpenTry:
		return []core.MsgEventLog{&core.EventGenerateConnectionIdentifier{ID: string(result)}}, nil
	case *chantypes.MsgChannelOpenInit:
		bz, err := base64.StdEncoding.DecodeString(string(result))
		if err != nil {
			return nil, err
		}
		var resp chantypes.MsgChannelOpenInitResponse
		if err := gogoproto.Unmarshal(bz, &resp); err != nil {
			return nil, err
		}
		return []core.MsgEventLog{&core.EventGenerateChannelIdentifier{ID: resp.ChannelId}}, nil
	case *chantypes.MsgChannelOpenTry:
		bz, err := base64.StdEncoding.DecodeString(string(result))
		if err != nil {
			return nil, err
		}
		var resp chantypes.MsgChannelOpenTryResponse
		if err := gogoproto.Unmarshal(bz, &resp); err != nil {
			return nil, err
		}
		return []core.MsgEventLog{&core.EventGenerateChannelIdentifier{ID: resp.ChannelId}}, nil
	default:
		return nil, nil
	}
}

// GetMsgResult devolve o resultado já guardado no SendMsgs (o commit do Fabric
// é síncrono).
func (c *Chain) GetMsgResult(ctx context.Context, id core.MsgID) (core.MsgResult, error) {
	fabID, ok := id.(*MsgID)
	if !ok {
		return nil, fmt.Errorf("fabric: unexpected MsgID type %T", id)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	r, ok := c.results[fabID.TxId]
	if !ok {
		return nil, fmt.Errorf("fabric: no result found for tx %s", fabID.TxId)
	}
	return r, nil
}

// --- ICS20Querier
// QueryBalance não é suportado: o saldo no Fabric é consultado pela transação
// QueryBalance do cc_ibc.
func (c *Chain) QueryBalance(ctx core.QueryContext, address sdk.AccAddress) (sdk.Coins, error) {
	return nil, fmt.Errorf("fabric: QueryBalance not supported (use cc_ibc's QueryBalance(account, denom) tx directly)")
}

// QueryDenomTraces não é suportado.
func (c *Chain) QueryDenomTraces(ctx core.QueryContext, offset, limit uint64) (*transfertypes.QueryDenomTracesResponse, error) {
	return nil, fmt.Errorf("fabric: QueryDenomTraces not supported")
}

// --- channel upgrade: fora de escopo

// QueryChannelUpgrade: upgrade de channel não é suportado.
func (c *Chain) QueryChannelUpgrade(ctx core.QueryContext) (*chantypes.QueryUpgradeResponse, error) {
	return nil, fmt.Errorf("fabric: channel upgrade not supported")
}

// QueryChannelUpgradeError: upgrade de channel não é suportado.
func (c *Chain) QueryChannelUpgradeError(ctx core.QueryContext) (*chantypes.QueryUpgradeErrorResponse, error) {
	return nil, fmt.Errorf("fabric: channel upgrade not supported")
}

// QueryCanTransitionToFlushComplete: upgrade de channel não é suportado.
func (c *Chain) QueryCanTransitionToFlushComplete(ctx core.QueryContext) (bool, error) {
	return false, fmt.Errorf("fabric: channel upgrade not supported")
}

// --- ICS02/03/04 Querier ---

// QueryClientState devolve o ClientState do client do path, com prova
// (proveAndQuery).
func (c *Chain) QueryClientState(ctx core.QueryContext) (*clienttypes.QueryClientStateResponse, error) {
	icsPath := host.FullClientStatePath(c.PathEnd.ClientID)
	value, proof, height, err := c.proveAndQuery(icsPath)
	if err != nil {
		return nil, err
	}
	var any codectypes.Any
	if err := c.codec.Unmarshal(value, &any); err != nil {
		return nil, err
	}
	return &clienttypes.QueryClientStateResponse{ClientState: &any, Proof: proof, ProofHeight: height}, nil
}

// QueryClientConsensusState devolve o ConsensusState do client numa altura,
// com prova.
func (c *Chain) QueryClientConsensusState(ctx core.QueryContext, dstClientConsHeight ibcexported.Height) (*clienttypes.QueryConsensusStateResponse, error) {
	h, ok := dstClientConsHeight.(clienttypes.Height)
	if !ok {
		h = clienttypes.NewHeight(dstClientConsHeight.GetRevisionNumber(), dstClientConsHeight.GetRevisionHeight())
	}
	icsPath := host.FullConsensusStatePath(c.PathEnd.ClientID, h)
	value, proof, height, err := c.proveAndQuery(icsPath)
	if err != nil {
		return nil, err
	}
	var any codectypes.Any
	if err := c.codec.Unmarshal(value, &any); err != nil {
		return nil, err
	}
	return &clienttypes.QueryConsensusStateResponse{ConsensusState: &any, Proof: proof, ProofHeight: height}, nil
}

// QueryConnection devolve a ConnectionEnd, com prova.
func (c *Chain) QueryConnection(ctx core.QueryContext, connectionID string) (*conntypes.QueryConnectionResponse, error) {
	icsPath := host.ConnectionPath(connectionID)
	value, proof, height, err := c.proveAndQuery(icsPath)
	if err != nil {
		return nil, err
	}
	var conn conntypes.ConnectionEnd
	if err := c.codec.Unmarshal(value, &conn); err != nil {
		return nil, err
	}
	return &conntypes.QueryConnectionResponse{Connection: &conn, Proof: proof, ProofHeight: height}, nil
}

// QueryChannel devolve o Channel do path, com prova.
func (c *Chain) QueryChannel(ctx core.QueryContext) (*chantypes.QueryChannelResponse, error) {
	icsPath := host.ChannelPath(c.PathEnd.PortID, c.PathEnd.ChannelID)
	value, proof, height, err := c.proveAndQuery(icsPath)
	if err != nil {
		return nil, err
	}
	var ch chantypes.Channel
	if err := c.codec.Unmarshal(value, &ch); err != nil {
		return nil, err
	}
	return &chantypes.QueryChannelResponse{Channel: &ch, Proof: proof, ProofHeight: height}, nil
}

// QueryNextSequenceReceive devolve a próxima sequence de recebimento, com
// prova.
func (c *Chain) QueryNextSequenceReceive(ctx core.QueryContext) (*chantypes.QueryNextSequenceReceiveResponse, error) {
	icsPath := host.NextSequenceRecvPath(c.PathEnd.PortID, c.PathEnd.ChannelID)
	value, proof, height, err := c.proveAndQuery(icsPath)
	if err != nil {
		return nil, err
	}
	seq := sdk.BigEndianToUint64(value)
	return &chantypes.QueryNextSequenceReceiveResponse{NextSequenceReceive: seq, Proof: proof, ProofHeight: height}, nil
}

// QueryUnreceivedPackets devolve, das sequences informadas, as que este Fabric
// ainda não recebeu (QueryPacketReceipt).
func (c *Chain) QueryUnreceivedPackets(ctx core.QueryContext, seqs []uint64) ([]uint64, error) {
	var unreceived []uint64
	for _, seq := range seqs {
		bz, err := c.gw.evaluate("QueryPacketReceipt", c.PathEnd.PortID, c.PathEnd.ChannelID, strconv.FormatUint(seq, 10))
		if err != nil {
			return nil, err
		}
		if string(bz) != "true" {
			unreceived = append(unreceived, seq)
		}
	}
	return unreceived, nil
}

// QueryUnreceivedAcknowledgements devolve, das sequences informadas, as que
// ainda tem commitment aqui, ou seja, cujo ack ainda nao chegou. Uma consulta so
// (as sequencias em aberto do channel), sem prova: e so um filtro.
func (c *Chain) QueryUnreceivedAcknowledgements(ctx core.QueryContext, seqs []uint64) ([]uint64, error) {
	emAberto, err := c.querySequenciasEmAberto()
	if err != nil {
		return nil, err
	}
	aberto := make(map[uint64]bool, len(emAberto))
	for _, seq := range emAberto {
		aberto[seq] = true
	}
	var unreceived []uint64
	for _, seq := range seqs {
		if aberto[seq] {
			unreceived = append(unreceived, seq)
		}
	}
	return unreceived, nil
}

// querySequenciasEmAberto devolve as sequencias dos pacotes enviados pelo
// channel que ainda tem commitment (sem ack nem timeout), em ordem.
func (c *Chain) querySequenciasEmAberto() ([]uint64, error) {
	bz, err := c.gw.evaluate("QueryPacketCommitmentSequences", c.PathEnd.PortID, c.PathEnd.ChannelID)
	if err != nil {
		return nil, err
	}
	if len(bz) == 0 {
		return nil, nil
	}
	partes := strings.Split(string(bz), ",")
	seqs := make([]uint64, len(partes))
	for i, parte := range partes {
		if seqs[i], err = strconv.ParseUint(parte, 10, 64); err != nil {
			return nil, fmt.Errorf("fabric: unexpected QueryPacketCommitmentSequences response %q: %w", bz, err)
		}
	}
	return seqs, nil
}

// querySentPacket busca no cc_ibc o pacote completo enviado numa sequence (o
// ibc-go só guarda o hash dele).
func (c *Chain) querySentPacket(seq uint64) (*chantypes.Packet, error) {
	bz, err := c.gw.evaluate("QuerySentPacket", c.PathEnd.PortID, c.PathEnd.ChannelID, strconv.FormatUint(seq, 10))
	if err != nil {
		return nil, err
	}
	var packet chantypes.Packet
	if err := json.Unmarshal(bz, &packet); err != nil {
		return nil, fmt.Errorf("fabric: cannot unmarshal sent packet %d: %w", seq, err)
	}
	return &packet, nil
}

// QueryUnfinalizedRelayPackets descobre os pacotes enviados por este Fabric
// que a outra chain ainda nao recebeu: le do cc_ibc os pacotes ainda em aberto
// (com commitment) e filtra com a outra chain. O nome vem da interface; no Fabric não existe "não finalizado",
// mas é aqui que o relayer acha os pacotes a entregar.
func (c *Chain) QueryUnfinalizedRelayPackets(ctx core.QueryContext, counterparty core.LightClientICS04Querier) (core.PacketInfoList, error) {
	// so os pacotes ainda com commitment: o SentPacketStore guarda o historico
	// inteiro, e um pacote ja resolvido (ack ou timeout) relayado de novo vira
	// um Timeout repetido a cada ciclo (o cc_ibc responde NOOP)
	emAberto, err := c.querySequenciasEmAberto()
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query packet commitments: %w", err)
	}

	// EventHeight não tem um equivalente real aqui (Fabric não indexa
	// eventos por altura histórica pro relayer, e Chain.Timestamp deste
	// módulo só aceita a altura atual). Usa a altura atual (mesma que LatestHeight
	// devolve) pros PacketInfo devolvidos - suficiente pro único
	// consumidor real (updateBacklogMetrics, telemetria), que só usa
	// EventHeight pra Timestamp() de uma chain que aceita esse valor.
	currentSeq, _, err := c.querySequence()
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query current sequence: %w", err)
	}
	eventHeight := clienttypes.NewHeight(0, currentSeq)

	var packets core.PacketInfoList
	for _, seq := range emAberto {
		packet, err := c.querySentPacket(seq)
		if err != nil {
			// Não deveria acontecer (a sequence só avança em SendPacket
			// bem-sucedido, que sempre grava o QuerySentPacket
			// correspondente antes de devolver) - ignora em vez de
			// derrubar a query inteira por causa de uma sequence
			// isolada.
			continue
		}
		packets = append(packets, &core.PacketInfo{Packet: *packet, EventHeight: eventHeight})
	}
	if len(packets) == 0 {
		return nil, nil
	}

	counterpartyHeader, err := counterparty.GetLatestFinalizedHeader(ctx.Context())
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to get counterparty latest finalized header: %w", err)
	}
	counterpartyCtx := core.NewQueryContext(ctx.Context(), counterpartyHeader.GetHeight())

	seqs, err := counterparty.QueryUnreceivedPackets(counterpartyCtx, packets.ExtractSequenceList())
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query counterparty for unreceived packets: %w", err)
	}
	return packets.Filter(seqs), nil
}

// queryReceivedHighSequence devolve a maior sequence recebida no channel: o
// limite ao procurar acks.
func (c *Chain) queryReceivedHighSequence() (uint64, error) {
	bz, err := c.gw.evaluate("QueryReceivedHighSequence", c.PathEnd.PortID, c.PathEnd.ChannelID)
	if err != nil {
		return 0, err
	}
	return strconv.ParseUint(string(bz), 10, 64)
}

// queryReceivedPacket busca no cc_ibc o pacote recebido numa sequence e o ack
// escrito para ele.
func (c *Chain) queryReceivedPacket(seq uint64) (*chantypes.Packet, []byte, error) {
	bz, err := c.gw.evaluate("QueryReceivedPacket", c.PathEnd.PortID, c.PathEnd.ChannelID, strconv.FormatUint(seq, 10))
	if err != nil {
		return nil, nil, err
	}
	var resp struct {
		Packet          chantypes.Packet `json:"packet"`
		Acknowledgement []byte           `json:"acknowledgement"`
	}
	if err := json.Unmarshal(bz, &resp); err != nil {
		return nil, nil, fmt.Errorf("fabric: cannot unmarshal received packet %d: %w", seq, err)
	}
	return &resp.Packet, resp.Acknowledgement, nil
}

// QueryUnfinalizedRelayAcknowledgements descobre os acks escritos por este
// Fabric que a chain de origem ainda não recebeu, do mesmo jeito que
// QueryUnfinalizedRelayPackets faz com os pacotes.
func (c *Chain) QueryUnfinalizedRelayAcknowledgements(ctx core.QueryContext, counterparty core.LightClientICS04Querier) (core.PacketInfoList, error) {
	highSeq, err := c.queryReceivedHighSequence()
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query received high sequence: %w", err)
	}

	currentSeq, _, err := c.querySequence()
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query current sequence: %w", err)
	}
	eventHeight := clienttypes.NewHeight(0, currentSeq)

	var packets core.PacketInfoList
	for seq := uint64(1); seq <= highSeq; seq++ {
		packet, ack, err := c.queryReceivedPacket(seq)
		if err != nil {
			// Canais UNORDERED não garantem sequences contíguas -
			// ignora sequences não encontradas em vez de derrubar a
			// query inteira.
			continue
		}
		packets = append(packets, &core.PacketInfo{Packet: *packet, Acknowledgement: ack, EventHeight: eventHeight})
	}
	if len(packets) == 0 {
		return nil, nil
	}

	counterpartyHeader, err := counterparty.GetLatestFinalizedHeader(ctx.Context())
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to get counterparty latest finalized header: %w", err)
	}
	counterpartyCtx := core.NewQueryContext(ctx.Context(), counterpartyHeader.GetHeight())

	seqs, err := counterparty.QueryUnreceivedAcknowledgements(counterpartyCtx, packets.ExtractSequenceList())
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to query counterparty for unreceived acknowledgements: %w", err)
	}
	return packets.Filter(seqs), nil
}

// proveAndQuery endossa ProveCommitment no cc_ibc, sem gravar (gw.endorse), e
// devolve o valor atual da chave, a prova (o endosso dessa transação) e a
// sequência atual como altura da prova.
func (c *Chain) proveAndQuery(icsPath string) ([]byte, []byte, clienttypes.Height, error) {
	result, err := c.gw.endorse("ProveCommitment", icsPath)
	if err != nil {
		return nil, nil, clienttypes.Height{}, err
	}
	value, err := base64.StdEncoding.DecodeString(string(result.Result))
	if err != nil {
		return nil, nil, clienttypes.Height{}, err
	}
	proofBz, err := marshalCommitmentProof(result)
	if err != nil {
		return nil, nil, clienttypes.Height{}, err
	}
	seqValue, _, err := c.querySequence()
	if err != nil {
		return nil, nil, clienttypes.Height{}, err
	}
	return value, proofBz, clienttypes.NewHeight(0, seqValue), nil
}

// marshalCommitmentProof monta e serializa a CommitmentProof do fabric-msp a
// partir do endosso capturado pelo gateway. O WriteSetIndex é 0 porque essas
// transações escrevem uma única chave.
func marshalCommitmentProof(result *endorsedResult) ([]byte, error) {
	proof := fabricmsp.CommitmentProof{
		Proposal:      result.Proposal,
		NsIndex:       result.NsIndex,
		WriteSetIndex: 0,
		Identities:    result.Idents,
		Signatures:    result.Sigs,
	}
	return gogoproto.Marshal(&proof)
}
