# Filtro dos logs do yrly para o docker logs.
#
# Le a saida do yrly linha a linha (jq -nR) e imprime uma linha curta por
# relay, montada a partir dos logs JSON que o relayer ja emite:
#   - "successfully sent tx" (Besu: tx_hash; Fabric: tx_id) e "success-tx"
#     (Cosmos: hash): guardam o id da transacao por chain;
#   - "successfully sent msgs" (core do yui-relayer, qualquer chain): as Msgs
#     enviadas para um lado do path -> uma linha [RELAY];
#   - "msgs relayed" (fim de cada ciclo do service): conta os ciclos sem
#     relay para a linha de vida.
# ERROR e WARN sempre aparecem. Com $full == "1" a linha original tambem e
# impressa (log completo).
#
# Exemplo:
#   [RELAY] 14:02:31 cosmos_chain_0 -> fabric_chain_0 | 2 msgs (UpdateClient, RecvPacket) | tx 3f1c...
#
# Argumentos: --arg full 0|1  --argjson heartbeat N (0 desliga a linha de vida)

def hhmmss: (.time // "")[11:19];

def short_id: if length > 16 then .[0:16] + "..." else . end;

def err_text:
	if .error == null then ""
	elif (.error | type) == "string" then ": " + .error
	else ": " + (.error | tojson)
	end;

# tipo da Msg a partir do %#v que o core loga (ex.: &types.MsgRecvPacket{...})
def msg_types: [.msgs[]? | (capture("Msg(?<t>[A-Za-z]+)").t // "?")];

foreach inputs as $line (
	{txs: {}, idle: 0, out: []};

	(try ($line | fromjson) catch null) as $j
	| .out = (if $full == "1" then [$line] else [] end)
	| if ($j | type) != "object" then .

	# id da transacao de cada chain, usado na proxima linha [RELAY] dela
	elif $j.msg == "success-tx" then
		.txs[$j["chain-id"]] += [$j.hash]
	elif $j.msg == "successfully sent tx" and ($j.chain_id != null) then
		.txs[$j.chain_id] += [($j.tx_hash // $j.tx_id // "?")]

	# Msgs entregues a um lado do path: side = lado que recebeu
	elif $j.msg == "successfully sent msgs" then
		(if $j.side == "src" then $j.src.chain_id else $j.dst.chain_id end) as $to
		| (if $j.side == "src" then $j.dst.chain_id else $j.src.chain_id end) as $from
		| ($j | msg_types) as $types
		| (.txs[$to] // []) as $ids
		| .out += ["[RELAY] \($j | hhmmss) \($from) -> \($to) | \($types | length) msgs (\($types | join(", ")))"
			+ (if ($ids | length) > 0 then " | tx " + ($ids | map(short_id) | join(", ")) else "" end)]
		| .txs[$to] = []
		| .idle = 0

	elif $j.msg == "failed to send msgs" then
		(if $j.side == "src" then $j.src.chain_id else $j.dst.chain_id end) as $to
		| .out += ["[RELAY][ERRO] \($j | hhmmss) falha ao enviar \($j | msg_types | length) msgs para \($to)\($j | err_text)"]

	# linha de vida: a cada $heartbeat ciclos seguidos sem nada para relayar
	elif $j.msg == "msgs relayed" then
		if (($j.src.msg_count // 0) + ($j.dst.msg_count // 0)) == 0 then
			.idle += 1
			| if $heartbeat > 0 and (.idle % $heartbeat) == 0 then
				.out += ["[RELAY] \($j | hhmmss) sem pacotes pendentes (\(.idle) ciclos)"]
			else . end
		else .idle = 0 end

	elif $j.level == "ERROR" then
		.out += ["[RELAY][ERRO] \($j | hhmmss) \($j.msg)\($j | err_text)"]
	elif $j.level == "WARN" then
		.out += ["[RELAY][AVISO] \($j | hhmmss) \($j.msg)"]
	else . end;

	.out[]
)
