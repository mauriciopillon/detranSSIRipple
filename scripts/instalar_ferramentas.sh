#!/usr/bin/env bash
# Ferramentas do host em versoes fixas: .tools/ e Rust no CARGO_HOME.
# O Makefile poe .tools na frente do PATH; fora do make:
#   source .tools/ativar
# Cada download confere o sha256; so baixa de novo quando a versao muda.

set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
DIR="${TOOLS_DIR:-$RAIZ/.tools}"
BIN="$DIR/bin"
CARGO_BIN="${CARGO_HOME:-$HOME/.cargo}/bin"
export PATH="$CARGO_BIN:$PATH"

FOUNDRY=v1.5.1 # forge e cast (mesma versao da imagem da indy-besu)
GO=1.26.11     # gen-fabric-config e compilacao dos chaincodes
NODE=20.20.2   # npm ci do yui-ibc-solidity
JQ=1.7.1
YQ=v4.54.3     # mikefarah/yq

if [[ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]]; then
	echo "Ferramentas fixadas so para Linux x86_64 (aqui: $(uname -s)-$(uname -m))" >&2
	exit 1
fi

mkdir -p "$BIN"

# baixa para um temporario e so aceita com o sha256 esperado
baixar() {
	local url="$1" sha="$2" destino="$3" tmp
	tmp="$(mktemp "$DIR/.download.XXXXXX")"
	curl -fsSL -o "$tmp" "$url"
	if ! echo "$sha  $tmp" | sha256sum -c --quiet - >/dev/null 2>&1; then
		rm -f "$tmp"
		echo "sha256 diferente do esperado: $url" >&2
		exit 1
	fi
	mv "$tmp" "$destino"
}

# marcador .tools/.<nome>-<versao>: pula o que ja esta na versao certa
instalar() {
	local nome="$1" versao="$2"
	shift 2
	[[ -f "$DIR/.$nome-$versao" ]] && return 0
	echo "Instalando $nome $versao em $DIR..."
	"$@"
	rm -f "$DIR/.$nome-"*
	touch "$DIR/.$nome-$versao"
}

foundry() {
	baixar "https://github.com/foundry-rs/foundry/releases/download/$FOUNDRY/foundry_${FOUNDRY}_linux_amd64.tar.gz" \
		73640b01bd9ed29fdb4965085099371f8cf0dbbec3e2086cf54564efc4dcfe88 "$DIR/foundry.tar.gz"
	tar -xzf "$DIR/foundry.tar.gz" -C "$BIN" forge cast anvil chisel
	rm -f "$DIR/foundry.tar.gz"
}

golang() {
	baixar "https://go.dev/dl/go$GO.linux-amd64.tar.gz" \
		9849f4e04ee35303714e34fbc3ac8ab44ea3e448a95aa182f91e3b9b79c710ec "$DIR/go.tar.gz"
	rm -rf "$DIR/go"
	tar -xzf "$DIR/go.tar.gz" -C "$DIR"
	rm -f "$DIR/go.tar.gz"
}

nodejs() {
	baixar "https://nodejs.org/dist/v$NODE/node-v$NODE-linux-x64.tar.xz" \
		df770b2a6f130ed8627c9782c988fda9669fa23898329a61a871e32f965e007d "$DIR/node.tar.xz"
	rm -rf "$DIR/node"
	mkdir -p "$DIR/node"
	tar -xJf "$DIR/node.tar.xz" -C "$DIR/node" --strip-components=1
	rm -f "$DIR/node.tar.xz"
}

jq_bin() {
	baixar "https://github.com/jqlang/jq/releases/download/jq-$JQ/jq-linux-amd64" \
		5942c9b0934e510ee61eb3e30273f1b3fe2590df93933a93d7c58b81d19c8ff5 "$BIN/jq"
	chmod +x "$BIN/jq"
}

yq_bin() {
	baixar "https://github.com/mikefarah/yq/releases/download/$YQ/yq_linux_amd64" \
		129534601871538efe0ba4c5e62a34fb1d5f469bcb975c4fddeb467d82974973 "$BIN/yq"
	chmod +x "$BIN/yq"
}

instalar_rustup() (
	local url sha pasta instalador
	url="https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init"
	# o rustup escolhe o que fazer pelo nome do executavel: tem de se chamar
	# rustup-init (um nome temporario vira "unknown proxy name")
	pasta="$(mktemp -d "$DIR/.rustup.XXXXXX")"
	instalador="$pasta/rustup-init"
	trap 'rm -f "$instalador"; rmdir "$pasta" 2>/dev/null' EXIT
	sha="$(curl --proto '=https' --tlsv1.2 -fsSL "$url.sha256")"
	sha="${sha%% *}"
	[[ "$sha" =~ ^[a-fA-F0-9]{64}$ ]] || { echo "Checksum rustup invalido." >&2; exit 1; }
	baixar "$url" "$sha" "$instalador"
	chmod +x "$instalador"
	"$instalador" -y --no-modify-path --default-toolchain none
)

rust() {
	local versao
	versao="$("$BIN/yq" -p toml -oy -r '.toolchain.channel' "$RAIZ/credenciais/rust-toolchain.toml")"
	[[ "$versao" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
		echo "Versao Rust nao fixada corretamente em credenciais/rust-toolchain.toml." >&2
		exit 1
	}
	# Garante os proxies rustup/cargo/rustc, inclusive quando ha Rust do sistema.
	if [[ ! -x "$CARGO_BIN/rustup" || ! -x "$CARGO_BIN/cargo" || ! -x "$CARGO_BIN/rustc" ]]; then
		echo "Instalando rustup em $CARGO_BIN..."
		instalar_rustup
	fi
	# Confere a instalacao real; um marcador em .tools nao comprova a toolchain.
	if ! "$CARGO_BIN/rustup" run "$versao" rustc --version >/dev/null 2>&1 ||
	   ! "$CARGO_BIN/rustup" run "$versao" cargo --version >/dev/null 2>&1; then
		echo "Instalando Rust/Cargo $versao..."
		"$CARGO_BIN/rustup" toolchain install "$versao" --profile minimal --no-self-update
	fi
	"$CARGO_BIN/rustup" run "$versao" rustc --version
	"$CARGO_BIN/rustup" run "$versao" cargo --version
}

instalar foundry "$FOUNDRY" foundry
instalar go "$GO" golang
instalar node "$NODE" nodejs
instalar jq "$JQ" jq_bin
instalar yq "$YQ" yq_bin
rust

# PATH para usar as ferramentas fora do make (hands-on no terminal)
cat >"$DIR/ativar" <<EOF
# source .tools/ativar
export PATH="$BIN:$DIR/go/bin:$DIR/node/bin:$CARGO_BIN:\$PATH"
export GOTOOLCHAIN=local
EOF

# o que nao da para baixar sem sudo: so confere
falta=0
docker compose version >/dev/null 2>&1 || { echo "FALTA: docker com o plugin compose v2" >&2; falta=1; }
python3 -c 'import venv, ensurepip' >/dev/null 2>&1 || { echo "FALTA: python3 com venv (pacote python3-venv)" >&2; falta=1; }
command -v curl >/dev/null || { echo "FALTA: curl" >&2; falta=1; }
exit $falta
