package main

import (
	"fmt"
	"strings"
	"time"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"

	"processo"
)

// Execucao do contrato: pagamento feito (direto ao vendedor, sem custodia) ->
// emissao da nova CRLV na indy_besu por IBC -> transferencia da propriedade no
// cc_veiculo. Depois do pago a nova CRLV tem de sair: nada aqui recusa por regra
// de negocio.

// Substitui o registro do pagamento na XRPL enquanto ele nao existe: sem
// comprovante, pede a emissao da nova CRLV como o registro do pagamento faz.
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

	return solicitarEmissao(ctx, cfg, pedido)
}

// Chamada pelo backend ao receber o AckRecebido do pacote de emissao: confere o
// ack do DetranEmissor e transfere a propriedade. O pagamento ja foi ao
// vendedor, entao nao ha escrow a liberar.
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

	pedido.CRLVNova = resp.IDCRLV
	pedido.Estado = processo.CONCLUIDO
	return salvarPedido(ctx, pedido)
}

// Chamada pelo backend ao receber o PacoteTimeout do pacote de emissao: o pacote
// expirou sem chegar ao DetranEmissor (o timeout prova que nao foi recebido),
// entao o mesmo pedido de emissao e enviado de novo. O pedido continua em
// AGUARDANDO_CRLV com a nova sequencia.
func (s *SmartContract) ReenviarEmissao(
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
	// so o pacote atual conta: um evento de um pacote ja reenviado nao reenvia
	// de novo
	res, err := processo.ConsultarAck(ctx, cfg.PortaEmissao, cfg.CanalEmissao, pedido.SeqEmissao)
	if err != nil {
		return err
	}
	if res.Estado != processo.ACK_TIMEOUT {
		return fmt.Errorf("SEM_TIMEOUT: o pacote %d do pedido %s está %s", pedido.SeqEmissao, pedidoID, res.Estado)
	}
	return enviarEmissao(ctx, cfg, pedido)
}

// ============== Passos da maquina de estados ==============

// Envia o SolicitaEmissaoCRLV ao DetranEmissor e deixa o pedido aguardando a CRLV.
// Ponto de entrada do pagamento: quem registra o pagamento feito chama esta
// funcao, na mesma transacao, com o pedido ainda em AGUARDANDO_PAGAMENTO (nao
// fica pedido pago sem o pacote enviado).
func solicitarEmissao(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
) error {
	if pedido.Estado != processo.AGUARDANDO_PAGAMENTO {
		return fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, não aguarda pagamento", pedido.ID, pedido.Estado)
	}
	return enviarEmissao(ctx, cfg, pedido)
}

// Envia o SolicitaEmissaoCRLV do pedido, guarda a sequencia e grava
// AGUARDANDO_CRLV. Usada no primeiro envio e no reenvio depois de um timeout.
func enviarEmissao(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
) error {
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

// ============== Validacoes ==============

// Recusa o envio do pagamento depois do prazo da reserva. Vale so para o envio:
// o pagamento que volta feito e aceito mesmo depois do prazo, porque o dinheiro
// ja saiu.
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
