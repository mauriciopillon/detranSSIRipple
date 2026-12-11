#!/usr/bin/env bash
# Roda etapas do make uma por vez, com a saida de cada uma num log, e desenha
# um painel no terminal: barra geral no topo e a lista de etapas (pendente em
# cinza, rodando em azul com spinner, pronta em verde, falha em vermelho com o
# fim do log). Abaixo da etapa em andamento ficam as subetapas dela (tabela em
# SUBETAPAS). Guarda a duracao de cada etapa para a estimativa da proxima vez. Fora de terminal, so linhas de texto.
#
# Uso: [TITULO=...] [MENSAGEM_FIM=...] [SUBETAPAS=tabela.tsv] progresso.sh <make> <pasta dos logs> "Rotulo:alvo1,alvo2" ...
#   o "_" do rotulo vira espaco; os alvos de uma etapa rodam juntos num make so.
#   Duracoes em <pasta dos logs>/../duracoes.tsv. Formato da tabela: ver scripts/up_subetapas.tsv
set -uo pipefail

MAKE_BIN="$1"
LOGS="$2"
shift 2
TITULO="${TITULO:-Executando}"
MENSAGEM_FIM="${MENSAGEM_FIM:-Tudo pronto}"
mkdir -p "$LOGS"
HIST="$(dirname "$LOGS")/duracoes.tsv"
# python dos scripts sem buffer: com a saida num arquivo, as mensagens sairiam fora de ordem
export PYTHONUNBUFFERED=1

ROTULOS=() ALVOS=()
for etapa in "$@"; do
	r="${etapa%%:*}"
	ROTULOS+=("${r//_/ }")
	a="${etapa#*:}"
	ALVOS+=("${a//,/ }")
done
N=${#ROTULOS[@]}

# duracoes da ultima execucao (rotulo -> segundos)
declare -A ANTERIOR=() NOVO=()
if [[ -f "$HIST" ]]; then
	while IFS=$'\t' read -r r s; do
		[[ -n "$r" && "$s" =~ ^[0-9]+$ ]] && ANTERIOR["$r"]=$s
	done <"$HIST"
fi
conhecidos=0 soma=0 LARG=0
for r in "${ROTULOS[@]}"; do
	if [[ -n "${ANTERIOR["$r"]:-}" ]]; then
		conhecidos=$((conhecidos + 1))
		soma=$((soma + ANTERIOR["$r"]))
	fi
	((${#r} > LARG)) && LARG=${#r}
done
COM_HIST=$((conhecidos > 0))
media=$((conhecidos ? soma / conhecidos : 0))
ESTADO=() TEMPO=() ESPERADO=()
for ((k = 0; k < N; k++)); do
	ESTADO[k]=pendente
	TEMPO[k]=0
	e=${ANTERIOR["${ROTULOS[k]}"]:-$media}
	ESPERADO[k]=$((e < 1 ? 1 : e))
done

# subetapas: linhas da tabela em vetores; cada etapa aponta para o primeiro item e a quantidade
declare -A SUB_INI=() SUB_QTD=()
S_NIVEL=() S_ROTULO=() S_FIM=() S_INICIO=()
if [[ -n "${SUBETAPAS:-}" && -f "$SUBETAPAS" ]]; then
	while IFS=$'\t' read -r parte nivel rotulo fim inicio; do
		[[ -z "$parte" || "$parte" == \#* || -z "${rotulo:-}" ]] && continue
		i=${#S_ROTULO[@]}
		[[ -z "${SUB_INI["$parte"]:-}" ]] && SUB_INI["$parte"]=$i
		SUB_QTD["$parte"]=$((${SUB_QTD["$parte"]:-0} + 1))
		S_NIVEL+=("$nivel")
		S_ROTULO+=("$rotulo")
		[[ "$fim" == - ]] && fim=''
		[[ "${inicio:-}" == - ]] && inicio=''
		S_FIM+=("$fim")
		S_INICIO+=("${inicio:-}")
	done <"$SUBETAPAS"
fi

# painel so em terminal com altura para ele
TTY=0
if [[ -t 1 ]]; then
	COLS=$(tput cols 2>/dev/null || echo 100)
	LINHAS=$(tput lines 2>/dev/null || echo 40)
	((LINHAS > N + 3)) && TTY=1
fi
BARRA=$((${COLS:-100} - ${#TITULO} - 46))
((BARRA > 40)) && BARRA=40
((BARRA < 10)) && BARRA=10
QUADROS=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
CORES_BARRA=(31 33 34 32) # vermelho, amarelo, azul, verde
E=$'\e'
AZUL="$E[34m" CINZA="$E[90m"
# cores so no painel; fora dele, texto puro
if ((TTY)); then VERDE="$E[32m" VERMELHO="$E[31m" NORMAL="$E[0m"; else VERDE='' VERMELHO='' NORMAL=''; fi
SEP=$'\037'

dur() { # dur <var> <segundos>
	if (($2 >= 60)); then printf -v "$1" '%dm%02ds' $(($2 / 60)) $(($2 % 60)); else printf -v "$1" '%ds' "$2"; fi
}
dur_aprox() { # dur_aprox <var> <segundos>
	if (($2 >= 90)); then printf -v "$1" '~%dm' $((($2 + 30) / 60)); else printf -v "$1" '~%ds' "$2"; fi
}

calcular() { # PERMIL (0-1000) e RESTA (segundos)
	local k feito=0 total=0 decorrido lim
	RESTA=0
	if ((!COM_HIST)); then
		PERMIL=$((PRONTAS * 1000 / N))
		return
	fi
	for ((k = 0; k < N; k++)); do
		total=$((total + ESPERADO[k]))
		case ${ESTADO[k]} in
		ok) feito=$((feito + ESPERADO[k])) ;;
		rodando)
			decorrido=$((SECONDS - INICIO_ETAPA))
			lim=$((ESPERADO[k] * 95 / 100))
			feito=$((feito + (decorrido < lim ? decorrido : lim)))
			((ESPERADO[k] > decorrido)) && RESTA=$((RESTA + ESPERADO[k] - decorrido))
			;;
		pendente) RESTA=$((RESTA + ESPERADO[k])) ;;
		esac
	done
	PERMIL=$((feito * 1000 / total))
}

# le o log da etapa atual numa passada e marca as subetapas vistas (fim e inicio)
# shellcheck disable=SC2016 # programa do awk
AWK_LOG='BEGIN { n = split(ENVIRON["PADROES"], p, "\037") }
{ for (i = 1; i <= n; i++) if (!(i in v) && p[i] != "" && $0 ~ p[i]) v[i] = 1 }
END { for (i in v) print "M " i }'
analisar() {
	local base=${SUB_INI["${ROTULOS[ATUAL]}"]:-} qtd=${SUB_QTD["${ROTULOS[ATUAL]}"]:-0} j padroes='' linha k
	VISTO_FIM=() VISTO_INI=()
	for ((j = 0; j < qtd; j++)); do padroes+="${S_FIM[base + j]}$SEP${S_INICIO[base + j]}$SEP"; done
	while IFS= read -r linha; do
		case $linha in
		"M "*)
			k=${linha#M }
			if ((k % 2)); then VISTO_FIM[(k - 1) / 2]=1; else VISTO_INI[k / 2 - 1]=1; fi
			;;
		esac
	done < <(tr '\r' '\n' <"$LOG" 2>/dev/null | sed "s/${E}\[[0-9;?]*[A-Za-z]//g" | PADROES="$padroes" awk "$AWK_LOG")
}

# estado de cada subetapa da etapa atual: ok, pulada, rodando, falha ou pendente.
# Uma subetapa termina pela sua marca no log ou quando algo depois dela aparece;
# um grupo (nivel 1 com itens) termina quando todos os itens terminam. A primeira
# subetapa nao terminada e a que esta rodando (falha, se a etapa falhou).
SUB_EST=()
estados_sub() {
	local base=$1 qtd=$2 falhou=$3 j c=0 fimbloco depois todos achou=0 rod=rodando
	local -a visto=() ultimo=()
	((falhou)) && rod=falha
	SUB_EST=()
	for ((j = 0; j < qtd; j++)); do visto[j]=$((${VISTO_FIM[j]:-0} || ${VISTO_INI[j]:-0})); done
	# fim do bloco de cada nivel 1 (ultimo item dele)
	for ((j = 0; j < qtd; j++)); do
		if [[ ${S_NIVEL[base + j]} == 2 ]]; then
			ultimo[c]=$j
		else
			c=$j
			ultimo[j]=$j
		fi
	done
	for ((j = 0; j < qtd; j++)); do
		[[ ${S_NIVEL[base + j]} == 2 ]] && continue
		fimbloco=${ultimo[j]}
		depois=0
		for ((c = fimbloco + 1; c < qtd; c++)); do ((visto[c])) && { depois=1; break; }; done
		# itens do grupo
		todos=1
		for ((c = j + 1; c <= fimbloco; c++)); do
			if ((${VISTO_FIM[c]:-0} || depois)); then SUB_EST[c]=ok; else SUB_EST[c]=pendente todos=0; fi
		done
		if ((${VISTO_FIM[j]:-0} || depois)) || ((fimbloco > j && todos)); then
			if [[ -n "${S_INICIO[base + j]}" ]] && ((!${VISTO_INI[j]:-0})); then SUB_EST[j]=pulada; else SUB_EST[j]=ok; fi
		elif ((!achou)); then
			achou=1
			SUB_EST[j]=$rod
			for ((c = j + 1; c <= fimbloco; c++)); do
				if [[ ${SUB_EST[c]} == pendente ]]; then
					SUB_EST[c]=$rod
					break
				fi
			done
		else
			SUB_EST[j]=pendente
		fi
	done
}

# linhas das subetapas da etapa k (so do grupo em andamento aparecem os itens)
SUB_LINHAS=()
linhas_sub() {
	local k=$1 falhou=$2 base qtd j c sim cor fimbloco prefixo
	SUB_LINHAS=()
	base=${SUB_INI["${ROTULOS[k]}"]:-}
	qtd=${SUB_QTD["${ROTULOS[k]}"]:-0}
	((qtd)) || return 0
	estados_sub "$base" "$qtd" "$falhou"
	for ((j = 0; j < qtd; j++)); do
		[[ ${S_NIVEL[base + j]} == 2 ]] && continue
		simbolo_sub "${SUB_EST[j]}"
		SUB_LINHAS+=("   ├ $cor$sim ${S_ROTULO[base + j]}$NORMAL")
		[[ ${SUB_EST[j]} == rodando || ${SUB_EST[j]} == falha ]] || continue
		fimbloco=$j
		for ((c = j + 1; c < qtd && S_NIVEL[base + c] == 2; c++)); do fimbloco=$c; done
		for ((c = j + 1; c <= fimbloco; c++)); do
			simbolo_sub "${SUB_EST[c]}"
			prefixo='├'
			((c == fimbloco)) && prefixo='└'
			SUB_LINHAS+=("   │   $prefixo $cor$sim ${S_ROTULO[base + c]}$NORMAL")
		done
	done
}
simbolo_sub() {
	case $1 in
	ok) sim='✔' cor=$VERDE ;;
	pulada) sim='–' cor=$CINZA ;;
	rodando) sim=${QUADROS[TICK % 10]} cor=$AZUL ;;
	falha) sim='✖' cor=$VERMELHO ;;
	*) sim='○' cor=$CINZA ;;
	esac
}

ALTURA=0
desenhar() {
	local k j s cor ult="" ch cheio pad t extra quadro anterior l falhou com_sub
	local -a linhas
	calcular
	((TERMINOU)) && PERMIL=1000
	# cabecalho: titulo, segundos, barra colorida por faixa, porcentagem, contagem e estimativa
	cheio=$((PERMIL * BARRA / 1000))
	s=""
	for ((k = 0; k < BARRA; k++)); do
		if ((k < cheio)); then cor=${CORES_BARRA[k * 4 / BARRA]} ch='#'; else cor=90 ch='.'; fi
		[[ "$cor" != "$ult" ]] && { s+="$E[${cor}m"; ult=$cor; }
		s+=$ch
	done
	extra="$PRONTAS/$N"
	if ((COM_HIST && !TERMINOU && !FALHOU && RESTA > 0)); then
		dur_aprox t "$RESTA"
		extra+=" · faltam $t"
	fi
	printf -v l '%s[1m%s%s[0m  %04d sec  %s%s[0m  %s[32m%3d%%%s[0m  %s[90m%s%s[0m' \
		"$E" "$TITULO" "$E" $((SECONDS - INICIO_TOTAL)) "$s" "$E" "$E" $((PERMIL / 10)) "$E" "$E" "$extra" "$E"
	# subetapas so cabem se o painel inteiro couber na tela
	for com_sub in 1 0; do
		linhas=("$l")
		for ((k = 0; k < N; k++)); do
			pad=$((LARG - ${#ROTULOS[k]}))
			case ${ESTADO[k]} in
			pendente) linhas+=("$E[90m ○ ${ROTULOS[k]}$E[0m") ;;
			rodando)
				quadro=${QUADROS[TICK % 10]}
				dur t $((SECONDS - INICIO_ETAPA))
				printf -v t '%s[34m %s %s%*s %6s%s[0m' "$E" "$quadro" "${ROTULOS[k]}" "$pad" "" "$t" "$E"
				linhas+=("$t")
				;;
			ok)
				dur t "${TEMPO[k]}"
				printf -v t '%s[32m ✔ %s%s[0m%*s %6s' "$E" "${ROTULOS[k]}" "$E" "$pad" "" "$t"
				if [[ -n "${ANTERIOR["${ROTULOS[k]}"]:-}" ]]; then
					dur anterior "${ANTERIOR["${ROTULOS[k]}"]}"
					t+="   $E[90m(último: $anterior)$E[0m"
				fi
				linhas+=("$t")
				;;
			falha)
				dur t "${TEMPO[k]}"
				printf -v t '%s[31m ✖ %s%*s %6s%s[0m' "$E" "${ROTULOS[k]}" "$pad" "" "$t" "$E"
				linhas+=("$t")
				;;
			esac
			# subetapas abaixo da etapa em andamento (ou da que falhou)
			if [[ ${ESTADO[k]} == rodando || ${ESTADO[k]} == falha ]]; then
				falhou=0
				[[ ${ESTADO[k]} == falha ]] && falhou=1
				if ((com_sub)); then
					linhas_sub "$k" "$falhou"
					# a ultima subetapa fecha a arvore
					for ((j = ${#SUB_LINHAS[@]} - 1; j >= 0; j--)); do
						[[ ${SUB_LINHAS[j]} == "   ├ "* ]] || continue
						SUB_LINHAS[j]="   └ ${SUB_LINHAS[j]#   ├ }"
						for ((j++; j < ${#SUB_LINHAS[@]}; j++)); do SUB_LINHAS[j]="    ${SUB_LINHAS[j]#   │}"; done
						break
					done
					linhas+=("${SUB_LINHAS[@]}")
				fi
			fi
		done
		((${#linhas[@]} < ${LINHAS:-40})) && break
	done
	# redesenha por cima do painel anterior; se encolheu, limpa as linhas que sobraram
	t=""
	((ALTURA > 1)) && t+="$E[$((ALTURA - 1))A"
	t+=$'\r'
	for ((k = 0; k < ${#linhas[@]}; k++)); do
		((k)) && t+=$'\n'
		t+="$E[2K${linhas[k]}"
	done
	if ((ALTURA > ${#linhas[@]})); then
		for ((k = ${#linhas[@]}; k < ALTURA; k++)); do t+=$'\n'"$E[2K"; done
		t+="$E[$((ALTURA - ${#linhas[@]}))A"
	fi
	printf '%s' "$t"
	ALTURA=${#linhas[@]}
}

salvar_hist() {
	local r
	{
		for r in "${!ANTERIOR[@]}"; do [[ -z "${NOVO["$r"]:-}" ]] && printf '%s\t%s\n' "$r" "${ANTERIOR["$r"]}"; done
		for r in "${!NOVO[@]}"; do printf '%s\t%s\n' "$r" "${NOVO["$r"]}"; done
	} >"$HIST"
}

PID='' ATUAL=-1 TERMINOU=0 FALHOU=0 PRONTAS=0 TICK=0 LOG='' INICIO_ETAPA=$SECONDS
VISTO_FIM=() VISTO_INI=()
INICIO_TOTAL=$SECONDS

interromper() {
	[[ -n "$PID" ]] && { kill -TERM "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; }
	if ((ATUAL >= 0)); then
		ESTADO[ATUAL]=falha
		FALHOU=1
		TEMPO[ATUAL]=$((SECONDS - INICIO_ETAPA))
	fi
	((TTY)) && { desenhar; printf '\n'; }
	printf '%sInterrompido.%s Logs em %s\n' "$VERMELHO" "$NORMAL" "$LOGS"
	exit 130
}
trap interromper INT TERM
((TTY)) && printf '%s[?25l' "$E"
trap '((TTY)) && printf "%s[?25h" "$E"' EXIT

for ((k = 0; k < N; k++)); do
	ATUAL=$k
	ESTADO[k]=rodando
	INICIO_ETAPA=$SECONDS
	LOG="$LOGS/$(printf '%02d' $((k + 1)))-${ALVOS[k]%% *}.log"
	VISTO_FIM=() VISTO_INI=()
	((TTY)) || printf -- '-> [%d/%d] %s\n' $((k + 1)) "$N" "${ROTULOS[k]}"
	# shellcheck disable=SC2086 # alvos separados por espaco
	"$MAKE_BIN" --no-print-directory ${ALVOS[k]} >"$LOG" 2>&1 &
	PID=$!
	while kill -0 "$PID" 2>/dev/null; do
		if ((TTY)); then
			((TICK % 5 == 0)) && analisar
			desenhar
		fi
		TICK=$((TICK + 1))
		sleep 0.1
	done
	wait "$PID"
	status=$?
	PID=''
	TEMPO[k]=$((SECONDS - INICIO_ETAPA))
	if ((status != 0)); then
		ESTADO[k]=falha
		FALHOU=1
		if ((TTY)); then
			analisar
			desenhar
			printf '\n'
		else
			printf 'FALHOU [%d/%d] %s (status %d)\n' $((k + 1)) "$N" "${ROTULOS[k]}" "$status"
		fi
		printf 'Fim do log (%s):\n' "$LOG"
		tail -n 30 "$LOG" | sed 's/^/  /'
		exit "$status"
	fi
	ESTADO[k]=ok
	PRONTAS=$((PRONTAS + 1))
	NOVO["${ROTULOS[k]}"]=${TEMPO[k]}
	salvar_hist
	if ((!TTY)); then
		dur t "${TEMPO[k]}"
		printf 'ok [%d/%d] %s %s\n' $((k + 1)) "$N" "${ROTULOS[k]}" "$t"
	fi
done
ATUAL=-1
TERMINOU=1
if ((TTY)); then
	desenhar
	printf '\n'
fi
dur t $((SECONDS - INICIO_TOTAL))
printf '%s%s em %s.%s Logs em %s\n' "$VERDE" "$MENSAGEM_FIM" "$t" "$NORMAL" "$LOGS"
