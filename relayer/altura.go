/*
alturaModule: modulo com um unico comando, "yrly altura [chain-id]", que
imprime a altura atual da chain. O yrly nao tem consulta de altura,
e ela e o teste mais simples de que a config da chain esta certa e
a chain responde.
*/
package main

import (
	"fmt"

	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	"github.com/hyperledger-labs/yui-relayer/config"
	"github.com/spf13/cobra"
)

type alturaModule struct{}

var _ config.ModuleI = alturaModule{}

// Name devolve o nome do modulo.
func (alturaModule) Name() string { return "altura" }

// RegisterInterfaces nao registra nada: o modulo nao tem tipos proprios.
func (alturaModule) RegisterInterfaces(codectypes.InterfaceRegistry) {}

// GetCmd devolve o comando altura.
func (alturaModule) GetCmd(ctx *config.Context) *cobra.Command {
	return &cobra.Command{
		Use:   "altura [chain-id]",
		Short: "Mostra a altura atual da chain",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			chain, err := ctx.Config.GetChain(args[0])
			if err != nil {
				return err
			}
			h, err := chain.LatestHeight(cmd.Context())
			if err != nil {
				return err
			}
			fmt.Println(h)
			return nil
		},
	}
}
