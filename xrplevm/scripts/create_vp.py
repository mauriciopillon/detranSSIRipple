"""Cria uma VP com transacao EVM assinada"""

from decimal import Decimal
from pathlib import Path
import json
import os
import sys


# Parametros da transacao: edite aqui antes de executar, ou troque pelas
# variaveis de ambiente de mesmo nome (usado pelos testes).
RPC_URL = os.environ.get("RPC_URL", "http://127.0.0.1:8545")
CHAIN_ID = 1450001
SENDER = os.environ.get("SENDER", "alice")            # Nome ou endereco EVM; chave obtida do JSON de contas.
RECEIVER = os.environ.get("RECEIVER", "bob")          # Nome no JSON ou endereco EVM (0x...) direto.
AMOUNT_XRP = os.environ.get("AMOUNT_XRP", "1")        # Valor da transacao em XRP.
ID_PEDIDO = os.environ.get("ID_PEDIDO", "TRF-0123456789abcdef")  # Substitua pelo ID do pedido no Fabric.
INCLUDE_ID_IN_DATA = True           # Inclui o texto original em UTF-8 no data assinado.
GAS_LIMIT = 60000
GAS_PRICE_AXRP = None               # None consulta eth_gasPrice.
NONCE = None                        # None consulta pending; inteiro usa o valor sem conferir na chain.
OUTPUT_FILE = os.environ.get("OUTPUT_FILE", "vp.transaction.json")

ROOT_DIR = Path(__file__).resolve().parent
# contas de teste do submodulo xrplevm-module
ACCOUNTS_FILE = ROOT_DIR.parents[1] / "src_codes" / "xrplevm-module" / "config" / "user-accounts.json"


def create_vp() -> dict:
    from web3 import Web3

    accounts = json.loads(ACCOUNTS_FILE.read_text(encoding="utf-8-sig"))["accounts"]

    def account(identifier: str) -> dict:
        if Web3.is_address(identifier):
            matches = [
                item for item in accounts
                if str(item.get("evm_address", "")).lower() == identifier.lower()
            ]
        else:
            matches = [item for item in accounts if item.get("name") == identifier]
        if len(matches) != 1:
            raise ValueError(f"Conta {identifier!r} ausente ou duplicada em {ACCOUNTS_FILE.name}.")
        return matches[0]

    sender = account(SENDER)
    sender_address = Web3.to_checksum_address(sender["evm_address"])
    receiver_address = Web3.to_checksum_address(
        RECEIVER if Web3.is_address(RECEIVER) else account(RECEIVER)["evm_address"]
    )
    try:
        signer = Web3().eth.account.from_key(sender["private_key"])
    except Exception:
        raise ValueError("Chave privada do sender invalida.") from None
    if signer.address != sender_address:
        raise ValueError("A chave privada nao corresponde ao evm_address do sender.")

    amount = Decimal(AMOUNT_XRP) * 10**18
    if not amount.is_finite() or amount <= 0 or amount != amount.to_integral_value():
        raise ValueError("AMOUNT_XRP deve ser positivo e ter no maximo 18 casas decimais.")
    value = int(amount)
    if value >= 2**256:
        raise ValueError("AMOUNT_XRP excede uint256.")

    if not isinstance(ID_PEDIDO, str) or not ID_PEDIDO.strip():
        raise ValueError("ID_PEDIDO deve ser o texto original nao vazio do pedido.")
    # Nao normaliza espacos ou maiusculas: o hash identifica o texto exato.
    order_bytes = ID_PEDIDO.encode("utf-8")
    order_id = "0x" + bytes(Web3.keccak(order_bytes)).hex()

    web3 = Web3(Web3.HTTPProvider(RPC_URL, request_kwargs={"timeout": 30}))
    if web3.eth.chain_id != CHAIN_ID:
        raise ValueError("CHAIN_ID nao corresponde a chain acessada pelo RPC.")
    # Apenas preenche o nonce quando nao informado; nao valida contra o estado da conta.
    nonce = web3.eth.get_transaction_count(sender_address, "pending") if NONCE is None else NONCE
    gas_price = web3.eth.gas_price if GAS_PRICE_AXRP is None else GAS_PRICE_AXRP
    for name, number in (("NONCE", nonce), ("GAS_PRICE_AXRP", gas_price), ("GAS_LIMIT", GAS_LIMIT)):
        if isinstance(number, bool) or not isinstance(number, int) or number < 0:
            raise ValueError(f"{name} deve ser um inteiro nao negativo.")
    data = order_bytes if INCLUDE_ID_IN_DATA else b""
    intrinsic_gas = 21000 + sum(4 if byte == 0 else 16 for byte in data)
    if GAS_LIMIT < intrinsic_gas or GAS_LIMIT > 1000000:
        raise ValueError("GAS_LIMIT deve cobrir o gas intrinseco e respeitar o limite IBC atual de 1000000.")

    transaction = {
        "chainId": CHAIN_ID,
        "nonce": nonce,
        "to": receiver_address,
        "value": value,
        "gas": GAS_LIMIT,
        "gasPrice": gas_price,
        "data": data,
    }
    signed = signer.sign_transaction(transaction)
    raw = "0x" + bytes(signed.raw_transaction).hex()
    vp = {
        "@context": ["https://www.w3.org/ns/credentials/v2"],
        "type": ["VerifiablePresentation"],
        "payment": {"id_pedido": order_id, "raw_transaction": raw},
    }
    output = ROOT_DIR / OUTPUT_FILE
    if output.resolve() == ACCOUNTS_FILE.resolve():
        raise ValueError("OUTPUT_FILE nao pode sobrescrever o arquivo de contas.")
    output.write_text(json.dumps(vp, indent=2) + "\n", encoding="utf-8")
    print(f"VP: {output}")
    print(f"ID original: {ID_PEDIDO}")
    print(f"id_pedido (keccak256): {order_id}")
    print(f"Sender: {sender_address} -> Receiver: {receiver_address}")
    print(f"Valor: {AMOUNT_XRP} XRP | nonce: {nonce}")
    print(f"Hash da transacao: 0x{bytes(signed.hash).hex()}")
    print("Nao envie outra transacao do sender antes da execucao IBC para nao afetar o nonce.")
    return vp


if __name__ == "__main__":
    try:
        create_vp()
    except ImportError:
        print("Dependencia ausente. Execute: python -m pip install -r requirements.txt", file=sys.stderr)
        sys.exit(1)
    except Exception as exc:
        if isinstance(exc, ValueError) and isinstance(exc.args[0] if exc.args else None, str):
            print(f"Falha: {exc}", file=sys.stderr)
        else:
            print(f"Falha ao criar VP ({type(exc).__name__}). Confira contas, parametros e RPC.", file=sys.stderr)
        sys.exit(1)
