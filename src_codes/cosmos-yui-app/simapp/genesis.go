/*
Formato do genesis da aplicação.

O genesis.json é um mapa "nome do módulo -> JSON do estado inicial dele"
(bank, staking, ibc, transfer...). No InitChain cada módulo recebe só a sua
parte. O conteúdo é preenchido pelo simd init e pelos comandos simd genesis
do init_chain.sh.
*/
package simapp

import (
	"encoding/json"
)

// GenesisState da blockchain é representado aqui como um mapa de mensagens
// json brutas indexadas por uma string identificadora.
// O identificador é usado para determinar a qual módulo pertence a informação
// de genesis, para que possa ser roteada corretamente durante o init chain.
// Dentro desta aplicação, a informação padrão de genesis é obtida a partir do
// ModuleBasicManager, que popula o json a partir de cada objeto BasicModule
// fornecido a ele durante a inicialização.
type GenesisState map[string]json.RawMessage
