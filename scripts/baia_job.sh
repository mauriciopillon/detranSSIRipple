#!/usr/bin/env bash
# Execucao da baia (3 maquinas) a partir do no de login (babitonga): clona o
# codigo em cada no, sobe as redes nos 5 passos do Makefile, roda os cenarios
# do Caliper, guarda tudo no /mnt/prj e derruba as redes.
#
# O Docker dos nos so responde em sessao ssh (o srun nao recebe o grupo docker),
# por isso cada passo vai por ssh do babitonga ao no, como no slurm-script.bash
# do laboratorio. Rode dentro de um tmux ou com nohup:
#   JOB=2148 REF=feature/babitonga bash baia_job.sh     usa uma alocacao existente (nao a cancela)
#   REF=feature/babitonga bash baia_job.sh              aloca 3 nos (salloc --no-shell) e cancela no fim
#
# Parametros (variaveis de ambiente):
#   REF          branch, tag ou commit (obrigatorio)
#   JOB          alocacao existente; sem ele, o script aloca com salloc
#   NOS          nos de fabric, indy e xrplevm, nessa ordem (ex.: baia1,baia6,baia7);
#                padrao: os nos da alocacao em ordem de nome
#   TEMPO        --time do salloc (padrao 06:00:00)
#   REPO         repositorio git visivel nos nos (padrao /mnt/prj/$USER/detran.git)
#   CENARIOS     cenarios do Caliper, em ordem (padrao "smoke authnz emissao fluxo";
#                vazio: so sobe e roda o fluxo-front)
#   PARAMS       pasta com <cenario>.json, mesclado no test-params.json do cenario
#   MANTER_REDE  1: nao derruba ao terminar; segura ate 15 min antes do fim da alocacao
#   DIR_NO       clone em cada no (padrao ~/detran-baia; reaproveitado entre execucoes)
#   SAIDA_BASE   onde guardar (padrao /mnt/prj/$USER/detran-runs); cada execucao em <job>/
#   SERVICO_THREADS  threads do servico de credenciais na maquina da indy (padrao 16)
#
# Ctrl-C, kill -USR1 <pid> ou 15 min antes do fim da alocacao: coleta e derruba.
set -uo pipefail

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
falhar() { log "ERRO: $*"; exit 1; }

REF="${REF:-}"
JOB="${JOB:-}"
NOS="${NOS:-}"
TEMPO="${TEMPO:-06:00:00}"
REPO="${REPO:-/mnt/prj/$USER/detran.git}"
CENARIOS="${CENARIOS-smoke authnz emissao fluxo}"
PARAMS="${PARAMS:-}"
MANTER_REDE="${MANTER_REDE:-0}"
DIR_NO="${DIR_NO:-$HOME/detran-baia}"
SAIDA_BASE="${SAIDA_BASE:-/mnt/prj/$USER/detran-runs}"
SERVICO_THREADS="${SERVICO_THREADS:-16}"

[[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || falhar "informe REF (branch, tag ou commit)"
[[ -z "$JOB" || "$JOB" =~ ^[0-9]+$ ]] || falhar "JOB invalido: $JOB"
[[ -z "$NOS" || "$NOS" =~ ^[a-z0-9]+,[a-z0-9]+,[a-z0-9]+$ ]] || falhar "NOS deve ser no_fabric,no_indy,no_xrplevm"
[[ "$TEMPO" =~ ^[0-9:-]+$ ]] || falhar "TEMPO invalido: $TEMPO"
[[ "$SERVICO_THREADS" =~ ^[1-9][0-9]{0,2}$ ]] || falhar "SERVICO_THREADS invalido: $SERVICO_THREADS"
for caminho in "$REPO" "$DIR_NO" "$SAIDA_BASE" ${PARAMS:+"$PARAMS"}; do
	[[ "$caminho" =~ ^/[A-Za-z0-9._/-]+$ ]] || falhar "caminho invalido: $caminho"
done
for c in $CENARIOS; do
	[[ "$c" =~ ^[a-z][a-z0-9-]*$ ]] || falhar "cenario invalido: $c"
done
[[ -z "$PARAMS" || -d "$PARAMS" ]] || falhar "PARAMS nao e uma pasta: $PARAMS"
COMMIT="$(git --git-dir="$REPO" rev-parse --verify --quiet "$REF^{commit}")" ||
	falhar "REF $REF nao existe em $REPO (git push antes)"

declare -A NO=() IP=() SUBIU=()
SAIDA="" INICIO=0 ALOCOU=0

# executar <papel> <comando>: por ssh no no do papel; saida no terminal e em <papel>.log
# sem StrictHostKeyChecking=accept-new: o OpenSSH do babitonga nao conhece a opcao
SSH=(ssh -o BatchMode=yes -o ServerAliveInterval=30)
executar() {
	local papel="$1"
	"${SSH[@]}" "${NO[$papel]}" "bash -c $(printf '%q' "set -eo pipefail; $2")" </dev/null 2>&1 |
		sed -u "s/^/[$papel] /" | tee -a "$SAIDA/$papel.log"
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

# fim, falha ou sinal: coleta e derruba o que esta execucao subiu
INTERROMPIDO=0 AGUARDANDO=0 FALHAS=() VIGIA=""
finalizar() {
	local s="$1" f p
	trap '' USR1 TERM INT
	[[ -n "$VIGIA" ]] && kill "$VIGIA" 2>/dev/null
	# os processos em segundo plano e os filhos deles (ssh, sed, tee)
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
	((ALOCOU)) && { log "Liberando o job $JOB"; scancel "$JOB"; }
	((INTERROMPIDO && AGUARDANDO)) && s=0
	((${#FALHAS[@]})) && { log "Cenarios com falha: ${FALHAS[*]}"; s=1; }
	log "Fim (status $s).${SAIDA:+ Resultados: $SAIDA}"
	exit "$s"
}
trap 'finalizar $?' EXIT
trap 'INTERROMPIDO=1; log "Sinal recebido"; exit 1' USR1 TERM INT

# alocacao: a existente (JOB) ou uma nova, cancelada no fim
if [[ -z "$JOB" ]]; then
	log "Alocando 3 nos (salloc --time=$TEMPO${NOS:+ -w $NOS})..."
	saida_salloc="$(salloc --no-shell --exclusive --nodes=3 --time="$TEMPO" --job-name=detran-baia \
		${NOS:+--nodelist="$NOS"} 2>&1)"
	JOB="$(grep -oP 'Granted job allocation \K[0-9]+' <<<"$saida_salloc")" ||
		falhar "salloc sem alocacao: $saida_salloc"
	ALOCOU=1
fi
LISTA="$(squeue -j "$JOB" -h -o '%N|%T|%e')" || falhar "job $JOB nao encontrado"
IFS='|' read -r NODELIST ESTADO FIM_JOB <<<"$LISTA"
[[ "$ESTADO" == RUNNING ]] || falhar "job $JOB nao esta RUNNING ($ESTADO)"

# papeis, nos e IPs
if [[ -n "$NOS" ]]; then
	IFS=, read -r -a ORDEM <<<"$NOS"
else
	mapfile -t ORDEM < <(scontrol show hostnames "$NODELIST")
fi
mapfile -t ALOCADOS < <(scontrol show hostnames "$NODELIST")
((${#ORDEM[@]} == 3)) || falhar "sao 3 nos (fabric, indy, xrplevm); vieram ${#ORDEM[@]}: ${ORDEM[*]}"
NO=([fabric]="${ORDEM[0]}" [indy]="${ORDEM[1]}" [xrplevm]="${ORDEM[2]}")
for p in fabric indy xrplevm; do
	[[ " ${ALOCADOS[*]} " == *" ${NO[$p]} "* ]] || falhar "${NO[$p]} ($p) nao esta no job $JOB: ${ALOCADOS[*]}"
	IP[$p]="$(getent hosts "${NO[$p]}" | awk '{print $1; exit}')"
	[[ -n "${IP[$p]}" ]] || falhar "sem IP para ${NO[$p]}"
done
[[ "${NO[fabric]}" != "${NO[indy]}" && "${NO[fabric]}" != "${NO[xrplevm]}" && "${NO[indy]}" != "${NO[xrplevm]}" ]] ||
	falhar "cada papel precisa de um no diferente"

SAIDA="$SAIDA_BASE/$JOB"
mkdir -p "$SAIDA" || falhar "sem acesso a $SAIDA"
INICIO="$(date +%s)"
{
	echo "job=$JOB"
	echo "ref=$REF"
	echo "commit=$COMMIT"
	for p in fabric indy xrplevm; do echo "$p=${NO[$p]} ${IP[$p]}"; done
	echo "cenarios=$CENARIOS"
	echo "params=$PARAMS"
	echo "servico_threads=$SERVICO_THREADS"
	echo "inicio=$(date -u -d "@$INICIO" +%FT%TZ)"
} >"$SAIDA/info.txt"
if [[ -n "$PARAMS" ]]; then
	mkdir -p "$SAIDA/params" && cp "$PARAMS"/*.json "$SAIDA/params/" 2>/dev/null
fi

# 15 min antes do fim da alocacao, o mesmo caminho de um sinal: coleta e derruba
if fim="$(date -d "$FIM_JOB" +%s 2>/dev/null)"; then
	resta=$((fim - 900 - $(date +%s)))
	((resta > 0)) || falhar "o job $JOB termina em menos de 15 min ($FIM_JOB)"
	(sleep "$resta" && kill -USR1 $$) &
	VIGIA=$!
	log "Job $JOB termina em $FIM_JOB; derrubada automatica 15 min antes"
fi

log "Job $JOB: $REF ($COMMIT)"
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
SERVICO_THREADS=$SERVICO_THREADS scripts/baia_no.sh preparar $p ${CONFIG[$p]}" &
	FILHOS+=($!) PIDS+=($!)
done
esperar "${PIDS[@]}" || falhar "preparacao dos nos (veja $SAIDA/<papel>.log)"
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
CLIENT="$("${SSH[@]}" "${NO[fabric]}" \
	"bash -c $(printf '%q' "cd '$DIR_NO' && make -s --no-print-directory baia-client-fabric")" \
	</dev/null 2>>"$SAIDA/fabric.log")"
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
	log "MANTER_REDE=1: redes no ar ate 15 min antes do fim do job; para derrubar antes: kill -USR1 $$ (ou Ctrl-C)"
	AGUARDANDO=1
	sleep infinity &
	FILHOS+=($!)
	wait $!
fi
exit 0
