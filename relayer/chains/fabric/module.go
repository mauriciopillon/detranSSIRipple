/*
Module: o plugin do Fabric para o yui-relayer. É registrado em
relayer/main.go (fabric.Module{}), como os módulos tendermint e ethereum, e
faz o relayer reconhecer os "@type" do Fabric nos JSONs de config.
*/
package fabric

import (
	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	"github.com/hyperledger-labs/yui-relayer/config"
	"github.com/spf13/cobra"
)

// Module implementa o config.ModuleI do yui-relayer.
type Module struct{}

var _ config.ModuleI = (*Module)(nil)

const ModuleName = "fabric.chain"

// Name devolve o nome do módulo (fabric.chain).
func (Module) Name() string {
	return ModuleName
}

// RegisterInterfaces registra os tipos do módulo (ver codec.go).
func (Module) RegisterInterfaces(registry codectypes.InterfaceRegistry) {
	RegisterInterfaces(registry)
}

// GetCmd devolve um comando "fabric" vazio: o handshake e o relay usam os
// comandos genéricos do yrly (tx clients, tx connection, tx relay...).
func (Module) GetCmd(ctx *config.Context) *cobra.Command {
	return &cobra.Command{
		Use:   "fabric",
		Short: "manage fabric configuration",
	}
}
