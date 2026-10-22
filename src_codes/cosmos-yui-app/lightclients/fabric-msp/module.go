/*
Casca de módulo que o ibc-go v8 exige para um light client novo aparecer no
ModuleManager do simd (app.go). Só o RegisterInterfaces faz algo de verdade;
o resto são métodos vazios. Mesmo formato de lightclients/besu-qbft/module.go.
*/
package fabric_msp

import (
	"encoding/json"

	"github.com/grpc-ecosystem/grpc-gateway/runtime"
	"github.com/spf13/cobra"

	"cosmossdk.io/core/appmodule"

	"github.com/cosmos/cosmos-sdk/client"
	"github.com/cosmos/cosmos-sdk/codec"
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	sdkmodule "github.com/cosmos/cosmos-sdk/types/module"
)

// ModuleName é o mesmo client type que o light client usa, "fabric-msp"
// (mesma convenção de 07-tendermint/hb-qbft: nome do módulo = client type).
const ModuleName = ClientType

var (
	_ sdkmodule.AppModuleBasic = (*AppModuleBasic)(nil)
	_ appmodule.AppModule      = (*AppModule)(nil)
)

// AppModuleBasic é o módulo básico do light client fabric-msp. Só
// RegisterInterfaces faz algo de verdade
type AppModuleBasic struct{}

// Name devolve o nome do módulo: o próprio client type (fabric-msp).
func (AppModuleBasic) Name() string {
	return ModuleName
}

// IsOnePerModuleType é um marcador exigido pela interface appmodule.
func (AppModule) IsOnePerModuleType() {}

// IsAppModule é um marcador exigido pela interface appmodule.
func (AppModule) IsAppModule() {}

// RegisterLegacyAminoCodec não faz nada: o light client não usa Amino.
func (AppModuleBasic) RegisterLegacyAminoCodec(*codec.LegacyAmino) {}

// RegisterInterfaces registra os tipos do light client (ver codec.go).
func (AppModuleBasic) RegisterInterfaces(registry codectypes.InterfaceRegistry) {
	RegisterInterfaces(registry)
}

// DefaultGenesis devolve nil: o módulo não tem genesis próprio.
func (AppModuleBasic) DefaultGenesis(cdc codec.JSONCodec) json.RawMessage {
	return nil
}

// ValidateGenesis não tem genesis para validar.
func (AppModuleBasic) ValidateGenesis(cdc codec.JSONCodec, config client.TxEncodingConfig, bz json.RawMessage) error {
	return nil
}

// RegisterGRPCGatewayRoutes não registra rotas REST.
func (AppModuleBasic) RegisterGRPCGatewayRoutes(clientCtx client.Context, mux *runtime.ServeMux) {}

// GetTxCmd devolve nil: não há comandos de tx.
func (AppModuleBasic) GetTxCmd() *cobra.Command {
	return nil
}

// GetQueryCmd devolve nil: não há comandos de query.
func (AppModuleBasic) GetQueryCmd() *cobra.Command {
	return nil
}

// AppModule é o módulo do light client fabric-msp.
type AppModule struct {
	AppModuleBasic
}

// NewAppModule cria o AppModule usado em app.go, como o ibctm.NewAppModule().
func NewAppModule() AppModule {
	return AppModule{}
}
