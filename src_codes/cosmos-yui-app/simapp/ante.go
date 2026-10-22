/*
AnteHandler: o "porteiro" que roda antes de toda transação.

Antes de qualquer mensagem ser executada, cada tx passa por uma fila de
checagens (decorators): formato válido, timeout, cobrança de gas e taxa,
assinatura correta e incremento da sequência da conta. Se uma falha, a tx é
rejeitada sem tocar no estado.

O único item ligado ao IBC é o último, RedundantRelayDecorator: ele descarta
pacotes que outro relayer já entregou, para não pagar duas vezes pelo mesmo
relay.
*/
package simapp

import (
	"errors"

	sdk "github.com/cosmos/cosmos-sdk/types"
	"github.com/cosmos/cosmos-sdk/x/auth/ante"

	ibcante "github.com/cosmos/ibc-go/v8/modules/core/ante"
	"github.com/cosmos/ibc-go/v8/modules/core/keeper"
)

// HandlerOptions são as opções necessárias para construir um AnteHandler padrão do SDK.
type HandlerOptions struct {
	ante.HandlerOptions
	IBCKeeper *keeper.Keeper
}

// NewAnteHandler retorna um AnteHandler que verifica e incrementa números de
// sequência, verifica assinaturas e números de conta, e deduz as taxas do
// primeiro signatário.
func NewAnteHandler(options HandlerOptions) (sdk.AnteHandler, error) {
	if options.AccountKeeper == nil {
		return nil, errors.New("account keeper is required for ante builder")
	}

	if options.BankKeeper == nil {
		return nil, errors.New("bank keeper is required for ante builder")
	}

	if options.SignModeHandler == nil {
		return nil, errors.New("sign mode handler is required for ante builder")
	}

	anteDecorators := []sdk.AnteDecorator{
		ante.NewSetUpContextDecorator(), // AnteDecorator mais externo. SetUpContext deve ser chamado primeiro
		ante.NewExtensionOptionsDecorator(options.ExtensionOptionChecker),
		ante.NewValidateBasicDecorator(),
		ante.NewTxTimeoutHeightDecorator(),
		ante.NewValidateMemoDecorator(options.AccountKeeper),
		ante.NewConsumeGasForTxSizeDecorator(options.AccountKeeper),
		ante.NewDeductFeeDecorator(options.AccountKeeper, options.BankKeeper, options.FeegrantKeeper, options.TxFeeChecker),
		ante.NewSetPubKeyDecorator(options.AccountKeeper), // SetPubKeyDecorator deve ser chamado antes de todos os decorators de verificação de assinatura
		ante.NewValidateSigCountDecorator(options.AccountKeeper),
		ante.NewSigGasConsumeDecorator(options.AccountKeeper, options.SigGasConsumer),
		ante.NewSigVerificationDecorator(options.AccountKeeper, options.SignModeHandler),
		ante.NewIncrementSequenceDecorator(options.AccountKeeper),
		ibcante.NewRedundantRelayDecorator(options.IBCKeeper),
	}

	return sdk.ChainAnteDecorators(anteDecorators...), nil
}
