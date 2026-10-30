package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"

	"processo"
)

// transferencia: vendedor -> comprador. So o fluxo feliz da AuthN/Z; os fluxos de
// erro (FALHOU, cancelamento, liberacao da reserva) entram depois.
//
//	SolicitarTransferencia -> AGUARDANDO_IDENTIDADE
//	AvancarPedido (ack da consulta ok) -> AGUARDANDO_PAGAMENTO
//
// Chaves no world state:
//
//	CONFIG                    -> processo.Config
//	PEDIDO:<id>               -> PedidoTransferencia
//	ENVIO:<canal>:<sequencia> -> id do pedido que enviou o pacote
type SmartContract struct {
	contractapi.Contract
}

type PedidoTransferencia struct {
	processo.PedidoBase
	Placa string `json:"placa"` // chave do veiculo no cc_veiculo
}

const (
	CC_VEICULO   = "cc_veiculo"
	CHAVE_CONFIG = "CONFIG"
	EVENTO       = "PedidoAtualizado"

	// limite de itens por lista do DetranVerifier
	MAX_CRED_DEFS = 16
)

var hashValido = regexp.MustCompile(`^0x[0-9a-f]{64}$`)

// ============== Configuracao IBC ==============

// Grava os parametros do processo
func (s *SmartContract) Configurar(
	ctx contractapi.TransactionContextInterface,
	cfg processo.Config,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}
	if cfg.PortaIBC == "" || cfg.CanalIndy == "" {
		return fmt.Errorf("portaIBC e canalIndy não podem ser vazios")
	}
	if cfg.DIDDetran == "" || cfg.ContaXRPLDetran == "" {
		return fmt.Errorf("didDetran e contaXRPLDetran não podem ser vazios")
	}
	if err := processo.ValorPositivo(cfg.TaxaDetran); err != nil {
		return fmt.Errorf("taxaDetran: %v", err)
	}
	if cfg.TimeoutPacoteSeg == 0 || cfg.PrazoPagamentoSeg <= 0 {
		return fmt.Errorf("timeoutPacoteSeg e prazoPagamentoSeg devem ser maiores que zero")
	}

	cfgJSON, err := json.Marshal(cfg)
	if err != nil {
		return fmt.Errorf("erro ao serializar config: %v", err)
	}
	return ctx.GetStub().PutState(CHAVE_CONFIG, cfgJSON)
}

func (s *SmartContract) ConsultarConfig(
	ctx contractapi.TransactionContextInterface,
) (*processo.Config, error) {
	return lerConfig(ctx)
}

// ============== AuthN/Z ==============

// Cria o pedido, reserva o veiculo e envia a consulta de identidade ao Indy, tudo na
// mesma transacao.
func (s *SmartContract) SolicitarTransferencia(
	ctx contractapi.TransactionContextInterface,
	placa string,
	didVendedor string,
	didComprador string,
	formato string,
	credDefs []processo.RefCredDef,
	valorVeiculo string,
	contaXRPLVendedor string,
	contaXRPLComprador string,
) (string, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return "", err
	}

	// ============== Validacoes iniciais ==============
	if placa == "" || didVendedor == "" || didComprador == "" {
		return "", fmt.Errorf("placa, didVendedor e didComprador não podem ser vazios")
	}
	if didVendedor == didComprador {
		return "", fmt.Errorf("vendedor e comprador não podem ser o mesmo DID")
	}
	if formato != processo.FORMATO_ANONCREDS {
		return "", fmt.Errorf("FORMATO_INVALIDO: formato %q não suportado (só %s)", formato, processo.FORMATO_ANONCREDS)
	}
	if contaXRPLVendedor == "" || contaXRPLComprador == "" {
		return "", fmt.Errorf("contas XRPL do vendedor e do comprador não podem ser vazias")
	}
	if err := processo.ValorPositivo(valorVeiculo); err != nil {
		return "", fmt.Errorf("valorVeiculo: %v", err)
	}
	credDefs, err := validarCredDefs(credDefs)
	if err != nil {
		return "", err
	}

	cfg, err := lerConfig(ctx)
	if err != nil {
		return "", err
	}

	pedidoID := "TRF-" + ctx.GetStub().GetTxID()[:16]
	if existe, err := ctx.GetStub().GetState(chavePedido(pedidoID)); err != nil {
		return "", fmt.Errorf("erro ao ler o ledger: %v", err)
	} else if existe != nil {
		return "", fmt.Errorf("pedido %s já existe", pedidoID)
	}

	// ============== Reserva do veiculo (C2C) ==============
	if _, err := processo.Invocar(ctx, CC_VEICULO, "ReservarParaTransferencia", placa, pedidoID, didVendedor); err != nil {
		return "", err
	}

	// ============== Consulta de identidade ao Indy via IBC ==============
	consulta := processo.ConsultaPartes{
		PedidoID: pedidoID,
		Formato:  formato,
		DIDs:     []string{didVendedor, didComprador},
		CredDefs: idsCredDefs(credDefs),
	}

	dados, err := processo.Codificar(consulta)
	if err != nil {
		return "", err
	}

	seq, err := processo.EnviarPacote(ctx, cfg.PortaIBC, cfg.CanalIndy, dados, cfg.TimeoutPacoteSeg)
	if err != nil {
		return "", err
	}

	// ============== Grava o pedido ==============
	agora, err := processo.DataTransacao(ctx)
	if err != nil {
		return "", err
	}
	pedido := PedidoTransferencia{
		PedidoBase: processo.PedidoBase{
			ID:                 pedidoID,
			Estado:             processo.AGUARDANDO_IDENTIDADE,
			DIDOrigem:          didVendedor,
			DIDComprador:       didComprador,
			Formato:            formato,
			CredDefs:           credDefs,
			ValorVeiculo:       valorVeiculo,
			ContaXRPLOrigem:    contaXRPLVendedor,
			ContaXRPLComprador: contaXRPLComprador,
			SeqConsulta:        seq,
			CriadoEm:           agora,
			AtualizadoEm:       agora,
		},
		Placa: placa,
	}

	if err := registrarEnvio(ctx, cfg.CanalIndy, seq, pedidoID); err != nil {
		return "", err
	}

	if err := salvarPedido(ctx, &pedido); err != nil {
		return "", err
	}
	return pedidoID, nil
}

// Um passo da maquina de estados, disparado pelo servico do Detran ao receber o
// evento AckRecebido do cc_ibc: le o ack da consulta e, se aprovado, leva o pedido
// para AGUARDANDO_PAGAMENTO.
func (s *SmartContract) AvancarPedido(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
) (string, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return "", err
	}
	pedido, err := lerPedido(ctx, pedidoID)
	if err != nil {
		return "", err
	}
	cfg, err := lerConfig(ctx)
	if err != nil {
		return "", err
	}

	if pedido.Estado != processo.AGUARDANDO_IDENTIDADE {
		return "", fmt.Errorf("ESTADO_INVALIDO: pedido %s está %s, nada a fazer na AuthN/Z", pedidoID, pedido.Estado)
	}
	if err := avancarIdentidade(ctx, cfg, pedido); err != nil {
		return "", err
	}
	return string(pedido.Estado), nil
}

// ============== Leituras ==============

// consulta o pedido e devolve o estado atual
func (s *SmartContract) ConsultarPedido(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
) (*PedidoTransferencia, error) {
	return lerPedido(ctx, pedidoID)
}

// Lista todos os pedidos
func (s *SmartContract) ListarPedidos(
	ctx contractapi.TransactionContextInterface,
) ([]*PedidoTransferencia, error) {
	// ';' e o caractere seguinte a ':', entao o intervalo pega so PEDIDO:*
	iter, err := ctx.GetStub().GetStateByRange("PEDIDO:", "PEDIDO;")
	if err != nil {
		return nil, fmt.Errorf("erro ao ler o ledger: %v", err)
	}
	defer iter.Close()

	pedidos := []*PedidoTransferencia{}
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, fmt.Errorf("erro ao ler o ledger: %v", err)
		}
		var p PedidoTransferencia
		if err := json.Unmarshal(kv.Value, &p); err != nil {
			return nil, fmt.Errorf("erro ao desserializar pedido %s: %v", kv.Key, err)
		}
		pedidos = append(pedidos, &p)
	}
	return pedidos, nil
}

// Devolve o pedido que enviou o pacote
func (s *SmartContract) PedidoPorSequencia(
	ctx contractapi.TransactionContextInterface,
	canal string,
	sequencia uint64,
) (string, error) {
	id, err := ctx.GetStub().GetState(chaveEnvio(canal, sequencia))
	if err != nil {
		return "", fmt.Errorf("erro ao ler o ledger: %v", err)
	}
	if id == nil {
		return "", fmt.Errorf("nenhum pedido enviou o pacote %d no canal %s", sequencia, canal)
	}
	return string(id), nil
}

// ============== Passos da maquina de estados ==============

// Avanca o estado do pedido apos a identidade ser verificada.
func avancarIdentidade(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	pedido *PedidoTransferencia,
) error {
	res, err := processo.ConsultarAck(ctx, cfg.PortaIBC, cfg.CanalIndy, pedido.SeqConsulta)
	if err != nil {
		return err
	}

	if res.Estado != processo.ACK_RECEBIDO {
		return fmt.Errorf("ACK_INDISPONIVEL: o ack do pacote %d está %s", pedido.SeqConsulta, res.Estado)
	}

	var resp processo.RespostaConsulta
	if err := processo.Decodificar(res.Ack, &resp); err != nil {
		return err
	}

	if motivo := validarRespostaConsulta(pedido, resp); motivo != "" {
		return fmt.Errorf("IDENTIDADE_REPROVADA: %s", motivo)
	}

	agora, err := processo.TempoTransacao(ctx)
	if err != nil {
		return err
	}

	pedido.PrazoPagamento = processo.FormatarData(agora.Add(time.Duration(cfg.PrazoPagamentoSeg) * time.Second))
	pedido.Estado = processo.AGUARDANDO_PAGAMENTO
	return salvarPedido(ctx, pedido)
}

// ============== Validacoes ==============

func validarCredDefs(
	credDefs []processo.RefCredDef,
) ([]processo.RefCredDef, error) {
	if len(credDefs) == 0 || len(credDefs) > MAX_CRED_DEFS {
		return nil, fmt.Errorf("CREDDEFS_INVALIDAS: esperadas de 1 a %d CredDefs, recebidas %d", MAX_CRED_DEFS, len(credDefs))
	}

	vistas := map[string]bool{}
	normalizadas := make([]processo.RefCredDef, 0, len(credDefs))

	for _, c := range credDefs {
		if c.ID == "" || vistas[c.ID] {
			return nil, fmt.Errorf("CREDDEFS_INVALIDAS: id de CredDef vazio ou repetido: %q", c.ID)
		}
		vistas[c.ID] = true
		hash := strings.ToLower(c.Hash)
		if !hashValido.MatchString(hash) {
			return nil, fmt.Errorf("CREDDEFS_INVALIDAS: hash da CredDef %s não é um keccak256 em hex: %q", c.ID, c.Hash)
		}
		normalizadas = append(normalizadas, processo.RefCredDef{ID: c.ID, Hash: hash})
	}
	return normalizadas, nil
}

// confere a resposta do Indy; devolve o motivo da reprovacao ou "" se aprovada
func validarRespostaConsulta(
	pedido *PedidoTransferencia,
	resp processo.RespostaConsulta,
) string {
	if !resp.Ok {
		return "recusado pelo Indy: " + resp.Motivo
	}

	if len(resp.Hashes) != len(pedido.CredDefs) {
		return fmt.Sprintf("ack com %d hashes, esperados %d", len(resp.Hashes), len(pedido.CredDefs))
	}

	for i, c := range pedido.CredDefs {
		if !strings.EqualFold(resp.Hashes[i], c.Hash) {
			return fmt.Sprintf("hash da CredDef %s divergente: servico %s, Indy %s", c.ID, c.Hash, resp.Hashes[i])
		}
	}
	return ""
}

// ============== Funcoes Auxiliares ==============

func idsCredDefs(
	credDefs []processo.RefCredDef,
) []string {
	ids := make([]string, 0, len(credDefs))
	for _, c := range credDefs {
		ids = append(ids, c.ID)
	}
	return ids
}

func chavePedido(
	id string,
) string {
	return "PEDIDO:" + id
}

func chaveEnvio(
	canal string,
	seq uint64,
) string {
	return "ENVIO:" + canal + ":" + strconv.FormatUint(seq, 10)
}

// registra que o pedido enviou o pacote para poder consultar o pedido ao receber o evento do cc_ibc
func registrarEnvio(
	ctx contractapi.TransactionContextInterface,
	canal string,
	seq uint64,
	pedidoID string,
) error {
	if err := ctx.GetStub().PutState(chaveEnvio(canal, seq), []byte(pedidoID)); err != nil {
		return fmt.Errorf("erro ao registrar o envio do pacote: %v", err)
	}
	return nil
}

func lerConfig(
	ctx contractapi.TransactionContextInterface,
) (*processo.Config, error) {
	cfgJSON, err := ctx.GetStub().GetState(CHAVE_CONFIG)
	if err != nil {
		return nil, fmt.Errorf("erro ao ler a config: %v", err)
	}
	if cfgJSON == nil {
		return nil, fmt.Errorf("SEM_CONFIG: chame Configurar antes")
	}
	var cfg processo.Config
	if err := json.Unmarshal(cfgJSON, &cfg); err != nil {
		return nil, fmt.Errorf("erro ao desserializar a config: %v", err)
	}
	return &cfg, nil
}

func lerPedido(
	ctx contractapi.TransactionContextInterface,
	pedidoID string,
) (*PedidoTransferencia, error) {
	if pedidoID == "" {
		return nil, fmt.Errorf("pedidoID não pode ser vazio")
	}
	pedidoJSON, err := ctx.GetStub().GetState(chavePedido(pedidoID))
	if err != nil {
		return nil, fmt.Errorf("erro ao ler o pedido: %v", err)
	}
	if pedidoJSON == nil {
		return nil, fmt.Errorf("PEDIDO_NAO_ENCONTRADO: pedido %s não encontrado", pedidoID)
	}
	var pedido PedidoTransferencia
	if err := json.Unmarshal(pedidoJSON, &pedido); err != nil {
		return nil, fmt.Errorf("erro ao desserializar o pedido: %v", err)
	}
	return &pedido, nil
}

// atualiza a data, grava o pedido e emite o evento PedidoAtualizado
func salvarPedido(
	ctx contractapi.TransactionContextInterface,
	pedido *PedidoTransferencia,
) error {
	agora, err := processo.DataTransacao(ctx)
	if err != nil {
		return err
	}
	pedido.AtualizadoEm = agora

	pedidoJSON, err := json.Marshal(pedido)
	if err != nil {
		return fmt.Errorf("erro ao serializar o pedido: %v", err)
	}
	if err := ctx.GetStub().PutState(chavePedido(pedido.ID), pedidoJSON); err != nil {
		return fmt.Errorf("erro ao salvar o pedido: %v", err)
	}

	evento, err := json.Marshal(map[string]string{"id": pedido.ID, "estado": string(pedido.Estado)})
	if err != nil {
		return fmt.Errorf("erro ao serializar o evento: %v", err)
	}
	return ctx.GetStub().SetEvent(EVENTO, evento)
}

func main() {
	chaincode, err := contractapi.NewChaincode(new(SmartContract))
	if err != nil {
		log.Panicf("Erro ao criar chaincode: %v", err)
	}

	server := &shim.ChaincodeServer{
		CCID:     os.Getenv("CORE_CHAINCODE_ID_NAME"),
		Address:  os.Getenv("CHAINCODE_SERVER_ADDRESS"),
		CC:       chaincode,
		TLSProps: shim.TLSProperties{Disabled: true},
	}

	if err := server.Start(); err != nil {
		log.Panicf("Erro ao iniciar chaincode: %v", err)
	}
}
