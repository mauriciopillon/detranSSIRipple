#!/usr/bin/env bash
# Execucao da baia (3 maquinas) por sbatch: clona o codigo em cada no, sobe as
# redes nos 5 passos do Makefile, roda os cenarios do Caliper, guarda tudo no
# /mnt/prj e derruba as redes. Coordena os nos com srun (sem ssh).
#
# Uso, do babitonga (a pasta do --output precisa existir):
#   mkdir -p /mnt/prj/$USER/detran-runs
#   sbatch --export=ALL,REF=feature/babitonga scripts/baia_sbatch.sh
#
# Parametros (no --export):
#   REF          branch, tag ou commit (obrigatorio)
#   REPO         repositorio git visivel nos nos (padrao /mnt/prj/$USER/detran.git)
#   CENARIOS     cenarios do Caliper, em ordem (padrao "smoke authnz emissao fluxo";
#                vazio: so sobe e roda o fluxo-front)
#   PARAMS       pasta com <cenario>.json, mesclado no test-params.json do cenario
#   MANTER_REDE  1: nao derruba ao terminar; segura o job ate o --time ou o cancelamento
#   NO_FABRIC, NO_INDY, NO_XRPLEVM
#                no de cada papel (padrao: 1o, 2o e 3o da alocacao, em ordem de nome)
#   DIR_NO       clone em cada no (padrao ~/detran-baia; reaproveitado entre jobs)
#   SAIDA_BASE   onde guardar (padrao /mnt/prj/$USER/detran-runs); cada job em <jobid>/
#
# Cancelar derrubando as redes (um scancel simples nao da tempo de derrubar):
#   scancel --batch --signal=USR1 <jobid>
#SBATCH --job-name=detran-baia
#SBATCH --nodes=3
#SBATCH --ntasks-per-node=1
#SBATCH --exclusive
#SBATCH --time=06:00:00
#SBATCH --signal=B:USR1@900
#SBATCH --output=/mnt/prj/%u/detran-runs/detran-%j.log

set -uo pipefail

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
falhar() { log "ERRO: $*"; exit 1; }

: "${SLURM_JOB_ID:?Submeta com sbatch}"
REF="${REF:-}"
REPO="${REPO:-/mnt/prj/$USER/detran.git}"
CENARIOS="${CENARIOS-smoke authnz emissao fluxo}"
PARAMS="${PARAMS:-}"
MANTER_REDE="${MANTER_REDE:-0}"
DIR_NO="${DIR_NO:-$HOME/detran-baia}"
SAIDA="${SAIDA_BASE:-/mnt/prj/$USER/detran-runs}/$SLURM_JOB_ID"
CPUS="${SLURM_CPUS_ON_NODE:-1}"

[[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || falhar "informe REF (branch, tag ou commit): sbatch --export=ALL,REF=..."
for caminho in "$REPO" "$DIR_NO" "$SAIDA" ${PARAMS:+"$PARAMS"}; do
	[[ "$caminho" =~ ^/[A-Za-z0-9._/-]+$ ]] || falhar "caminho invalido: $caminho"
done
for c in $CENARIOS; do
	[[ "$c" =~ ^[a-z][a-z0-9-]*$ ]] || falhar "cenario invalido: $c"
done
[[ -z "$PARAMS" || -d "$PARAMS" ]] || falhar "PARAMS nao e uma pasta: $PARAMS"
COMMIT="$(git --git-dir="$REPO" rev-parse --verify --quiet "$REF^{commit}")" ||
	falhar "REF $REF nao existe em $REPO (git push antes)"

# papeis, nos e IPs
mapfile -t NOS < <(scontrol show hostnames "$SLURM_JOB_NODELIST")
((${#NOS[@]} == 3)) || falhar "a alocacao precisa de 3 nos (veio ${#NOS[@]})"
declare -A NO=([fabric]="${NO_FABRIC:-${NOS[0]}}" [indy]="${NO_INDY:-${NOS[1]}}" [xrplevm]="${NO_XRPLEVM:-${NOS[2]}}")
declare -A IP=() SUBIU=()
for p in fabric indy xrplevm; do
	[[ " ${NOS[*]} " == *" ${NO[$p]} "* ]] || falhar "${NO[$p]} ($p) nao esta na alocacao: ${NOS[*]}"
	IP[$p]="$(getent hosts "${NO[$p]}" | awk '{print $1; exit}')"
	[[ -n "${IP[$p]}" ]] || falhar "sem IP para ${NO[$p]}"
done
[[ "${NO[fabric]}" != "${NO[indy]}" && "${NO[fabric]}" != "${NO[xrplevm]}" && "${NO[indy]}" != "${NO[xrplevm]}" ]] ||
	falhar "cada papel precisa de um no diferente"

mkdir -p "$SAIDA" || falhar "sem acesso a $SAIDA"
INICIO="$(date +%s)"
{
	echo "job=$SLURM_JOB_ID"
	echo "ref=$REF"
	echo "commit=$COMMIT"
	for p in fabric indy xrplevm; do echo "$p=${NO[$p]} ${IP[$p]}"; done
	echo "cenarios=$CENARIOS"
	echo "params=$PARAMS"
	echo "inicio=$(date -u -d "@$INICIO" +%FT%TZ)"
} >"$SAIDA/info.txt"
if [[ -n "$PARAMS" ]]; then
	mkdir -p "$SAIDA/params" && cp "$PARAMS"/*.json "$SAIDA/params/" 2>/dev/null
fi

# executar <papel> <comando>: roda no no do papel; saida no log do job e em <papel>.log
executar() {
	local papel="$1"
	srun --overlap --nodes=1 --ntasks=1 --nodelist="${NO[$papel]}" --cpus-per-task="$CPUS" \
		bash -c "set -eo pipefail; $2" 2>&1 | sed -u "s/^/[$papel] /" | tee -a "$SAIDA/$papel.log"
	return "${PIPESTATUS[0]}"
}
# lancar em segundo plano (o trap interrompe a espera); em = lancar e esperar
FILHOS=()
lancar() {
	log "[$1] $2"
	executar "$1" "cd '$DIR_NO' && $2" &
	FILHOS+=($!)
}
esperar() {
	local s=0 pid
	for pid in "$@"; do wait "$pid" || s=1; done
	return "$s"
}
em() {
	lancar "$1" "$2"
	esperar $!
}

# fim, falha ou sinal: coleta e derruba o que este job subiu
INTERROMPIDO=0 AGUARDANDO=0 FALHAS=()
finalizar() {
	local s="$1" f p
	trap '' USR1 TERM INT
	# os processos em segundo plano e os filhos deles (srun, sed, tee)
	for f in "${FILHOS[@]}"; do pkill -TERM -P "$f" 2>/dev/null; kill -TERM "$f" 2>/dev/null; done
	wait 2>/dev/null
	if ((${#SUBIU[@]})); then
		log "Coletando em $SAIDA"
		for p in fabric indy xrplevm; do
			[[ -n "${SUBIU[$p]:-}" ]] && em "$p" "scripts/baia_no.sh coletar '$SAIDA' $p $INICIO"
		done
		log "Derrubando as redes"
		for p in fabric xrplevm indy; do
			[[ -n "${SUBIU[$p]:-}" ]] && { em "$p" "make --no-print-directory down-baia-$p" || log "AVISO: down-baia-$p falhou"; }
		done
	fi
	((INTERROMPIDO && AGUARDANDO)) && s=0
	((${#FALHAS[@]})) && { log "Cenarios com falha: ${FALHAS[*]}"; s=1; }
	log "Fim (status $s). Resultados: $SAIDA"
	exit "$s"
}
trap 'finalizar $?' EXIT
trap 'INTERROMPIDO=1; log "Sinal recebido"; exit 1' USR1 TERM INT

log "Job $SLURM_JOB_ID: $REF ($COMMIT)"
for p in fabric indy xrplevm; do log "  $p: ${NO[$p]} (${IP[$p]})"; done

# 0. codigo, ferramentas, .baia.env e portas livres, nos tres nos
CLONAR="[ -d '$DIR_NO/.git' ] || git clone -q '$REPO' '$DIR_NO'
cd '$DIR_NO'
git remote set-url origin '$REPO'
git fetch -q --tags origin '+refs/heads/*:refs/remotes/origin/*'
git checkout -q -f --detach $COMMIT
git submodule sync -q --recursive
git submodule update -q --init --recursive"
declare -A CONFIG=(
	[fabric]="${IP[indy]} ${IP[xrplevm]} 127.0.0.1"
	[indy]="127.0.0.1 ${IP[xrplevm]} 0.0.0.0"
	[xrplevm]="127.0.0.1 127.0.0.1 0.0.0.0"
)
PIDS=()
for p in fabric indy xrplevm; do
	log "[$p] preparar"
	executar "$p" "$CLONAR
scripts/baia_no.sh preparar $p ${CONFIG[$p]}" &
	FILHOS+=($!) PIDS+=($!)
done
esperar "${PIDS[@]}" || falhar "preparacao dos nos (portas ocupadas? veja $SAIDA/<papel>.log)"
em fabric "scripts/baia_no.sh marcar '$SAIDA'" || falhar "marcar resultados"

# 1 e 2. Indy (com o servico) e XRPLEVM
SUBIU[indy]=1 SUBIU[xrplevm]=1
lancar indy "make --no-print-directory up-baia-indy"
a=$!
lancar xrplevm "make --no-print-directory up-baia-xrplevm"
esperar "$a" $! || falhar "passos 1 e 2 (up-baia-indy, up-baia-xrplevm)"

# 3. Fabric, contratos na Indy e canais
SUBIU[fabric]=1
em fabric "scripts/baia_no.sh checar && make --no-print-directory up-baia-fabric" || falhar "passo 3 (up-baia-fabric)"
CLIENT="$(srun --overlap --nodes=1 --ntasks=1 --nodelist="${NO[fabric]}" \
	bash -c "cd '$DIR_NO' && make -s --no-print-directory baia-client-fabric" 2>>"$SAIDA/fabric.log")"
[[ "$CLIENT" =~ ^[a-z0-9-]+$ ]] || falhar "client do Fabric invalido: '$CLIENT'"
log "Client do Fabric na XRPLEVM: $CLIENT"

# 4. autorizacao do client na XRPLEVM e oraculo
lancar xrplevm "make --no-print-directory baia-autorizar-fabric CLIENT_FABRIC=$CLIENT"
a=$!
lancar indy "make --no-print-directory up-baia-oraculo"
esperar "$a" $! || falhar "passo 4 (baia-autorizar-fabric, up-baia-oraculo)"

# 5. cadastro, relayers, front e observabilidade; o fluxo pelo front valida o conjunto
em fabric "make --no-print-directory up-baia-fim && make --no-print-directory fluxo-front" ||
	falhar "passo 5 (up-baia-fim, fluxo-front)"
log "Redes no ar e fluxo-front ok"

# cenarios do Caliper; uma falha nao interrompe os seguintes
for c in $CENARIOS; do
	em fabric "scripts/baia_no.sh cenario $c ${PARAMS:+'$PARAMS'}" || { log "Cenario $c falhou"; FALHAS+=("$c"); }
done

if [[ "$MANTER_REDE" == 1 ]]; then
	log "MANTER_REDE=1: redes no ar ate o fim do --time; para derrubar antes: scancel --batch --signal=USR1 $SLURM_JOB_ID"
	AGUARDANDO=1
	sleep infinity &
	FILHOS+=($!)
	wait $!
fi
exit 0
