#!/usr/bin/env bash
# Entrypoint do container do relayer
#
# Modos:
#   service  relay continuo do RELAY_PATH 
#   once     uma passada de tx relay + tx relay-acknowledgements
#
# Variaveis:
#   RLY_HOME        home do relayer (obrigatoria)
#   RELAY_PATH      path relayado (obrigatoria)
#   RELAY_INTERVAL  intervalo do relay continuo (padrao 2s)
#   RELAY_OTIMIZAR_INTERVALO  idade minima do pacote/ack mais antigo para relayar
#                   (padrao 0s; o yrly usa 10s)
#   RELAY_OTIMIZAR_QTD  ou quantidade minima pendente (padrao 1; o yrly usa 5)
#   RELAY_LOG       summary (padrao): so as linhas [RELAY], erros e avisos;
#                   full: log completo do yrly + as linhas [RELAY]
#   RELAY_HEARTBEAT linha de vida a cada N ciclos sem relay (padrao 12; 0 desliga)

set -euo pipefail

source /usr/local/share/relayer/utils.sh

MODE="${1:-service}"
RELAY_LOG_FILTER=/usr/local/share/relayer/relay-log.jq

# resume a saida do yrly em uma linha [RELAY] por relay
relay_log_filter() {
	local full=0
	[[ "${RELAY_LOG:-summary}" == "full" ]] && full=1
	jq -nrR --unbuffered \
		--arg full "$full" \
		--argjson heartbeat "${RELAY_HEARTBEAT:-12}" \
		-f "$RELAY_LOG_FILTER"
}

# o path so pode ser relayado depois do handshake e do channel: os dois lados
# precisam ter channel-id gravado no home
require_established_path() {
	: "${RLY_HOME:?RLY_HOME nao definido}"
	: "${RELAY_PATH:?RELAY_PATH nao definido}"
	RLY=(yrly --home "$RLY_HOME")
	if [[ ! -f "$RLY_HOME/config/config.json" ]]; then
		errorln "Home $RLY_HOME sem configuracao: rode make handshake-fabric-indy antes"
		exit 1
	fi
	local paths src dst
	paths="$("${RLY[@]}" paths list --json 2>/dev/null)"
	src="$(jq -r --arg p "$RELAY_PATH" '.[$p].src["channel-id"] // empty' <<<"$paths")"
	dst="$(jq -r --arg p "$RELAY_PATH" '.[$p].dst["channel-id"] // empty' <<<"$paths")"
	if [[ -z "$src" || -z "$dst" ]]; then
		errorln "Path $RELAY_PATH sem channel nos dois lados: rode make channel-emissao antes"
		exit 1
	fi
	detail "Path $RELAY_PATH estabelecido (src $src, dst $dst)"
}

case "$MODE" in
	service)
		require_established_path
		intervalo="${RELAY_INTERVAL:-2s}"
		otimizar_intervalo="${RELAY_OTIMIZAR_INTERVALO:-0s}"
		otimizar_qtd="${RELAY_OTIMIZAR_QTD:-1}"
		infoln "Relay continuo do path $RELAY_PATH (intervalo $intervalo, espera ate $otimizar_intervalo ou $otimizar_qtd pendentes)"
		exec 3> >(relay_log_filter)
		filter=$!
		# o yrly segura pacotes e acks ate terem a idade minima ou juntarem a
		# quantidade minima, nos dois sentidos
		"${RLY[@]}" service start "$RELAY_PATH" --relay-interval "$intervalo" \
			--src-relay-optimize-interval "$otimizar_intervalo" --src-relay-optimize-count "$otimizar_qtd" \
			--dst-relay-optimize-interval "$otimizar_intervalo" --dst-relay-optimize-count "$otimizar_qtd" \
			>&3 2>&3 &
		child=$!
		stopping=0
		trap 'stopping=1; kill -TERM "$child" 2>/dev/null' TERM INT
		status=0
		wait "$child" || status=$?
		if [[ "$stopping" -eq 1 ]]; then
			wait "$child" 2>/dev/null || true
			status=0
		fi
		exec 3>&-
		wait "$filter" 2>/dev/null || true
		[[ "$stopping" -eq 1 ]] && successln "Relayer encerrado."
		exit "$status"
		;;
	once)
		require_established_path
		infoln "Relayando pacotes ($RELAY_PATH)..."
		"${RLY[@]}" tx relay "$RELAY_PATH" 2>&1 | relay_log_filter
		infoln "Relayando acknowledgements ($RELAY_PATH)..."
		"${RLY[@]}" tx relay-acknowledgements "$RELAY_PATH" 2>&1 | relay_log_filter
		successln "Relay concluido."
		;;
	*)
		exec "$@"
		;;
esac
