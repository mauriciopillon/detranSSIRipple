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

// transferencia: vendedor -> comprador.
//
//	SolicitarTransferencia -> AGUARDANDO_PAGAMENTO
//	EnviarPagamento        -> AGUARDANDO_PAGAMENTO (VP ao cc_ibc, aguarda o ack)
//	RegistrarPagamento     -> AGUARDANDO_CRLV (pago: pacote ao DetranEmissor; nao pago: a
//	                          VP vai de novo pelo ReenviarPagamento ou, depois de reverted,
//	                          uma VP nova)
//	ReenviarEmissao        -> AGUARDANDO_CRLV (mesmo pedido de emissao, depois de um timeout)
//	ConcluirTransferencia  -> CONCLUIDO (ack com a nova CRLV)
//
// Chaves no world state:
//
//	CONFIG                -> processo.Config
//	PEDIDO:<id>           -> PedidoTransferencia
//	ENVIO:<canal>:<seq>   -> id do pedido que enviou o pacote
//	NONCE_USADO~<nonce>   -> id do pedido que usou o pedido de prova (chave composta)
type SmartContract struct {
	contractapi.Contract
}

type PedidoTransferencia struct {
	processo.PedidoBase
	Placa string `json:"placa"` // chave do veiculo no cc_veiculo

	// pagamento na XRPLEVM
	IDPagamento        string `json:"idPagamento"`        // id_pedido da VP e do registro no cc_ibc (keccak256 da referencia)
	TentativaPagamento uint64 `json:"tentativaPagamento"` // nova a cada pagamento revertido (o id fica reservado na XRPLEVM)
	SeqPagamento       uint64 `json:"seqPagamento"`       // sequencia do pacote do pagamento
	HashPagamento      string `json:"hashPagamento"`      // hash da transacao executada na XRPLEVM

	// execucao do contrato
	CRLVAnterior string              `json:"crlvAnterior"` // CRLV vigente devolvida pela reserva
	CredDefCRLV  processo.RefCredDef `json:"credDefCRLV"`  // CredDef da CRLV provada pelo vendedor
	SeqEmissao   uint64              `json:"seqEmissao"`   // sequencia do pacote SolicitaEmissaoCRLV
	CRLVNova     string              `json:"crlvNova"`     // id da CRLV emitida ao comprador
}

const (
	CC_VEICULO   = "cc_veiculo"
	CHAVE_CONFIG = "CONFIG"
	EVENTO       = "PedidoAtualizado"

	// limite de CredDefs por pedido
	MAX_CRED_DEFS = 16
)

var hashValido = regexp.MustCompile(`^0x[0-9a-f]{64}$`)

// ============== Configuracao ==============

// Grava os parametros do processo
func (s *SmartContract) Configurar(
	ctx contractapi.TransactionContextInterface,
	cfg processo.Config,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}
	if cfg.DIDDetran == "" || cfg.ContaXRPLDetran == "" {
		return fmt.Errorf("didDetran e contaXRPLDetran não podem ser vazios")
	}
	if err := processo.ValorPositivo(cfg.TaxaDetran); err != nil {
		return fmt.Errorf("taxaDetran: %v", err)
	}
	if cfg.PrazoPagamentoSeg <= 0 {
		return fmt.Errorf("prazoPagamentoSeg deve ser maior que zero")
	}
	if _, err := chaveServico(cfg.ChaveServico); err != nil {
		return err
	}
	// o canal da emissao so existe depois do handshake e pode entrar numa nova configuracao
	if cfg.CredDefCRLV == "" || cfg.PortaEmissao == "" || cfg.TimeoutPacoteSeg == 0 {
		return fmt.Errorf("credDefCRLV, portaEmissao e timeoutPacoteSeg são obrigatórios")
	}
	// o canal do pagamento tambem so existe depois do handshake com a XRPLEVM
	if cfg.PortaPagamento == "" || cfg.TimeoutPagamentoSeg == 0 || cfg.ChainIDPagamento == 0 {
		return fmt.Errorf("portaPagamento, timeoutPagamentoSeg e chainIdPagamento são obrigatórios")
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

// O pedido ja nasce em AGUARDANDO_PAGAMENTO, com o prazo. As contas na XRPLEVM
// sao os enderecos dos DIDs provados (a carteira paga com a chave do DID), nao
// dados informados pelo front.
func (s *SmartContract) SolicitarTransferencia(
	ctx contractapi.TransactionContextInterface,
	placa string,
	formato string,
	atestadoVendedor string,
	atestadoComprador string,
	valorVeiculo string,
) (string, error) {
	if err := processo.ExigirDetran(ctx); err != nil {
		return "", err
	}

	// ============== Validacoes iniciais ==============
	if placa == "" {
		return "", fmt.Errorf("placa não pode ser vazia")
	}

	if formato != processo.FORMATO_ANONCREDS {
		return "", fmt.Errorf("FORMATO_INVALIDO: formato %q não suportado (só %s)", formato, processo.FORMATO_ANONCREDS)
	}

	if err := processo.ValorPositivo(valorVeiculo); err != nil {
		return "", fmt.Errorf("valorVeiculo: %v", err)
	}

	cfg, err := lerConfig(ctx)
	if err != nil {
		return "", err
	}

	agora, err := processo.TempoTransacao(ctx)
	if err != nil {
		return "", err
	}

	// ============== Provas (atestados do servico)  ==============
	vendedor, err := verificarParte(ctx, cfg, "vendedor", placa, atestadoVendedor, agora)
	if err != nil {
		return "", err
	}

	if p := revelado(vendedor, "placa"); p != placa {
		return "", fmt.Errorf("PLACA_DIVERGENTE: a CRLV provada é da placa %q, não de %s", p, placa)
	}

	comprador, err := verificarParte(ctx, cfg, "comprador", placa, atestadoComprador, agora)
	if err != nil {
		return "", err
	}

	didVendedor, didComprador := vendedor.Titular, comprador.Titular
	if strings.EqualFold(didVendedor, didComprador) {
		return "", fmt.Errorf("vendedor e comprador não podem ser o mesmo DID")
	}

	contaVendedor, err := contaDoDID(didVendedor)
	if err != nil {
		return "", err
	}

	contaComprador, err := contaDoDID(didComprador)
	if err != nil {
		return "", err
	}

	credDefs, err := validarCredDefs(unirCredDefs(vendedor, comprador))
	if err != nil {
		return "", err
	}

	// a nova CRLV sai na mesma CredDef: o ack tem de devolver este hash
	credDefCRLV, ok := buscarCredDef(credDefs, cfg.CredDefCRLV)
	if !ok || !contemCredDef(vendedor, cfg.CredDefCRLV) {
		return "", fmt.Errorf("CRLV_DIVERGENTE: a prova do vendedor não usa a CredDef da CRLV do Detran (%s)", cfg.CredDefCRLV)
	}

	pedidoID := "TRF-" + ctx.GetStub().GetTxID()[:16]
	if existe, err := ctx.GetStub().GetState(chavePedido(pedidoID)); err != nil {
		return "", fmt.Errorf("erro ao ler o ledger: %v", err)
	} else if existe != nil {
		return "", fmt.Errorf("pedido %s já existe", pedidoID)
	}

	// ============== Reserva do veiculo (C2C) ==============
	crlvAnterior, err := processo.Invocar(ctx, CC_VEICULO, "ReservarParaTransferencia", placa, pedidoID, didVendedor)
	if err != nil {
		return "", err
	}

	// ============== Pedidos de prova usados ==============
	for _, v := range []*Veredito{vendedor, comprador} {
		if err := marcarNonce(ctx, v, pedidoID); err != nil {
			return "", err
		}
	}

	// ============== Grava o pedido ==============
	criadoEm := processo.FormatarData(agora)
	pedido := PedidoTransferencia{
		PedidoBase: processo.PedidoBase{
			ID:                 pedidoID,
			Estado:             processo.AGUARDANDO_PAGAMENTO,
			DIDOrigem:          didVendedor,
			DIDComprador:       didComprador,
			Formato:            formato,
			CredDefs:           credDefs,
			ValorVeiculo:       valorVeiculo,
			ContaXRPLOrigem:    contaVendedor,
			ContaXRPLComprador: contaComprador,
			PrazoPagamento:     processo.FormatarData(agora.Add(time.Duration(cfg.PrazoPagamentoSeg) * time.Second)),
			CriadoEm:           criadoEm,
			AtualizadoEm:       criadoEm,
		},
		Placa:              placa,
		IDPagamento:        idPagamento(pedidoID, 1),
		TentativaPagamento: 1,
		CRLVAnterior:       string(crlvAnterior),
		CredDefCRLV:        credDefCRLV,
	}

	if err := salvarPedido(ctx, &pedido); err != nil {
		return "", err
	}
	return pedidoID, nil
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

// ============== Validacoes ==============

// CredDefs das duas provas, sem repetir (a CNH aparece nas duas)
func unirCredDefs(
	vereditos ...*Veredito,
) []processo.RefCredDef {
	vistas := map[string]bool{}
	credDefs := []processo.RefCredDef{}
	for _, v := range vereditos {
		for _, c := range v.CredDefs {
			if !vistas[c.ID] {
				vistas[c.ID] = true
				credDefs = append(credDefs, processo.RefCredDef{ID: c.ID, Hash: c.Hash})
			}
		}
	}
	return credDefs
}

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

// CredDef da lista pelo id
func buscarCredDef(
	credDefs []processo.RefCredDef,
	id string,
) (processo.RefCredDef, bool) {
	for _, c := range credDefs {
		if c.ID == id {
			return c, true
		}
	}
	return processo.RefCredDef{}, false
}

// a prova da parte usou a CredDef
func contemCredDef(
	v *Veredito,
	id string,
) bool {
	for _, c := range v.CredDefs {
		if c.ID == id {
			return true
		}
	}
	return false
}

// ============== Funcoes Auxiliares ==============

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

// registra que o pedido enviou o pacote, para achar o pedido pelo evento do cc_ibc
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
