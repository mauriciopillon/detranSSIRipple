/*
Envio das Msgs de um ciclo do relayer ao Fabric.

Cada Msg e uma transacao do cc_ibc, e o submit espera o commit. Enviadas uma
a uma, N acks custam N commits seguidos (~0,45 s cada na baia: 25 acks, ~11 s).

As Acknowledgement seguidas vao em paralelo (ate envioParalelo por vez), cada
uma na sua transacao: um ack so grava chaves do proprio pacote (apaga o
commitment; o app de mensagens guarda o ack pela sequencia; o ICS-20 so mexe
em saldo no ack de erro), entao elas nao conflitam entre si. O resto fica em
serie e na ordem:
  - UpdateClient antes: as provas dos acks sao verificadas contra o estado de
    consenso que ele grava, entao ele precisa estar no ledger antes do
    endosso dos acks;
  - RecvPacket grava a maior sequencia recebida do channel (recvhigh), comum
    a todos, e Timeout pode devolver saldo: em paralelo conflitariam.

Uma transacao so com todas as Msgs nao serve: o app de mensagens emite um
evento por ack, e o Fabric guarda um evento por transacao.
*/
package fabric

import (
	"context"
	"errors"
	"sync"

	sdk "github.com/cosmos/cosmos-sdk/types"
	chantypes "github.com/cosmos/ibc-go/v8/modules/core/04-channel/types"

	"github.com/hyperledger-labs/yui-relayer/core"
)

// transacoes do mesmo grupo em voo ao mesmo tempo
const envioParalelo = 16

type enviarMsg func(context.Context, sdk.Msg) (core.MsgID, error)

// emParalelo diz se a Msg pode ir junto com as vizinhas do mesmo tipo
func emParalelo(msg sdk.Msg) bool {
	_, ok := msg.(*chantypes.MsgAcknowledgement)
	return ok
}

// enviarMsgs envia as Msgs na ordem, com cada sequencia de Acknowledgement em
// paralelo, e devolve os ids na ordem das Msgs. Para no primeiro grupo com
// erro (as transacoes ja confirmadas ficam; o core tenta o resto no proximo
// ciclo, como antes).
func enviarMsgs(ctx context.Context, msgs []sdk.Msg, enviar enviarMsg) ([]core.MsgID, error) {
	ids := make([]core.MsgID, len(msgs))
	for i := 0; i < len(msgs); {
		fim := i + 1
		if emParalelo(msgs[i]) {
			for fim < len(msgs) && emParalelo(msgs[fim]) {
				fim++
			}
		}
		if err := enviarGrupo(ctx, msgs[i:fim], ids[i:fim], enviar); err != nil {
			return nil, err
		}
		i = fim
	}
	return ids, nil
}

// enviarGrupo envia as Msgs do grupo ao mesmo tempo (uma so: direto) e espera
// todas; devolve os erros juntos
func enviarGrupo(ctx context.Context, msgs []sdk.Msg, ids []core.MsgID, enviar enviarMsg) error {
	if len(msgs) == 1 {
		id, err := enviar(ctx, msgs[0])
		ids[0] = id
		return err
	}
	erros := make([]error, len(msgs))
	vagas := make(chan struct{}, envioParalelo)
	var wg sync.WaitGroup
	for k, msg := range msgs {
		vagas <- struct{}{}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer func() { <-vagas }()
			ids[k], erros[k] = enviar(ctx, msg)
		}()
	}
	wg.Wait()
	return errors.Join(erros...)
}
