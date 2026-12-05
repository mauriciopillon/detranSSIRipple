#!/usr/bin/env bash
# Servico AnonCreds do Detran, pelo HTTP:
#   prova valida (com o titular e os hashes das CredDefs) -> mesma prova de novo
#   (mesma resposta) e outra prova para o mesmo pedido (recusa) -> assinatura de
#   outra carteira -> predicado falso -> credencial revogada
# Uso: ./teste_servico.sh   (indy_besu no ar e o servico em SERVICO, padrao
#      http://127.0.0.1:8080: make up-servico)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/../../../relayer/scripts/utils.sh"

SERVICO="${SERVICO:-http://127.0.0.1:8080}"
DADOS="${DETRAN_DADOS:-$SCRIPT_DIR/../../dados}"
SUFIXO="$(date +%H%M%S)"
VENDEDOR="vendedor-$SUFIXO"
COMPRADOR="comprador-$SUFIXO"
PLACA="${PLACA:-T21$SUFIXO}"
FALHAS=0

confere() {
	if [[ "$2" == "$3" ]]; then
		successln "$1: $2"
	else
		errorln "$1: esperado '$3', obtido '$2'"
		FALHAS=$((FALHAS + 1))
	fi
}

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# pedido novo do papel; imprime {id, pedido}
pedido() {
	chama POST /pedidos "$(jq -cn --arg p "$1" --arg placa "${2:-}" '{papel: $p, placa: $placa}')"
}

# Uso: provar <carteira> <pedido> -> {prova, assinatura, usadas}
provar() {
	chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$2" '{carteira: $c, pedido: $p}')"
}

# Uso: verificar <id do pedido> <prova> <assinatura> -> veredito
verificar() {
	chama POST /verificar "$(jq -cn --arg id "$1" --argjson prova "$2" --arg a "$3" '{pedido: $id, prova: $prova, assinatura: $a}')"
}

# Uso: mensagem <{id, pedido}> -> texto que o titular assina (nome do pedido e nonce)
mensagem() {
	jq -r '"Detran: \(.pedido.name)\nnonce: \(.pedido.nonce)"' <<<"$1"
}

# veredito resumido: "true" ou o motivo/erro
resumo() {
	jq -r 'if .valida == true then "true" elif .motivo then .motivo else .erro end'
}

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
DID_DETRAN="$(chama POST /artefatos | jq -r .did)"
detail "Detran: $DID_DETRAN"

infoln "Carteiras e emissao (placa $PLACA)"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" | jq -c .
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')")"
jq -c . <<<"$CRLV"
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" | jq -c .

infoln "Prova valida do vendedor"
P="$(pedido vendedor "$PLACA")"
ID="$(jq -r .id <<<"$P")"
R="$(provar "$VENDEDOR" "$(jq -c .pedido <<<"$P")")"
confere "credenciais usadas" "$(jq -r '[.usadas[].tipo] | sort | join(",")' <<<"$R")" "CNH,CRLV"
V="$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$(jq -r .assinatura <<<"$R")")"
confere "veredito" "$(resumo <<<"$V")" "true"
confere "titular (quem assinou o pedido)" "$(jq -r .titular <<<"$V")" "$DID_VENDEDOR"
confere "placa revelada" "$(jq -r .revelados.crlv.placa <<<"$V")" "$PLACA"
confere "CredDefs emitidas pelo Detran" "$(jq -r '[.credDefs[].emissor] | unique | join(",")' <<<"$V")" "$DID_DETRAN"
confere "hash da CredDef = keccak do id" "$(jq -r '.credDefs[0].hash' <<<"$V")" "$(cast keccak "$(jq -r '.credDefs[0].id' <<<"$V")")"
confere "hash do documento do titular" "$(jq -r .hashDocumento <<<"$V")" "$(chama GET "/dids/$DID_VENDEDOR" | jq -r .hashDocumento)"

infoln "Atestado (veredito assinado para o cc_transferencia)"
CHAVE="$(chama GET /chave)"
confere "chave ed25519 de 32 bytes" "$(jq -r '"\(.algoritmo) \(.chave | length)"' <<<"$CHAVE")" "ed25519 64"
A="$(jq -r .atestado.dados <<<"$V")"
confere "papel, placa e nonce do pedido" "$(jq -r '"\(.versao) \(.papel) \(.placa) \(.nonce)"' <<<"$A")" "detran-veredito-v1 vendedor $PLACA $ID"
confere "titular e CredDefs do veredito" "$(jq -c '[.titular, .credDefs]' <<<"$A")" "$(jq -c '[.titular, .credDefs]' <<<"$V")"
confere "validade de 120 s" "$(jq -r '.expiraEm - .emitidoEm' <<<"$A")" "120"
confere "assinatura de 64 bytes" "$(jq -r '.atestado.assinatura | length' <<<"$V")" "128"

infoln "Verificacao idempotente"
confere "mesma prova de novo: mesma resposta" \
	"$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$(jq -r .assinatura <<<"$R")" | jq -Sc .)" "$(jq -Sc . <<<"$V")"
CHAVE_COMPRADOR="$(jq -r .chave "$DADOS/carteiras/$COMPRADOR.json")"
OUTRA="$(cast wallet sign --private-key "$CHAVE_COMPRADOR" "$(mensagem "$P")")"
confere "outra prova para o mesmo pedido" "$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$OUTRA" | resumo)" \
	"pedido $ID ja verificado com outra prova"

infoln "Recusas"
confere "pedido sem placa" "$(chama POST /pedidos '{"papel":"comprador"}' | resumo)" "campo placa obrigatorio"

# o comprador assina o pedido do vendedor
P="$(pedido vendedor "$PLACA")"
ID="$(jq -r .id <<<"$P")"
R="$(provar "$VENDEDOR" "$(jq -c .pedido <<<"$P")")"
OUTRA="$(cast wallet sign --private-key "$CHAVE_COMPRADOR" "$(mensagem "$P")")"
confere "pedido assinado por outra carteira" "$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$OUTRA" | resumo)" \
	"pedido assinado por $DID_COMPRADOR, mas a credencial e de $DID_VENDEDOR"

# assinatura so do nonce, sem o nome do pedido (papel e placa): outro signatario
P="$(pedido comprador "$PLACA")"
ID="$(jq -r .id <<<"$P")"
R="$(provar "$COMPRADOR" "$(jq -c .pedido <<<"$P")")"
SO_NONCE="$(cast wallet sign --private-key "$CHAVE_COMPRADOR" "$(jq -r .pedido.nonce <<<"$P")")"
confere "assinatura so do nonce" "$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$SO_NONCE" | resumo | cut -d' ' -f1-3)" \
	"pedido assinado por"

# predicado falso: a carteira prova validade >= 20200101 em vez de >= hoje
P="$(pedido comprador "$PLACA")"
ID="$(jq -r .id <<<"$P")"
FALSO="$(jq -c '.pedido | .requested_predicates.cnh_validade.p_value = 20200101' <<<"$P")"
R="$(provar "$COMPRADOR" "$FALSO")"
confere "predicado falso (validade de outra data)" "$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$(jq -r .assinatura <<<"$R")" | resumo)" \
	"Proof rejected: Proof predicates not correspond to requested predicates"

# credencial revogada: prova feita antes, verificada depois da revogacao; uma
# prova ja verificada antes da revogacao repete o veredito guardado
P="$(pedido vendedor "$PLACA")"
ID="$(jq -r .id <<<"$P")"
R="$(provar "$VENDEDOR" "$(jq -c .pedido <<<"$P")")"
P_ANTES="$(pedido vendedor "$PLACA")"
R_ANTES="$(provar "$VENDEDOR" "$(jq -c .pedido <<<"$P_ANTES")")"
verifica_antes() {
	verificar "$(jq -r .id <<<"$P_ANTES")" "$(jq -c .prova <<<"$R_ANTES")" "$(jq -r .assinatura <<<"$R_ANTES")" | resumo
}
confere "verificada antes da revogacao" "$(verifica_antes)" "true"
chama POST /revogar "$(jq -cn --argjson i "$(jq .indice <<<"$CRLV")" '{tipo: "CRLV", indice: $i}')" | jq -c .
confere "CRLV revogada" "$(verificar "$ID" "$(jq -c .prova <<<"$R")" "$(jq -r .assinatura <<<"$R")" | resumo | cut -d' ' -f1-4)" \
	"estado de revogacao desatualizado"
confere "mesma prova depois da revogacao: veredito guardado" "$(verifica_antes)" "true"
P="$(pedido vendedor "$PLACA")"
confere "carteira sem CRLV ativa" "$(provar "$VENDEDOR" "$(jq -c .pedido <<<"$P")" | jq -r .erro)" \
	"nenhuma credencial valida e nao revogada da carteira atende ao item crlv do pedido"

rm -f "$DADOS/carteiras/$VENDEDOR.json" "$DADOS/carteiras/$COMPRADOR.json"

if ((FALHAS > 0)); then
	errorln "$FALHAS verificacao(oes) falharam"
	exit 1
fi
successln "Servico AnonCreds confere."
