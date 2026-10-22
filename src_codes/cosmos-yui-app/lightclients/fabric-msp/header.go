/*
Header do fabric-msp: a mensagem do MsgUpdateClient.

Não é um header de bloco. É um pacote de atualização com até três partes (pelo
menos uma precisa vir preenchida):
  - ChaincodeHeader: uma sequência nova, com a prova de que o cc_ibc a gravou;
  - ChaincodeInfo: mudança no chaincode ou nas políticas dele;
  - MSPHeaders: entrada, mudança ou congelamento de organizações.

O relayer do projeto só manda ChaincodeHeader; as outras duas partes estão
implementadas, mas não são usadas na rede do projeto.

Também ficam aqui os construtores de ChaincodeHeader, ChaincodeID e
ChaincodeInfo.
*/
package fabric_msp

import (
	"errors"

	clienttypes "github.com/cosmos/ibc-go/v8/modules/core/02-client/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"
	fabricpeer "github.com/hyperledger/fabric-protos-go-apiv2/peer"
)

var _ exported.ClientMessage = (*Header)(nil)

// NewHeader monta o Header com as partes informadas (as que não vierem ficam
// nil).
func NewHeader(chaincodeHeader *ChaincodeHeader, chaincodeInfo *ChaincodeInfo, mspHeaders *MSPHeaders) *Header {
	return &Header{ChaincodeHeader: chaincodeHeader, ChaincodeInfo: chaincodeInfo, MspHeaders: mspHeaders}
}

// ClientType devolve "fabric-msp".
func (h *Header) ClientType() string {
	return ClientType
}

// GetHeight devolve a sequência do ChaincodeHeader; sem ele a altura é zero,
// porque a atualização não avança o client.
func (h *Header) GetHeight() exported.Height {
	if h.ChaincodeHeader == nil {
		return clienttypes.ZeroHeight()
	}
	return clienttypes.NewHeight(0, h.ChaincodeHeader.Sequence.Value)
}

// ValidateBasic exige pelo menos uma das três partes.
func (h *Header) ValidateBasic() error {
	if h.ChaincodeHeader == nil && h.ChaincodeInfo == nil && h.MspHeaders == nil {
		return errors.New("either ChaincodeHeader, ChaincodeInfo or MSPHeaders must be non-nil")
	}
	return nil
}

// NewChaincodeHeader monta um ChaincodeHeader com sequência e timestamp, ainda
// sem prova.
func NewChaincodeHeader(seq uint64, timestamp int64) ChaincodeHeader {
	return ChaincodeHeader{Sequence: Sequence{Value: seq, Timestamp: timestamp}}
}

// NewChaincodeID monta o identificador do chaincode (path, nome e versão), no
// formato do Fabric.
func NewChaincodeID(path, name, version string) ChaincodeID {
	return ChaincodeID{Path: path, Name: name, Version: version}
}

// NewChaincodeInfo monta o ChaincodeInfo: channel, chaincode e as duas
// políticas (endosso e IBC).
func NewChaincodeInfo(channelID string, ccID ChaincodeID, endorsementPolicy, ibcPolicy []byte) ChaincodeInfo {
	return ChaincodeInfo{
		ChannelId:         channelID,
		ChaincodeId:       ccID,
		EndorsementPolicy: endorsementPolicy,
		IbcPolicy:         ibcPolicy,
	}
}

// GetFabricChaincodeID converte para o peer.ChaincodeID do Fabric, usado para
// conferir se a prova veio do chaincode certo.
func (ci ChaincodeInfo) GetFabricChaincodeID() *fabricpeer.ChaincodeID {
	return &fabricpeer.ChaincodeID{
		Path:    ci.ChaincodeId.Path,
		Name:    ci.ChaincodeId.Name,
		Version: ci.ChaincodeId.Version,
	}
}
