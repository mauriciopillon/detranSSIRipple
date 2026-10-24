/*
MsgID: o identificador de uma Msg enviada ao Fabric, que é o id da transação.
O core do yui-relayer usa esse id para buscar o resultado depois
(GetMsgResult).
*/
package fabric

import "github.com/hyperledger-labs/yui-relayer/core"

var _ core.MsgID = (*MsgID)(nil)

// Is_MsgID é o marcador exigido pela interface core.MsgID.
func (*MsgID) Is_MsgID() {}

// NewMsgID cria o MsgID a partir do id da transação.
func NewMsgID(txID string) *MsgID {
	return &MsgID{TxId: txID}
}
