[⬅ Voltar ao README](../../README.md)

# Autenticação (AuthN/Z)

O comprador pede a transferência, o vendedor prova com AnonCreds que tem CNH e a CRLV da
placa (o comprador, só a CNH), o front verifica as provas no serviço de credenciais, que
devolve os atestados (vereditos assinados com Ed25519), o `cc_transferencia` confere a
assinatura com a chave do serviço na Config e o `cc_veiculo` reserva o veículo. O pedido
termina em `AGUARDANDO_PAGAMENTO`.

![AuthN/Z](../svgs/authNZ.svg)

## Subir parte por parte

Confira antes com `docker ps` que nada está no ar.

```bash
make env                   # ferramentas em versoes fixas (.tools) e .venv
source .tools/ativar       # forge, cast, go, node, jq e yq do .tools neste terminal
make up-indy               # 4 validadores Indy-Besu com os contratos Indy no genesis
make up-fabric             # DetranNetwork Fabric
make up-servico            # serviço de credenciais em container (127.0.0.1:8080)
make configurar-processo   # artefatos do Detran na Indy-Besu e config do cc_transferencia
```

O `configurar-processo` publica o DID, os schemas CNH/CRLV, as CredDefs e
os registros de revogação do Detran, e grava no `cc_transferencia` o DID do Detran, a URL do
serviço (`http://detran_servico:8080`: o serviço e os chaincodes estão na rede do Fabric) e
a CredDef da CRLV.

Conferir:

```bash
# mostra somente erros do peer CLI
export FABRIC_LOGGING_SPEC=ERROR

# verificar os containers 
docker ps --format '{{.Names}}'

# servico de credenciais
curl -s http://127.0.0.1:8080/saude
curl -s http://127.0.0.1:8080/artefatos | jq '{did, credenciais: [.credenciais[].nome]}'

# consulta configuracoes no world state 
./fabric/identidades/invocar.sh svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq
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
das carteiras; Em um servico real o cliente emitiria a nova VP

## Fluxo pelo terminal

Mesmos passos do front, direto no serviço e nos chaincodes. Primeiro o cadastro, que vem
antes do AuthN/Z; depois os passos seguem a numeração do diagrama.

**1. Preparar o terminal**

```bash
# declaracao de variaveis
export FABRIC_LOGGING_SPEC=ERROR
INVOCAR=./fabric/identidades/invocar.sh
PLACA=ABC1D23

# chamada ao servico de credenciais: svc <metodo> <caminho> [corpo]
svc() { curl -s -X "$1" "http://127.0.0.1:8080$2" -H 'Content-Type: application/json' ${3:+-d "$3"}; }

# resposta de uma carteira a um pedido de prova: {pedido, prova, assinatura}
responder() {
	local r
	r="$(svc POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$2")" '{carteira: $c, pedido: $p}')")"
	jq -cn --arg id "$(jq -r .id <<<"$2")" --argjson r "$r" '{pedido: $id, prova: $r.prova, assinatura: $r.assinatura}'
}

# verificacao da resposta no servico: o atestado (veredito assinado) vai ao chaincode
atestar() {
	svc POST /verificar "$1" | jq -c '.atestado // .'
}
```

**2. Cadastro (antes do AuthN/Z)**

Carteiras com DID, credenciais emitidas pelo Detran e o veículo no `cc_veiculo`. É o que o
diagrama considera já registrado.

```bash
# carteiras com DID (o endereco do DID e tambem a conta XRPL da parte)
DID_V="$(svc POST /carteiras '{"nome":"vendedor"}' | jq -r .did)"
DID_C="$(svc POST /carteiras '{"nome":"comprador"}' | jq -r .did)"

# CNH do vendedor e do comprador
svc POST /emitir '{"tipo":"CNH","carteira":"vendedor","valores":{"categoria":"B","validade":"20310101"}}'
svc POST /emitir '{"tipo":"CNH","carteira":"comprador","valores":{"categoria":"AB","validade":"20300615"}}'

# CRLV da placa na carteira do vendedor
CRLV="$(svc POST /emitir "{\"tipo\":\"CRLV\",\"carteira\":\"vendedor\",\"valores\":{\"placa\":\"$PLACA\",\"validade\":\"20271231\"}}" | jq -r .id)"

# veiculo do vendedor no cc_veiculo, com a CRLV emitida
$INVOCAR svc-detran cc_veiculo "{\"function\":\"CriarVeiculo\",\"Args\":[\"$PLACA\",\"Gol\",\"2020\",\"Prata\",\"$DID_V\",\"$CRLV\"]}"
```

**3. Comprador solicita a transferência (passo 1 do diagrama)**

```bash
# valor do veiculo em axrp
VALOR=1000000000000000000
```

**4. Front emite os pedidos de prova (passo 2)**

```bash
# pedido de prova do vendedor (CNH e CRLV)
PED_V="$(svc POST /pedidos "{\"papel\":\"vendedor\",\"placa\":\"$PLACA\"}")"

# pedido de prova do comprador (CNH); a placa vai no pedido que ele assina
PED_C="$(svc POST /pedidos "{\"papel\":\"comprador\",\"placa\":\"$PLACA\"}")"
```

**5. Vendedor responde com a VP (passos 3 e 4)**

```bash
# prova da CNH e da CRLV da placa + pedido (papel, placa e nonce) assinado com a chave do DID
PV="$(responder vendedor "$PED_V")"
```

**6. Comprador responde com a VP (passos 5 e 6)**

```bash
# prova da CNH + pedido (papel, placa e nonce) assinado com a chave do DID
PC="$(responder comprador "$PED_C")"
```

**7. Verificação, SolicitarTransferencia e reserva (passos 7 a 16)**

```bash
# POST /verificar para cada prova: o servico resolve schema, CredDef e revogacao na
# Indy-Besu e devolve o atestado (papel, placa e nonce do pedido, titular, CredDefs,
# validade de 120 s), assinado com a chave Ed25519 do servico
AV="$(atestar "$PV")"
AC="$(atestar "$PC")"
jq -r .dados <<<"$AV" | jq

# o cc_transferencia confere a assinatura com a chaveServico da Config (sem chamar o
# servico), o papel, a placa, a validade e o nonce ainda nao usado; o cc_veiculo
# reserva o veiculo
$INVOCAR svc-detran cc_transferencia "$(jq -cn --arg p "$PLACA" --arg pv "$AV" --arg pc "$AC" --arg v "$VALOR" \
	'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, $v]}')"

# a chave que o chaincode usa e a do servico
$INVOCAR svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq -r .chaveServico
svc GET /chave | jq -r .chave
```

**8. Pedido criado (passos 17 e 18)**

```bash
# pedido em AGUARDANDO_PAGAMENTO
$INVOCAR svc-detran cc_transferencia '{"function":"ListarPedidos","Args":[]}' query | jq

# veiculo Em Transferência
$INVOCAR svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" query | jq
```

O pedido sai em `AGUARDANDO_PAGAMENTO` e o veículo, `Em Transferência`. O serviço recusa a
prova (sem atestado) se uma credencial estiver revogada ou vencida, se o DID estiver
desativado na Indy-Besu ou se o comprador não tiver carteira no serviço. O `cc_transferencia`
recusa o atestado adulterado, de outro papel ou de outra chave (`ATESTADO_INVALIDO`), de
outra placa (`PLACA_DIVERGENTE`), vencido (`ATESTADO_EXPIRADO`) ou com o pedido de prova já
usado em outra transferência (`PROVA_REUTILIZADA`); e `VEICULO_RESERVADO` se a placa já
tiver pedido aberto.

## Testes

| Alvo | O que cobre | Precisa no ar |
|---|---|---|
| `make test-credenciais` | Emissão, prova, revogação e verificação AnonCreds, sem rede | nada |
| `make teste-emissao` | Emissão, provas e revogação contra a Indy-Besu | `up-indy` |
| `make teste-servico` | Serviço por HTTP: prova válida e atestado, assinatura de outra carteira ou só do nonce, pedido sem placa, predicado falso, revogada | `up-indy`, `up-fabric`, `up-servico` |
| `make fluxo-feliz` | AuthN/Z: CNH revogada, DID desativado e comprador sem carteira recusados pelo serviço; atestado adulterado, de outro papel, de outra placa e reutilizado recusados pelo chaincode; pedido criado; segunda reserva recusada | `up-indy`, `up-fabric`, `configurar-processo`, `up-servico` |

## Derrubar

```bash
make down-servico down-fabric down-indy
```

---

[⬅ Voltar ao README](../../README.md)
