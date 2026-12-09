#!/usr/bin/env bash
# Passos de um no na execucao da baia (scripts/baia_job.sh, por ssh do babitonga).
# Roda na raiz do clone do no:
#   baia_no.sh preparar <papel> <host_indy> <host_xrplevm> <expor_bind>
#       ferramentas (cache em ~/.cache/detran-tools), .baia.env e portas livres;
#       SERVICO_THREADS no ambiente vai para o .baia.env (padrao 16)
#   baia_no.sh checar
#       servicos das outras maquinas, com novas tentativas
#   baia_no.sh cenario <cenario> [pasta]
#       make up + test do cenario do Caliper; com a pasta, mescla <pasta>/<cenario>.json
#       no test-params.json so durante a rodada
#   baia_no.sh marcar <saida>
#       lista os resultados do Caliper que ja existiam (antes de subir)
#   baia_no.sh coletar <saida> <papel> <inicio>
#       logs dos containers criados depois de <inicio>; na fabric, tambem os
#       resultados novos do Caliper e as series de CPU e memoria do Prometheus
set -euo pipefail
cd "$(dirname "$0")/.."
MAKE=(make --no-print-directory)

preparar() {
	local papel="$1" cache="$HOME/.cache/detran-tools"
	# as ferramentas sobrevivem entre jobs; so baixa o que mudou de versao
	mkdir -p "$cache"
	[[ -e .tools ]] || ln -s "$cache" .tools
	"${MAKE[@]}" env
	"${MAKE[@]}" baia-configurar BAIA_PAPEL="$papel" HOST_INDY="$2" HOST_XRPLEVM="$3" EXPOR_BIND="$4" \
		SERVICO_THREADS="${SERVICO_THREADS:-16}"
	"${MAKE[@]}" baia-checar-portas
}

checar() {
	local i
	for i in $(seq 1 18); do
		"${MAKE[@]}" baia-checar && return 0
		echo "baia-checar: tentativa $i sem sucesso; nova em 10 s"
		sleep 10
	done
	return 1
}

cenario() {
	local c="$1" pasta="${2:-}" params="caliper/$1/test-params.json" mesclado s=0
	[[ "$c" =~ ^[a-z][a-z0-9-]*$ && -d "caliper/$c/src" ]] || { echo "Cenario inexistente: $c" >&2; return 1; }
	if [[ -n "$pasta" && -f "$pasta/$c.json" ]]; then
		# objetos se mesclam; listas (rodadas) sao trocadas inteiras
		mesclado="$(jq -s '.[0] * .[1]' "$params" "$pasta/$c.json")"
		printf '%s\n' "$mesclado" >"$params"
		echo "test-params do $c com $pasta/$c.json: $(jq -c .configs "$params")"
	fi
	{ "${MAKE[@]}" -C caliper up "caliper-$c" && "${MAKE[@]}" -C caliper test "caliper-$c"; } || s=$?
	git checkout -q -- "$params"
	return "$s"
}

resultados() {
	ls -d caliper/*/results/*/ 2>/dev/null | sort || true
}

marcar() {
	resultados >"$1/.resultados-antes"
}

coletar() {
	set +e
	local saida="$1" papel="$2" inicio="$3" logs="$1/logs/$2" nome criado d
	mkdir -p "$logs"
	# so os containers deste job (criados depois do inicio)
	docker ps -a --format '{{.Names}}' | while read -r nome; do
		criado="$(date -d "$(docker inspect -f '{{.Created}}' "$nome")" +%s 2>/dev/null)" || continue
		((criado >= inicio)) || continue
		docker logs --timestamps "$nome" 2>&1 | gzip >"$logs/$nome.log.gz"
	done
	[[ "$papel" == fabric ]] || return 0

	[[ -f "$saida/.resultados-antes" ]] || : >"$saida/.resultados-antes"
	resultados | comm -13 "$saida/.resultados-antes" - | while read -r d; do
		cp -r --parents "${d%/}" "$saida/"
	done

	# CPU em % de um nucleo e memoria em bytes, por maquina e container, a cada 15 s
	local url="http://127.0.0.1:${PROMETHEUS_PORT:-9190}/api/v1/query_range" fim q series
	fim="$(date +%s)"
	for nome in cpu memoria; do
		case "$nome" in
			cpu) q='sum by (maquina, name) (rate(container_cpu_usage_seconds_total{job="recursos"}[30s])) * 100' ;;
			memoria) q='sum by (maquina, name) (container_memory_working_set_bytes{job="recursos"})' ;;
		esac
		if series="$(curl -sfG "$url" --data-urlencode "query=$q" --data-urlencode "start=$inicio" \
			--data-urlencode "end=$fim" --data-urlencode step=15)"; then
			printf '%s\n' "$series" >"$saida/prometheus-$nome.json"
		else
			echo "aviso: sem as series de $nome do Prometheus" >&2
		fi
	done
	return 0
}

acao="${1:?Use preparar, checar, cenario, marcar ou coletar}"
shift
case "$acao" in
	preparar | checar | cenario | marcar | coletar) "$acao" "$@" ;;
	*) echo "Use preparar, checar, cenario, marcar ou coletar." >&2; exit 1 ;;
esac
