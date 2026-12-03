#!/usr/bin/env bash
# Conferencias da execucao na baia (3 maquinas). Uso, pelo Makefile:
#   make baia-checar-portas   antes de subir: docker, relogio e portas desta maquina livres
#   make baia-checar          com as outras maquinas no ar: os servicos delas respondem daqui
# O papel desta maquina (BAIA_PAPEL: fabric, indy ou xrplevm) e os enderecos das
# outras (HOST_INDY, HOST_XRPLEVM, INDY_RPC, SERVICO, XRPLEVM_RPC, XRPLEVM_COMET)
# vem do Makefile (make baia-configurar). So leitura: nao sobe nem muda nada.
set -uo pipefail

MODO="${1:?Use portas ou servicos}"
PAPEL="${BAIA_PAPEL:-}"
[[ "$PAPEL" =~ ^(fabric|indy|xrplevm)$ ]] || {
	echo "BAIA_PAPEL deve ser fabric, indy ou xrplevm (make baia-configurar BAIA_PAPEL=...)." >&2
	exit 1
}

FALHAS=0
ok() { printf '  OK     %s\n' "$1"; }
falha() { printf '  FALHA  %s\n' "$1"; FALHAS=$((FALHAS + 1)); }
checar() { # checar <descricao> <comando...>
	local descricao="$1"
	shift
	if "$@" >/dev/null 2>&1; then ok "$descricao"; else falha "$descricao"; fi
}

# portas publicadas por cada papel (devem estar livres antes de subir)
declare -A PORTAS=(
	[fabric]="7001 7002 7003 7004 7005 7006 7007 7008 7010 7011 7012 7013 7100 7101 7102 9451 9452 9453 9454 9455 50000 9190 9191 8180"
	[indy]="8645 8646 30304 8080 9561 9562 9563 9564 8180"
	[xrplevm]="26657 1317 9091 8545 8546 26660 26661 26662 26663 26664 8180"
)

# volumes que os down-baia-* apagam; se existem antes de subir, sobraram de uma
# rede nao derrubada e a nova os reaproveitaria (ex.: ledger antigo do canal no peer)
declare -A VOLUMES=(
	[fabric]='^DetranNetwork_(net|ca)_'
	[indy]='^detran-indy_'
	[xrplevm]='^detran-xrplevm_'
)

portas() {
	echo "== $(hostname) como maquina $PAPEL: antes de subir"
	checar "docker acessivel sem sudo" docker info
	checar "relogio sincronizado (NTP)" bash -c 'timedatectl show -p NTPSynchronized --value | grep -qx yes'
	local sobras
	sobras="$(docker volume ls -q 2>/dev/null | grep -cE "${VOLUMES[$PAPEL]}")"
	if ((sobras)); then
		falha "sem volumes de uma rede anterior ($sobras; make down-baia-$PAPEL apaga)"
	else
		ok "sem volumes de uma rede anterior"
	fi
	local ocupadas p
	ocupadas="$(ss -ltnH | awk '{print $4}' | sed 's/.*://' | sort -u)"
	for p in ${PORTAS[$PAPEL]}; do
		if grep -qx "$p" <<<"$ocupadas"; then falha "porta $p livre (ocupada)"; else ok "porta $p livre"; fi
	done
}

http_ok() { curl -sf -m 5 -o /dev/null "$1"; }

# servicos da maquina da Indy, vistos daqui
servicos_indy() {
	echo "-- maquina da Indy ($HOST_INDY)"
	checar "RPC da indy_besu ($INDY_RPC, chain 700002)" \
		bash -c '[[ "$(cast chain-id --rpc-url "$1")" == 700002 ]]' _ "$INDY_RPC"
	checar "servico de credenciais ($SERVICO/saude)" \
		bash -c 'curl -sf -m 5 "$1/saude" | jq -e .ok' _ "$SERVICO"
	local i
	for i in 1 2 3 4; do
		checar "metricas da Besu (validador $((i - 1)), :$((9560 + i)))" http_ok "http://$HOST_INDY:$((9560 + i))/metrics"
	done
	checar "recursos (:8180)" http_ok "http://$HOST_INDY:8180/healthz"
}

# servicos da maquina da XRPLEVM, vistos daqui
servicos_xrplevm() {
	echo "-- maquina da XRPLEVM ($HOST_XRPLEVM)"
	checar "RPC EVM ($XRPLEVM_RPC, chain 1450001)" \
		bash -c '[[ "$(cast chain-id --rpc-url "$1")" == 1450001 ]]' _ "$XRPLEVM_RPC"
	checar "CometBFT ($XRPLEVM_COMET/status)" \
		bash -c 'curl -sf -m 5 "$1/status" | jq -e ".result.node_info.network == \"xrplevm_1450001-1\""' _ "$XRPLEVM_COMET"
	local p
	for p in 26660 26661 26662 26663 26664; do
		checar "metricas do CometBFT (:$p)" http_ok "http://$HOST_XRPLEVM:$p/metrics"
	done
	checar "recursos (:8180)" http_ok "http://$HOST_XRPLEVM:8180/healthz"
}

servicos() {
	echo "== $(hostname) como maquina $PAPEL: servicos das outras maquinas"
	case "$PAPEL" in
		fabric) servicos_indy; servicos_xrplevm ;;
		# o servico assina o pagamento pela RPC EVM da XRPLEVM (/pagar)
		indy) echo "-- maquina da XRPLEVM ($HOST_XRPLEVM)"
			checar "RPC EVM ($XRPLEVM_RPC, chain 1450001)" \
				bash -c '[[ "$(cast chain-id --rpc-url "$1")" == 1450001 ]]' _ "$XRPLEVM_RPC" ;;
		xrplevm) echo "-- nada a conferir: a XRPLEVM nao chama as outras maquinas" ;;
	esac
}

case "$MODO" in
	portas) portas ;;
	servicos) servicos ;;
	*) echo "Use portas ou servicos." >&2; exit 1 ;;
esac
if ((FALHAS)); then
	echo "$FALHAS falha(s)."
	exit 1
fi
echo "Tudo certo."
