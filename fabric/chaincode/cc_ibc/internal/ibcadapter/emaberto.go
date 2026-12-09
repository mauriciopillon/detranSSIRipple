/*
Pacotes em aberto de um channel: os enviados que ainda tem commitment, ou seja,
sem ack nem timeout processados aqui.

O relayer usa essa lista para achar o que falta relayar sem percorrer todas as
sequencias ja enviadas (o SentPacketStore guarda o historico inteiro): o custo
fica no numero de pacotes em voo, e um pacote ja resolvido (ack ou timeout) nao
volta a ser relayado.
*/
package ibcadapter

import (
	"slices"

	sdk "github.com/cosmos/cosmos-sdk/types"
)

// SequenciasEmAberto devolve, em ordem crescente, as sequencias com commitment
// no channel
func (k Keeper) SequenciasEmAberto(ctx sdk.Context, portID, channelID string) []uint64 {
	estados := k.ChannelKeeper.GetAllPacketCommitmentsAtChannel(ctx, portID, channelID)
	seqs := make([]uint64, 0, len(estados))
	for _, e := range estados {
		seqs = append(seqs, e.Sequence)
	}
	slices.Sort(seqs)
	return seqs
}
