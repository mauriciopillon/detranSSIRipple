# Proveniência deste diretório

Este não é um submódulo git nem um fork ao vivo — é um subconjunto
**vendorizado** (copiado verbatim) do repositório
[`hyperledger/fabric`](https://github.com/hyperledger/fabric), tag
`v3.1.1`, commit `435a7f1a780a128756fb2f72bf4cad164bf13fbb`.

## Por que vendorizado, e não importado como dependência normal

O `go.mod` real do `hyperledger/fabric`, mesmo na tag `v3.1.1`, ainda
declara `module github.com/hyperledger/fabric` (sem sufixo `/v3`) — o
que viola a regra de versionamento semântico de import do Go para
módulos v2+. `go get github.com/hyperledger/fabric@v3.1.1` (e também
com o path `/v3`) falha com:

```
invalid version: module contains a go.mod file, so module path must
match major version ("github.com/hyperledger/fabric/v3")
```

Ou seja: não é possível puxar essa dependência via `go get` normal
nessa versão. A solução (ver
`YUI_Relayer/.claude/nextsteps.md` T28) foi vendorizar só o
subconjunto fechado de pacotes realmente necessário para a
verificação de política de endosso do light client `fabric-msp`
(`bcs/cosmos/app/lightclients/fabric-msp/`), com um `go.mod` local
declarando o mesmo nome de módulo que o Fabric já usa — permitindo que
`bcs/cosmos/app/go.mod` resolva via `replace
github.com/hyperledger/fabric => ../../src_codes/hyperledger-fabric-msp`
sem precisar reescrever nenhum import interno dos arquivos copiados.

## O que foi copiado

Todo `.go` não-teste dos pacotes que compõem o grafo de imports
fechado (rastreado arquivo por arquivo, nenhum alcança `core/ledger`
completo, `internal/peer/`, `orderer/` etc. do monorepo real):

**T28** (política de endosso):
- `msp/` — MSP (Membership Service Provider) tipo FABRIC/X.509
- `common/cauthdsl/` — avaliador de política de assinatura
  (`SignaturePolicyEnvelope`)
- `common/policies/` — abstração `policies.Policy`/gerente de políticas
- `common/policydsl/` — parser/builder de expressões de política
  (`AND(...)`, `OR(...)`)
- `protoutil/` — utilitários de assinatura/serialização
  (`SignedData` etc.)
- `common/util/` — utilitários genéricos usados por `protoutil`
- `internal/pkg/identity/` — abstração de identidade assinante

**T29** (commitment/rwset — `VerifyEndorsedCommitment`):
- `core/ledger/kvledger/txmgmt/rwsetutil/{rwset_proto_util.go,kvrwset_proto_util.go}`
  — `TxRwSet`/`NsRwSet`/`FromProtoBytes`/`ToProtoBytes`, pra
  desserializar (e, em teste, construir) o read-write set endossado de
  um `ProposalResponsePayload`
- `core/ledger/internal/version/`, `core/ledger/util/`,
  `common/ledger/util/` — dependências folha de `rwsetutil` (nenhuma
  alcança mais nada)

Não copiado: `msp/cache` (wrapper de cache opcional), o pacote
`ledger`/`RWSetBuilder` completo (não usado — `TxRwSet` já monta via
struct literal + `ToProtoBytes()`, sem precisar do builder nem de
`ledger.TxSimulationResults`), nem nenhum arquivo de teste (`_test.go`).

## Licença

Apache License 2.0 (ver `LICENSE`/`NOTICE` neste diretório, copiados do
mesmo commit) — mesma licença do `hyperledger/fabric` original.
