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
// a sequencia do pacote ate o RegistrarPagamento.
func (s *SmartContract) EnviarPagamento(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
	vp string,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}

	cfg, err := lerConfigPagamento(ctx)
	if err != nil {
		return err
	}

	pedido, err := conferirEnvio(ctx, cfg, pedidoID, vp)
	if err != nil {
		return err
	}

	res, err := processo.EnviarPagamento(ctx, cfg.CanalPagamento, vp, cfg.TimeoutPagamentoSeg)
	if err != nil {
		return err
	}
	return gravarEnvio(ctx, cfg, pedido, vp, res)
}

// Pagamento de um pedido no EnviarPagamentos
type EnvioPagamento struct {
	PedidoID string `json:"pedidoID"`
	VP       string `json:"vp"`
}

// Resultado de um pedido no EnviarPagamentos: a sequencia do pacote ou o erro
// (o pedido fica como estava).
type EnvioLote struct {
	PedidoID  string `json:"pedidoID"`
	Sequencia uint64 `json:"sequencia,omitempty" metadata:",optional"`
	Erro      string `json:"erro,omitempty" metadata:",optional"`
}

// EnviarPagamentos e o EnviarPagamento de varios pedidos numa transacao
// (envios: lista JSON de {pedidoID, vp}). As VPs conferidas saem numa chamada
// so ao cc_ibc: no Fabric os envios pelo mesmo canal sao um por bloco (todos
// leem e gravam a sequencia do canal), e o lote junta os pagamentos que chegam
// juntos. Um pedido com erro na conferencia fica de fora sem derrubar os
// outros; um erro no envio ao cc_ibc derruba o lote inteiro.
func (s *SmartContract) EnviarPagamentos(
	ctx contractapi.TransactionContextInterface,
	envios string,
) ([]*EnvioLote, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return nil, err
	}
	var lista []EnvioPagamento
	if err := json.Unmarshal([]byte(envios), &lista); err != nil {
		return nil, fmt.Errorf("LOTE_INVALIDO: lista de pagamentos invalida: %v", err)
	}
	if len(lista) == 0 || len(lista) > maxLotePagamentos {
		return nil, fmt.Errorf("LOTE_INVALIDO: o lote deve ter de 1 a %d pagamentos, veio com %d", maxLotePagamentos, len(lista))
	}

	cfg, err := lerConfigPagamento(ctx)
	if err != nil {
		return nil, err
	}

	resultados := make([]*EnvioLote, len(lista))
	vistos := make(map[string]bool, len(lista))
	var pedidos []*PedidoTransferencia
	var enviados []*EnvioLote
	var vps []string
	for i, e := range lista {
		r := &EnvioLote{PedidoID: e.PedidoID}
		resultados[i] = r
		// o mesmo pedido duas vezes leria o estado antigo na segunda (o
		// GetState nao ve as escritas da propria tx) e enviaria de novo
		if vistos[e.PedidoID] {
			r.Erro = fmt.Sprintf("PEDIDO_REPETIDO: pedido %s repetido no lote", e.PedidoID)
			continue
		}
		vistos[e.PedidoID] = true
		pedido, err := conferirEnvio(ctx, cfg, e.PedidoID, e.VP)
		if err != nil {
			r.Erro = err.Error()
			continue
		}
		pedidos = append(pedidos, pedido)
		enviados = append(enviados, r)
		vps = append(vps, e.VP)
	}
	if len(pedidos) == 0 {
		return resultados, nil
	}

	regs, err := processo.EnviarPagamentos(ctx, cfg.CanalPagamento, vps, cfg.TimeoutPagamentoSeg)
	if err != nil {
		return nil, err
	}
	for i, pedido := range pedidos {
		if err := gravarEnvio(ctx, cfg, pedido, vps[i], regs[i]); err != nil {
			return nil, err
		}
		enviados[i].Sequencia = regs[i].Sequencia
	}
	return resultados, nil
}

// config com o canal do pagamento ja configurado
func lerConfigPagamento(ctx contractapi.TransactionContextInterface) (*processo.Config, error) {
	cfg, err := lerConfig(ctx)
	if err != nil {
		return nil, err
	}
	if cfg.CanalPagamento == "" {
		return nil, fmt.Errorf("SEM_CANAL_PAGAMENTO: configure o canalPagamento depois do handshake com a XRPLEVM")
	}
	return cfg, nil
}

// Confere, sem gravar nada, que o pedido pode enviar esta VP: aguarda
// pagamento, esta no prazo, nao tem pagamento em andamento e a VP paga este
// pedido.
func conferirEnvio(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedidoID string,
	vp string,
) (*PedidoTransferencia, error) {
	pedido, err := lerPedido(ctx, pedidoID)
	if err != nil {
		return nil, err
	}

	if pedido.Estado != processo.AGUARDANDO_PAGAMENTO {
		return nil, fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, não aguarda pagamento", pedidoID, pedido.Estado)
	}

	if err := exigirPrazo(ctx, pedido); err != nil {
		return nil, err
	}

	if err := exigirSemPagamentoEmAndamento(ctx, pedido); err != nil {
		return nil, err
	}

	if motivo := validarVPPagamento(cfg, pedido, vp); motivo != "" {
		return nil, fmt.Errorf("VP_PAGAMENTO_INVALIDA: %s", motivo)
	}
	return pedido, nil
}

// Grava o envio feito pelo cc_ibc: a sequencia no pedido, a ligacao
// sequencia -> pedido e a VP para o reenvio.
func gravarEnvio(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
	vp string,
	res processo.PagamentoIBC,
) error {
	if res.IDPedido != pedido.IDPagamento {
		return fmt.Errorf("cc_ibc registrou o pagamento %s, esperado %s", res.IDPedido, pedido.IDPagamento)
	}

	// o backend acha o pedido pelo evento do pacote (PedidoPorSequencia) e a VP
	// fica guardada para o reenvio da mesma transacao
	if err := registrarEnvio(ctx, cfg.CanalPagamento, res.Sequencia, pedido.ID); err != nil {
		return err
	}
	if err := ctx.GetStub().PutState(chaveVP(pedido.ID), []byte(vp)); err != nil {
		return fmt.Errorf("erro ao guardar a VP do pagamento: %v", err)
	}

	pedido.SeqPagamento = res.Sequencia
	return salvarPedido(ctx, pedido)
}

// Reenvia a ultima VP do pedido (a mesma transacao assinada), depois de timeout,
// erro IBC ou rejected. Chamada pelo backend no timeout do pacote e pelo front
// quando o comprador resolve um rejected (por exemplo, saldo).
func (s *SmartContract) ReenviarPagamento(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}
	vp, err := ctx.GetStub().GetState(chaveVP(pedidoID))
	if err != nil {
		return fmt.Errorf("erro ao ler a VP do pagamento: %v", err)
	}
	if vp == nil {
		return fmt.Errorf("SEM_VP: o pedido %s não tem pagamento para reenviar", pedidoID)
	}
	return s.EnviarPagamento(ctx, pedidoID, string(vp))
}

func chaveVP(pedidoID string) string {
	return "VP_PAGAMENTO:" + pedidoID
}

// Resultado do registro do pagamento: pago (pedido em AGUARDANDO_CRLV) ou o
// motivo de o pagamento nao ter sido feito, e o comprador paga de novo
type RegistroPagamento struct {
	Pago    bool   `json:"pago"`
	Status  string `json:"status"` // success, rejected, reverted, ERRO_IBC ou TIMEOUT
	Motivo  string `json:"motivo,omitempty" metadata:",optional"`
	Reenvio string `json:"reenvio,omitempty" metadata:",optional"` // MESMA_TRANSACAO ou TRANSACAO_NOVA (com o novo idPagamento do pedido)
}

// Chamada pelo backend ao receber o AckRecebido ou o PacoteTimeout do pacote do
// pagamento. Pago (success): grava o hash e envia o pedido de emissao da nova
// CRLV na mesma transacao, mesmo depois do prazo (o dinheiro ja saiu). Nao
// pago: o pedido continua em AGUARDANDO_PAGAMENTO e a VP pode ir de novo, a
// mesma depois de timeout, erro IBC ou rejected (nonce intacto) e uma nova, com
// o id da nova tentativa, depois de reverted (nonce gasto e id reservado).
func (s *SmartContract) RegistrarPagamento(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
) (*RegistroPagamento, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return nil, err
	}

	cfg, err := lerConfig(ctx)
	if err != nil {
		return nil, err
	}

	reg, pago, err := avaliarPagamento(ctx, cfg, pedidoID)
	if err != nil || pago == nil {
		return reg, err
	}
	if err := solicitarEmissao(ctx, cfg, pago); err != nil {
		return nil, err
	}
	return reg, nil
}

// Resultado de um pedido no RegistrarPagamentos: o do RegistrarPagamento, a
// sequencia do pedido de emissao (pago) ou o erro (o pedido fica como estava).
type RegistroLote struct {
	PedidoID   string `json:"pedidoID"`
	Pago       bool   `json:"pago"`
	Status     string `json:"status,omitempty" metadata:",optional"`
	Motivo     string `json:"motivo,omitempty" metadata:",optional"`
	Reenvio    string `json:"reenvio,omitempty" metadata:",optional"`
	SeqEmissao uint64 `json:"seqEmissao,omitempty" metadata:",optional"`
	Erro       string `json:"erro,omitempty" metadata:",optional"`
}

// maxLotePagamentos acompanha o limite de pacotes do SendPackets do cc_ibc.
const maxLotePagamentos = 64

// RegistrarPagamentos e o RegistrarPagamento de varios pedidos numa transacao
// (pedidoIDs: lista JSON). Os pedidos de emissao dos pagos saem num envio so
// ao cc_ibc: no Fabric os envios pelo mesmo canal sao um por bloco (todos leem
// e gravam a sequencia do canal), e o lote junta os pagamentos que chegam
// juntos. Um pedido com erro fica de fora sem derrubar os outros; um erro no
// envio derruba o lote inteiro. Cada pedido gravado emite o PedidoAtualizado,
// mas o Fabric guarda um evento por tx (fica o do ultimo).
func (s *SmartContract) RegistrarPagamentos(
	ctx contractapi.TransactionContextInterface,
	pedidoIDs string,
) ([]*RegistroLote, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return nil, err
	}
	var ids []string
	if err := json.Unmarshal([]byte(pedidoIDs), &ids); err != nil {
		return nil, fmt.Errorf("LOTE_INVALIDO: lista de pedidos invalida: %v", err)
	}
	if len(ids) == 0 || len(ids) > maxLotePagamentos {
		return nil, fmt.Errorf("LOTE_INVALIDO: o lote deve ter de 1 a %d pedidos, veio com %d", maxLotePagamentos, len(ids))
	}

	cfg, err := lerConfig(ctx)
	if err != nil {
		return nil, err
	}
	if cfg.CanalEmissao == "" {
		return nil, fmt.Errorf("SEM_CANAL_EMISSAO: configure o canalEmissao depois do handshake com a indy_besu")
	}

	resultados := make([]*RegistroLote, len(ids))
	vistos := make(map[string]bool, len(ids))
	var pagos []*PedidoTransferencia
	var lotePagos []*RegistroLote
	var dados [][]byte
	for i, id := range ids {
		r := &RegistroLote{PedidoID: id}
		resultados[i] = r
		// o mesmo pedido duas vezes leria o estado antigo na segunda (o
		// GetState nao ve as escritas da propria tx) e enviaria de novo
		if vistos[id] {
			r.Erro = fmt.Sprintf("PEDIDO_REPETIDO: pedido %s repetido no lote", id)
			continue
		}
		vistos[id] = true
		reg, pago, err := avaliarPagamento(ctx, cfg, id)
		if err != nil {
			r.Erro = err.Error()
			continue
		}
		r.Pago, r.Status, r.Motivo, r.Reenvio = reg.Pago, reg.Status, reg.Motivo, reg.Reenvio
		if pago == nil {
			continue
		}
		d, err := dadosEmissao(pago)
		if err != nil {
			return nil, err
		}
		pagos = append(pagos, pago)
		lotePagos = append(lotePagos, r)
		dados = append(dados, d)
	}
	if len(pagos) == 0 {
		return resultados, nil
	}

	seqs, err := processo.EnviarPacotes(ctx, cfg.PortaEmissao, cfg.CanalEmissao, dados, cfg.TimeoutPacoteSeg)
	if err != nil {
		return nil, err
	}
	for i, pago := range pagos {
		if err := gravarEmissao(ctx, cfg, pago, seqs[i]); err != nil {
			return nil, err
		}
		lotePagos[i].SeqEmissao = seqs[i]
	}
	return resultados, nil
}

// Le o resultado do pagamento do pedido. Pago (success): devolve o pedido com o
// hash, ainda sem o pedido de emissao, que fica com quem chamou (um envio ou um
// lote). Nao pago: grava o que o caso pede (reverted) e devolve o pedido nil.
// Todo erro de validacao vem antes de qualquer escrita.
func avaliarPagamento(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedidoID string,
) (*RegistroPagamento, *PedidoTransferencia, error) {
	pedido, err := lerPedido(ctx, pedidoID)
	if err != nil {
		return nil, nil, err
	}

	if pedido.Estado != processo.AGUARDANDO_PAGAMENTO {
		return nil, nil, fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, não aguarda pagamento", pedidoID, pedido.Estado)
	}

	if pedido.SeqPagamento == 0 {
		return nil, nil, fmt.Errorf("SEM_PAGAMENTO: o pedido %s não enviou pagamento", pedidoID)
	}

	res, err := processo.ConsultarPagamento(ctx, pedido.IDPagamento)
	if err != nil {
		return nil, nil, err
	}

	// so o pacote atual conta: um evento de um envio anterior nao registra nada
	if res.Canal != cfg.CanalPagamento || res.Sequencia != pedido.SeqPagamento {
		return nil, nil, fmt.Errorf("PAGAMENTO_DIVERGENTE: cc_ibc em %s/%d, pedido em %s/%d",
			res.Canal, res.Sequencia, cfg.CanalPagamento, pedido.SeqPagamento)
	}

	switch {
	case res.Estado == processo.ACK_PENDENTE:
		return nil, nil, fmt.Errorf("PAGAMENTO_PENDENTE: o pacote %d do pedido %s aguarda o ack", res.Sequencia, pedidoID)
	case res.Estado == processo.ACK_TIMEOUT:
		return &RegistroPagamento{Status: "TIMEOUT", Reenvio: "MESMA_TRANSACAO"}, nil, nil
	case res.ErroIBC != "":
		return &RegistroPagamento{Status: "ERRO_IBC", Motivo: res.ErroIBC, Reenvio: "MESMA_TRANSACAO"}, nil, nil
	case res.Resultado == nil:
		return nil, nil, fmt.Errorf("PAGAMENTO_INVALIDO: ack do pacote %d sem resultado", res.Sequencia)
	}

	r := res.Resultado
	switch r.Status {
	case "success":
		pedido.HashPagamento = r.Hash
		return &RegistroPagamento{Pago: true, Status: r.Status}, pedido, nil
	case "rejected":
		return &RegistroPagamento{Status: r.Status, Motivo: r.Motivo, Reenvio: "MESMA_TRANSACAO"}, nil, nil
	case "reverted":
		// a XRPLEVM reservou o id com a transacao revertida: a proxima tentativa
		// usa um id novo, e o pedido volta a nao ter pagamento enviado
		pedido.TentativaPagamento++
		pedido.IDPagamento = idPagamento(pedido.ID, pedido.TentativaPagamento)
		pedido.SeqPagamento = 0
		if err := ctx.GetStub().DelState(chaveVP(pedido.ID)); err != nil {
			return nil, nil, err
		}
		if err := salvarPedido(ctx, pedido); err != nil {
			return nil, nil, err
		}
		return &RegistroPagamento{Status: r.Status, Motivo: r.Motivo, Reenvio: "TRANSACAO_NOVA"}, nil, nil
	}
	return nil, nil, fmt.Errorf("PAGAMENTO_INVALIDO: status %q desconhecido", r.Status)
}

// Um pacote ja enviado so pode ir de novo quando nao foi executado: pendente
// aguarda o ack e success aguarda o registro. Os demais casos (timeout, erro
// IBC, rejected) ficam com o cc_ibc, que so aceita a mesma transacao. Depois de
// reverted o id esta reservado: o RegistrarPagamento abre uma nova tentativa.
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
	if res.Resultado != nil && res.Resultado.Status == "reverted" {
		return fmt.Errorf("PAGAMENTO_REVERTIDO: registre o pagamento do pedido %s para a nova tentativa", pedido.ID)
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

	// quem paga e o comprador autenticado, nao um terceiro (sem laranja!!)
	if !common.IsHexAddress(pedido.ContaXRPLComprador) {
		return fmt.Sprintf("conta do comprador %q não é um endereço EVM", pedido.ContaXRPLComprador)
	}

	de, err := types.Sender(types.LatestSignerForChainID(tx.ChainId()), &tx)
	if err != nil || de != common.HexToAddress(pedido.ContaXRPLComprador) {
		return fmt.Sprintf("tx assinada por %v, esperado o comprador %s", de, pedido.ContaXRPLComprador)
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

// conta na XRPLEVM de um did:ethr: o endereco do DID (mesma chave secp256k1)
func contaDoDID(did string) (string, error) {
	conta := did[strings.LastIndex(did, ":")+1:]
	if !strings.HasPrefix(did, "did:ethr:") || !strings.HasPrefix(conta, "0x") || !common.IsHexAddress(conta) {
		return "", fmt.Errorf("DID_SEM_CONTA: %s não é um did:ethr com endereço", did)
	}
	return common.HexToAddress(conta).Hex(), nil
}

// id do pagamento: keccak256 da referencia textual, o id do pedido na primeira
// tentativa e "<id>#<n>" nas seguintes (o ID_PEDIDO do create_vp.py)
func idPagamento(pedidoID string, tentativa uint64) string {
	referencia := pedidoID
	if tentativa > 1 {
		referencia = fmt.Sprintf("%s#%d", pedidoID, tentativa)
	}
	h := sha3.NewLegacyKeccak256()
	h.Write([]byte(referencia))
	return "0x" + hex.EncodeToString(h.Sum(nil))
}
