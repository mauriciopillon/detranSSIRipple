/*
yrly do IC_Detran: o yui-relayer com os modulos das chains do projeto.
Adaptado do relayer do Interoperabilidade_YUI, com os modulos Fabric,
Besu e Tendermint (usado pela XRPLEVM).
*/
package main

import (
	"log"

	tendermint "github.com/hyperledger-labs/yui-relayer/chains/tendermint/module"
	"github.com/hyperledger-labs/yui-relayer/cmd"

	besuqbft "github.com/datachainlab/besu-ibc-relay-prover/module"
	ethereum "github.com/datachainlab/ethereum-ibc-relay-chain/pkg/relay/ethereum"
	hd "github.com/datachainlab/ibc-hd-signer/pkg/hd"

	fabric "github.com/rianvalcanaia/ic-detran/relayer/chains/fabric"
)

func main() {
	if err := cmd.Execute(
		// registra a chain e o prover Tendermint usados pela XRPLEVM
		tendermint.Module{},
		// registra a chain EVM, usado pela chain besu
		ethereum.Module{},
		// registra o signer HD, deriva do mnemonico a chave que assina as txs no besu
		hd.Module{},
		// registra o prover QBFT, gera as provas do besu verificadas pelo hb-qbft no fabric
		besuqbft.Module{},
		// registra chain + prover fabric, provas verificadas pelo fabric-msp no besu
		fabric.Module{},
		// comando "altura [chain-id]", para conferir se o relayer alcanca a chain
		alturaModule{},
	); err != nil {
		log.Fatal(err)
	}
}
