# Hands-on: Autenticação (AuthN/Z)

O comprador pede a transferência, o vendedor prova com AnonCreds que tem CNH e a CRLV da
placa (o comprador, só a CNH), o `cc_transferencia` verifica as provas no serviço de
credenciais e o `cc_veiculo` reserva o veículo. O pedido termina em `AGUARDANDO_PAGAMENTO`.

![AuthN/Z](../../svgs/authNZ.svg)

## Peças

| Peça | Onde | Papel |
|---|---|---|
| Indy-Besu | `indy-besu/` | VDR: DIDs, schemas, CredDefs e registros de revogação do Detran |
| Rede Fabric | `fabric/` | `cc_transferencia` (pedido e provas) e `cc_veiculo` (dono e reserva) |
| Serviço de credenciais | `credenciais/` | Emite, prova (carteiras de teste) e verifica AnonCreds; lê a Indy-Besu |

## Subir parte por parte

Confira antes com `docker ps` que nada está no ar.

```bash
make up-indy               # nó Indy-Besu com os contratos Indy no genesis
make up-fabric             # DetranNetwork e a identidade svc-detran
make up-servico            # serviço de credenciais em 0.0.0.0:8080
make configurar-processo   # artefatos do Detran na Indy-Besu e config do cc_transferencia
```

O `configurar-processo` publica (uma vez por rede) o DID, os schemas CNH/CRLV, as CredDefs e
os registros de revogação do Detran, e grava no `cc_transferencia` o DID do Detran, a URL do
serviço (pelo gateway da rede do Fabric, para os chaincodes alcançarem o host) e a CredDef da
CRLV.

Conferir:

```bash
export FABRIC_LOGGING_SPEC=ERROR
docker ps --format '{{.Names}}'
curl -s http://127.0.0.1:8080/saude
curl -s http://127.0.0.1:8080/artefatos | jq '{did, credenciais: [.credenciais[].nome]}'
./fabric/identidades/invocar.sh svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq
make logs-servico
```

## Credenciais pela CLI

```bash
make carteira-nova NOME=ana
make carteira-mostrar NOME=ana
make detran-emitir TIPO=CNH CARTEIRA=ana ATRIBUTOS="categoria=B validade=20310101"
make detran-emitir TIPO=CRLV CARTEIRA=ana ATRIBUTOS="placa=ABC1D23 validade=20271231"
make detran-emitidas
make detran-revogar TIPO=CNH INDICE=1
make detran-resolver                 # artefatos lidos direto da Indy-Besu
make did-resolver DID=did:ethr:0x... # documento de um DID
```

As carteiras de teste ficam em `credenciais/dados/carteiras/`. Na poc o serviço faz o papel
das carteiras; numa carteira real a prova sairia do celular do titular.

## Fluxo pelo terminal

Mesmos passos do front, direto no serviço e nos chaincodes:

```bash
export FABRIC_LOGGING_SPEC=ERROR   # sem os logs do gRPC do peer
INVOCAR=./fabric/identidades/invocar.sh
PLACA=ABC1D23
svc() { curl -s -X "$1" "http://127.0.0.1:8080$2" -H 'Content-Type: application/json' ${3:+-d "$3"}; }

# carteiras e credenciais
DID_V="$(svc POST /carteiras '{"nome":"vendedor"}' | jq -r .did)"
DID_C="$(svc POST /carteiras '{"nome":"comprador"}' | jq -r .did)"
svc POST /emitir '{"tipo":"CNH","carteira":"vendedor","valores":{"categoria":"B","validade":"20310101"}}'
CRLV="$(svc POST /emitir "{\"tipo\":\"CRLV\",\"carteira\":\"vendedor\",\"valores\":{\"placa\":\"$PLACA\",\"validade\":\"20271231\"}}" | jq -r .id)"
svc POST /emitir '{"tipo":"CNH","carteira":"comprador","valores":{"categoria":"AB","validade":"20300615"}}'

# veiculo do vendedor
$INVOCAR svc-detran cc_veiculo "{\"function\":\"CriarVeiculo\",\"Args\":[\"$PLACA\",\"Gol\",\"2020\",\"Prata\",\"$DID_V\",\"$CRLV\"]}"

# pedido de prova (nonce novo, uso unico) e prova da carteira: {pedido, prova, assinatura}
prova() {
	local p r
	p="$(svc POST /pedidos "{\"papel\":\"$2\",\"placa\":\"$PLACA\"}")"
	r="$(svc POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson r "$r" '{pedido: $id, prova: $r.prova, assinatura: $r.assinatura}'
}
PV="$(prova vendedor vendedor)"
PC="$(prova comprador comprador)"

# o cc_transferencia verifica as provas no servico (POST /verificar) e reserva o veiculo
$INVOCAR svc-detran cc_transferencia "$(jq -cn --arg p "$PLACA" --arg pv "$PV" --arg pc "$PC" \
	'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, "50000000000", "rVendedor", "rComprador"]}')"

$INVOCAR svc-detran cc_transferencia '{"function":"ListarPedidos","Args":[]}' query | jq
$INVOCAR svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" query | jq
```

O pedido sai em `AGUARDANDO_PAGAMENTO` e o veículo, `Em Transferência`. A solicitação é
recusada (`PROVA_RECUSADA`) se uma credencial estiver revogada ou vencida, se o DID estiver
desativado na Indy-Besu ou se o comprador não tiver carteira no serviço; e `VEICULO_RESERVADO`
se a placa já tiver pedido aberto.

## Testes

| Alvo | O que cobre | Precisa no ar |
|---|---|---|
| `make test-credenciais` | Emissão, prova, revogação e verificação AnonCreds, sem rede | nada |
| `make teste-emissao` | Emissão, provas e revogação contra a Indy-Besu | `up-indy` |
| `make teste-servico` | Serviço por HTTP: prova válida, assinatura de outra carteira, predicado falso, revogada | `up-indy`, `up-servico` |
| `make fluxo-feliz` | AuthN/Z nos chaincodes: CNH revogada, DID desativado e comprador sem carteira recusados; pedido criado; segunda reserva recusada | `up-indy`, `up-fabric`, `configurar-processo`, `up-servico` |

## Derrubar

```bash
make down-servico down-fabric down-indy
```
