// Package qbft registra o light client hb-qbft no module manager do simd.
//
// Não reimplementa nada: ClientState/ConsensusState/Header já existem, de
// verdade, no submodule vendorizado
// github.com/datachainlab/besu-ibc-relay-prover/module. Este módulo só registra o submodule no appmodule do simd
package qbft

import (
	"encoding/json"

	"github.com/grpc-ecosystem/grpc-gateway/runtime"
	"github.com/spf13/cobra"

	"cosmossdk.io/core/appmodule"

	"github.com/cosmos/cosmos-sdk/client"
	"github.com/cosmos/cosmos-sdk/codec"
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	sdkmodule "github.com/cosmos/cosmos-sdk/types/module"

	besuprovermodule "github.com/datachainlab/besu-ibc-relay-prover/module"
)

const ModuleName = besuprovermodule.QBFT_CLIENT_TYPE

var (
	_ sdkmodule.AppModuleBasic = (*AppModuleBasic)(nil)
	_ appmodule.AppModule      = (*AppModule)(nil)
)

// AppModuleBasic é o módulo básico do light client hb-qbft. Só
// RegisterInterfaces faz algo de verdade
type AppModuleBasic struct{}

func (AppModuleBasic) Name() string {
	return ModuleName
}

func (AppModule) IsOnePerModuleType() {}
func (AppModule) IsAppModule()        {}

func (AppModuleBasic) RegisterLegacyAminoCodec(*codec.LegacyAmino) {}

func (AppModuleBasic) RegisterInterfaces(registry codectypes.InterfaceRegistry) {
	(besuprovermodule.Module{}).RegisterInterfaces(registry)
}

func (AppModuleBasic) DefaultGenesis(cdc codec.JSONCodec) json.RawMessage {
	return nil
}

func (AppModuleBasic) ValidateGenesis(cdc codec.JSONCodec, config client.TxEncodingConfig, bz json.RawMessage) error {
	return nil
}

func (AppModuleBasic) RegisterGRPCGatewayRoutes(clientCtx client.Context, mux *runtime.ServeMux) {}

func (AppModuleBasic) GetTxCmd() *cobra.Command {
	return nil
}

func (AppModuleBasic) GetQueryCmd() *cobra.Command {
	return nil
}

// AppModule é o módulo do light client hb-qbft.
type AppModule struct {
	AppModuleBasic
}

// NewAppModule cria um novo AppModule do light client hb-qbft, nos moldes
// de ibctm.NewAppModule().
func NewAppModule() AppModule {
	return AppModule{}
}
