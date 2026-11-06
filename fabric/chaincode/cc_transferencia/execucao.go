package main

import (
	"fmt"
	"strings"
	"time"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"

	"processo"
)

// Execucao do contrato: pagamento custodiado -> emissao da nova CRLV na
// indy_besu por IBC -> transferencia da propriedade no cc_veiculo.

// Substitui o RegistrarPagamento enquanto o pagamento na XRPL nao existe: leva o
// pedido a PAGAMENTO_CUSTODIADO sem comprovante e pede a emissao da nova CRLV.
func (s *SmartContract) SimularPagamento(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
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

	pedido.Estado = processo.PAGAMENTO_CUSTODIADO
	return solicitarEmissao(ctx, cfg, pedido)
}

// Chamada pelo backend ao receber o AckRecebido do pacote de emissao: confere o
// ack do DetranEmissor, transfere a propriedade e libera o escrow.
func (s *SmartContract) ConcluirTransferencia(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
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

	if pedido.Estado != processo.AGUARDANDO_CRLV {
		return fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, não aguarda a CRLV", pedidoID, pedido.Estado)
	}

	res, err := processo.ConsultarAck(ctx, cfg.PortaEmissao, cfg.CanalEmissao, pedido.SeqEmissao)
	if err != nil {
		return err
	}
	if res.Estado != processo.ACK_RECEBIDO {
		return fmt.Errorf("ACK_INDISPONIVEL: o ack do pacote %d está %s", pedido.SeqEmissao, res.Estado)
	}

	var resp processo.RespostaEmissao
	if err := processo.Decodificar(res.Ack, &resp); err != nil {
		return err
	}
	if motivo := validarRespostaEmissao(pedido, resp); motivo != "" {
		return fmt.Errorf("EMISSAO_REPROVADA: %s", motivo)
	}

	// ============== Transferencia (C2C) ==============
	if _, err := processo.Invocar(ctx, CC_VEICULO, "TransferirPropriedade", pedido.Placa, pedido.ID, pedido.DIDComprador, resp.IDCRLV); err != nil {
		return err
	}
	if err := liberarEscrow(ctx, cfg, pedido); err != nil {
		return err
	}

	pedido.CRLVNova = resp.IDCRLV
	pedido.Estado = processo.CONCLUIDO
	return salvarPedido(ctx, pedido)
}

// ============== Passos da maquina de estados ==============

// Envia o SolicitaEmissaoCRLV ao DetranEmissor e deixa o pedido aguardando a CRLV.
// Ponto de entrada do pagamento: quem registra o pagamento leva o pedido a
// PAGAMENTO_CUSTODIADO e chama esta funcao.
func solicitarEmissao(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
) error {
	if pedido.Estado != processo.PAGAMENTO_CUSTODIADO {
		return fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, sem pagamento custodiado", pedido.ID, pedido.Estado)
	}
	if cfg.CanalEmissao == "" {
		return fmt.Errorf("SEM_CANAL_EMISSAO: configure o canalEmissao depois do handshake com a indy_besu")
	}

	dados, err := processo.Codificar(processo.SolicitaEmissaoCRLV{
		PedidoID:     pedido.ID,
		Placa:        pedido.Placa,
		DIDVendedor:  pedido.DIDOrigem,
		DIDComprador: pedido.DIDComprador,
		CRLVAnterior: pedido.CRLVAnterior,
		CredDefCRLV:  pedido.CredDefCRLV.ID,
	})
	if err != nil {
		return err
	}
	seq, err := processo.EnviarPacote(ctx, cfg.PortaEmissao, cfg.CanalEmissao, dados, cfg.TimeoutPacoteSeg)
	if err != nil {
		return err
	}
	if err := registrarEnvio(ctx, cfg.CanalEmissao, seq, pedido.ID); err != nil {
		return err
	}

	pedido.SeqEmissao = seq
	pedido.Estado = processo.AGUARDANDO_CRLV
	return salvarPedido(ctx, pedido)
}

// Libera o pagamento custodiado ao vendedor e ao Detran. Vazio ate o pagamento
// na XRPL existir: quem fizer o pagamento envia aqui o ReleaseEscrow.
func liberarEscrow(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
) error {
	return nil
}

// ============== Validacoes ==============

// recusa o pagamento depois do prazo
func exigirPrazo(
	ctx contractapi.TransactionContextInterface,
	pedido *PedidoTransferencia,
) error {
	prazo, err := time.Parse(time.RFC3339, pedido.PrazoPagamento)
	if err != nil {
		return fmt.Errorf("prazo de pagamento invalido no pedido %s: %v", pedido.ID, err)
	}
	agora, err := processo.TempoTransacao(ctx)
	if err != nil {
		return err
	}
	if agora.After(prazo) {
		return fmt.Errorf("PRAZO_EXPIRADO: o prazo de pagamento do pedido %s terminou em %s", pedido.ID, pedido.PrazoPagamento)
	}
	return nil
}

// confere o ack do DetranEmissor; devolve o motivo da reprovacao ou "" se aprovado
func validarRespostaEmissao(
	pedido *PedidoTransferencia,
	resp processo.RespostaEmissao,
) string {
	if !resp.Ok {
		return "recusada pelo Indy: " + resp.Motivo
	}
	if resp.PedidoID != pedido.ID {
		return fmt.Sprintf("ack do pedido %s, esperado %s", resp.PedidoID, pedido.ID)
	}
	if resp.IDCRLV == "" || resp.IDCRLV == pedido.CRLVAnterior {
		return fmt.Sprintf("id da nova CRLV invalido: %q", resp.IDCRLV)
	}
	if !strings.EqualFold(resp.HashCredDef, pedido.CredDefCRLV.Hash) {
		return fmt.Sprintf("hash da CredDef da CRLV divergente: pedido %s, Indy %s", pedido.CredDefCRLV.Hash, resp.HashCredDef)
	}
	return ""
}
