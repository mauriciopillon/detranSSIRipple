/*
Ponto de entrada do binário simd, o executável da chain Cosmos.
O app (simapp/app.go) define a chain: módulos, IBC e regras de estado. Este
binário empacota esse app e expõe tudo por linha de comando. O mesmo simd é
usado para. Os comandos são montados em cmd/root.go.
*/
package main

import (
	"os"

	"cosmossdk.io/log"

	svrcmd "github.com/cosmos/cosmos-sdk/server/cmd"

	"github.com/rianvalcanaia/cosmos-yui-app/simapp"
	"github.com/rianvalcanaia/cosmos-yui-app/simapp/simd/cmd"
)

func main() {
	rootCmd := cmd.NewRootCmd()
	if err := svrcmd.Execute(rootCmd, "", simapp.DefaultNodeHome); err != nil {
		log.NewLogger(rootCmd.OutOrStderr()).Error("failure when running app", "err", err)
		os.Exit(1)
	}
}
