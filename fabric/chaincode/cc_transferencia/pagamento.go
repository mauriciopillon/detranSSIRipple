package main

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math/big"
	"strings"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
	"golang.org/x/crypto/sha3"

	"processo"
)

// Pagamento do pedido na XRPLEVM, pelo cc_ibc (porta fabric-events). O
// comprador assina a transacao EVM (direto ao vendedor, sem custodia) e o
// Detran a envia dentro da VP. O cc_ibc so confere a estrutura da VP e a
// XRPLEVM so confere a assinatura: o destino, o valor e a chain do pedido sao
// conferidos aqui, porque o front nao e confiavel.

// vpPagamento e o envelope montado pela carteira (create_vp.py)
type vpPagamento struct {
	Pagamento struct {
		IDPedido  string `json:"id_pedido"`
		Transacao string `json:"raw_transaction"`
	} `json:"payment"`
}

// Envia a VP do pagamento do pedido. O pedido fica em AGUARDANDO_PAGAMENTO com
// a sequencia do pacote; o resultado volta no ack e e registrado depois.
func (s *SmartContract) EnviarPagamento(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
	vp string,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}

	pedido, err := lerPedido(ctx, pedidoID)
	if err != nil {
		return err
	}

	cfg, err := lerConfig(ctx)
	if err != nil {
		return err
	}

	if pedido.Estado != processo.AGUARDANDO_PAGAMENTO {
		return fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, não aguarda pagamento", pedidoID, pedido.Estado)
	}

	if err := exigirPrazo(ctx, pedido); err != nil {
		return err
	}

	if cfg.CanalPagamento == "" {
		return fmt.Errorf("SEM_CANAL_PAGAMENTO: configure o canalPagamento depois do handshake com a XRPLEVM")
	}

	if err := exigirSemPagamentoEmAndamento(ctx, pedido); err != nil {
		return err
	}

	if motivo := validarVPPagamento(cfg, pedido, vp); motivo != "" {
		return fmt.Errorf("VP_PAGAMENTO_INVALIDA: %s", motivo)
	}

	res, err := processo.EnviarPagamento(ctx, cfg.CanalPagamento, vp, cfg.TimeoutPagamentoSeg)
	if err != nil {
		return err
	}

	if res.IDPedido != pedido.IDPagamento {
		return fmt.Errorf("cc_ibc registrou o pagamento %s, esperado %s", res.IDPedido, pedido.IDPagamento)
	}

	pedido.SeqPagamento = res.Sequencia
	return salvarPedido(ctx, pedido)
}

// Um pacote ja enviado so pode ir de novo quando nao foi executado: pendente
// aguarda o ack e success aguarda o registro. Os demais casos (timeout, erro
// IBC, rejected, reverted) ficam com o cc_ibc, que so aceita a mesma transacao.
func exigirSemPagamentoEmAndamento(
	ctx contractapi.TransactionContextInterface,
	pedido *PedidoTransferencia,
) error {
	if pedido.SeqPagamento == 0 {
		return nil
	}

	res, err := processo.ConsultarPagamento(ctx, pedido.IDPagamento)
	if err != nil {
		return err
	}

	if res.Estado == processo.ACK_PENDENTE {
		return fmt.Errorf("PAGAMENTO_EM_ANDAMENTO: o pacote %d do pedido %s aguarda o ack", res.Sequencia, pedido.ID)
	}

	if res.Resultado != nil && res.Resultado.Status == "success" {
		return fmt.Errorf("PAGAMENTO_FEITO: o pagamento do pedido %s já foi executado (%s)", pedido.ID, res.Resultado.Hash)
	}

	return nil
}

// confere que a VP paga este pedido: id do pagamento, chain, destino = conta do
// vendedor e valor = valor do veiculo (em axrp). Devolve o motivo ou "".
func validarVPPagamento(
	cfg *processo.Config,
	pedido *PedidoTransferencia,
	vp string,
) string {
	var env vpPagamento
	if err := json.Unmarshal([]byte(vp), &env); err != nil {
		return "VP não é JSON válido"
	}

	if env.Pagamento.IDPedido != pedido.IDPagamento {
		return fmt.Sprintf("id_pedido %q não é o do pedido %s (%s)", env.Pagamento.IDPedido, pedido.ID, pedido.IDPagamento)
	}

	raw, err := hex.DecodeString(strings.TrimPrefix(env.Pagamento.Transacao, "0x"))
	if err != nil || len(raw) == 0 {
		return "raw_transaction não é hexadecimal"
	}

	var tx types.Transaction
	if err := tx.UnmarshalBinary(raw); err != nil {
		return "raw_transaction não é uma transação EVM assinada"
	}

	if tx.ChainId().Cmp(new(big.Int).SetUint64(cfg.ChainIDPagamento)) != 0 {
		return fmt.Sprintf("chainId %s, esperado %d", tx.ChainId(), cfg.ChainIDPagamento)
	}

	if !common.IsHexAddress(pedido.ContaXRPLOrigem) {
		return fmt.Sprintf("conta do vendedor %q não é um endereço EVM", pedido.ContaXRPLOrigem)
	}

	if tx.To() == nil || *tx.To() != common.HexToAddress(pedido.ContaXRPLOrigem) {
		return fmt.Sprintf("destino %v, esperado a conta do vendedor %s", tx.To(), pedido.ContaXRPLOrigem)
	}

	valor, ok := new(big.Int).SetString(pedido.ValorVeiculo, 10)
	if !ok || tx.Value().Cmp(valor) != 0 {
		return fmt.Sprintf("valor %s, esperado %s", tx.Value(), pedido.ValorVeiculo)
	}

	return ""
}

// id do pagamento: keccak256 do id textual do pedido
func idPagamento(pedidoID string) string {
	h := sha3.NewLegacyKeccak256()
	h.Write([]byte(pedidoID))
	return "0x" + hex.EncodeToString(h.Sum(nil))
}
