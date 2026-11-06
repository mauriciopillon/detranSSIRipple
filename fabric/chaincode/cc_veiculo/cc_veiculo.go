package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"strings"

	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"

	"processo"
)

// Registro do veiculo e reserva para transferencia
type SmartContract struct {
	contractapi.Contract
}

// Situacao do veiculo
type SituacaoVeiculo string

const (
	REGULAR          SituacaoVeiculo = "Regular"
	EM_TRANSFERENCIA SituacaoVeiculo = "Em Transferência"
)

// representacao do veiculo no ledger
type Veiculo struct {
	Placa         string `json:"placa"`
	Modelo        string `json:"modelo"`
	AnoFabricacao int    `json:"anoFabricacao"`
	Cor           string `json:"cor"`

	DIDProprietario string `json:"didProprietario"`
	VCCRLVID        string `json:"vcCRLVID"` // CRLV vigente: vai no pedido de emissao para ser revogada e e trocada pela nova que volta no ack

	Situacao       SituacaoVeiculo `json:"situacao"`
	PedidoAbertoID string          `json:"pedidoAbertoID"` // pedido que reservou o veiculo (vazio se livre)
	CriadoEm       string          `json:"criadoEm"`
	AtualizadoEm   string          `json:"atualizadoEm"`
}

// ============== Funcoes Principais ==============

// Funcao para criar um novo veiculo (carga inicial feita pelo Detran)
func (s *SmartContract) CriarVeiculo(
	ctx contractapi.TransactionContextInterface,
	placa string,
	modelo string,
	anoFabricacao int,
	cor string,
	didProprietario string,
	vcCRLVID string,
) error {
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}

	// ============== Validacoes iniciais ==============
	if placa == "" {
		return fmt.Errorf("placa não pode ser vazia")
	}

	if modelo == "" {
		return fmt.Errorf("modelo não pode ser vazio")
	}

	if anoFabricacao <= 0 {
		return fmt.Errorf("anoFabricacao deve ser maior que zero")
	}

	if cor == "" {
		return fmt.Errorf("cor não pode ser vazia")
	}

	if didProprietario == "" {
		return fmt.Errorf("didProprietario não pode ser vazio")
	}

	if vcCRLVID == "" {
		return fmt.Errorf("vcCRLVID não pode ser vazio")
	}

	// ============== Valida se existe veiculo com a mesma placa ==============
	// sem essa checagem o PutState sobrescreveria o veiculo (e o dono) existente
	existe, err := ctx.GetStub().GetState(chaveVeiculo(placa))
	if err != nil {
		return fmt.Errorf("erro ao verificar existencia de veiculo: %v", err)
	}
	if existe != nil {
		return fmt.Errorf("VEICULO_EXISTENTE: veiculo com placa %s já existe", placa)
	}

	// ============= Cria o veiculo ==============
	agora, err := processo.DataTransacao(ctx)
	if err != nil {
		return err
	}

	veiculo := Veiculo{
		Placa:           placa,
		Modelo:          modelo,
		AnoFabricacao:   anoFabricacao,
		Cor:             cor,
		DIDProprietario: didProprietario,
		VCCRLVID:        vcCRLVID,
		Situacao:        REGULAR,
		PedidoAbertoID:  "",
		CriadoEm:        agora,
		AtualizadoEm:    agora,
	}

	return salvarVeiculo(ctx, &veiculo)
}

// Funcao para buscar um veiculo pela placa
func (s *SmartContract) GetVeiculo(
	ctx contractapi.TransactionContextInterface,
	placa string,
) (*Veiculo, error) {
	return lerVeiculo(ctx, placa)
}

// Lista todos os veiculos (chaves VEICULO:*), para o front
func (s *SmartContract) ListarVeiculos(
	ctx contractapi.TransactionContextInterface,
) ([]*Veiculo, error) {
	// ';' e o caractere seguinte a ':', entao o intervalo pega so VEICULO:*
	iter, err := ctx.GetStub().GetStateByRange("VEICULO:", "VEICULO;")
	if err != nil {
		return nil, fmt.Errorf("erro ao ler o ledger: %v", err)
	}
	defer iter.Close()

	veiculos := []*Veiculo{}
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, fmt.Errorf("erro ao ler o ledger: %v", err)
		}
		var v Veiculo
		if err := json.Unmarshal(kv.Value, &v); err != nil {
			return nil, fmt.Errorf("erro ao desserializar veiculo %s: %v", kv.Key, err)
		}
		veiculos = append(veiculos, &v)
	}
	return veiculos, nil
}

// Tranca o veiculo para um pedido de transferencia para evitar vender duas vezes,
// confere o dono e a situacao e devolve a CRLV vigente.
func (s *SmartContract) ReservarParaTransferencia(
	ctx contractapi.TransactionContextInterface,
	placa string,
	pedidoID string,
	didVendedor string,
) (string, error) {
	// Validacoes iniciais
	if err := processo.ExigirDetran(ctx); err != nil {
		return "", err
	}

	if pedidoID == "" || didVendedor == "" {
		return "", fmt.Errorf("pedidoID e didVendedor não podem ser vazios")
	}

	// Busca o veiculo e confere se o dono bate com o vendedor
	veiculo, err := lerVeiculo(ctx, placa)
	if err != nil {
		return "", err
	}

	if !strings.EqualFold(veiculo.DIDProprietario, didVendedor) {
		return "", fmt.Errorf("PROPRIETARIO_DIVERGENTE: %s não é o dono atual do veiculo %s", didVendedor, placa)
	}

	// confere se o veiculo esta livre para transferencia e tranca
	if veiculo.Situacao != REGULAR {
		return "", fmt.Errorf("VEICULO_RESERVADO: veiculo %s já está reservado pelo pedido %s", placa, veiculo.PedidoAbertoID)
	}

	veiculo.Situacao = EM_TRANSFERENCIA
	veiculo.PedidoAbertoID = pedidoID
	if err := atualizarVeiculo(ctx, veiculo); err != nil {
		return "", err
	}
	return veiculo.VCCRLVID, nil
}

// Conclui a transferencia do pedido que reservou o veiculo: grava o novo dono e a
// nova CRLV vigente e libera o veiculo.
func (s *SmartContract) TransferirPropriedade(
	ctx contractapi.TransactionContextInterface,
	placa string,
	pedidoID string,
	didNovoProprietario string,
	vcCRLVIDNova string,
) error {
	// Validacoes iniciais
	if err := processo.ExigirDetran(ctx); err != nil {
		return err
	}

	if pedidoID == "" || didNovoProprietario == "" || vcCRLVIDNova == "" {
		return fmt.Errorf("pedidoID, didNovoProprietario e vcCRLVIDNova não podem ser vazios")
	}

	veiculo, err := lerVeiculo(ctx, placa)
	if err != nil {
		return err
	}

	// so o pedido que reservou o veiculo pode concluir
	if veiculo.Situacao != EM_TRANSFERENCIA {
		return fmt.Errorf("VEICULO_NAO_RESERVADO: veiculo %s não está em transferência", placa)
	}
	if veiculo.PedidoAbertoID != pedidoID {
		return fmt.Errorf("PEDIDO_DIVERGENTE: veiculo %s está reservado pelo pedido %s, não por %s", placa, veiculo.PedidoAbertoID, pedidoID)
	}

	// a CRLV anterior foi revogada na emissao, entao a nova tem que ser outra
	if veiculo.VCCRLVID == vcCRLVIDNova {
		return fmt.Errorf("CRLV_INALTERADA: a nova CRLV do veiculo %s é igual à anterior", placa)
	}

	veiculo.DIDProprietario = didNovoProprietario
	veiculo.VCCRLVID = vcCRLVIDNova
	veiculo.Situacao = REGULAR
	veiculo.PedidoAbertoID = ""
	return atualizarVeiculo(ctx, veiculo)
}

// ============== Funcoes Auxiliares ==============

// monta a chave do veiculo no world state; o prefixo evita colisao com outros registros
func chaveVeiculo(
	placa string,
) string {
	return "VEICULO:" + placa
}

// le o veiculo do ledger e desserializa, sem exigir que esteja reservado
func lerVeiculo(
	ctx contractapi.TransactionContextInterface,
	placa string,
) (*Veiculo, error) {
	if placa == "" {
		return nil, fmt.Errorf("placa não pode ser vazia")
	}

	veiculoJSON, err := ctx.GetStub().GetState(chaveVeiculo(placa))
	if err != nil {
		return nil, fmt.Errorf("erro ao ler veiculo do ledger: %v", err)
	}
	if veiculoJSON == nil {
		return nil, fmt.Errorf("VEICULO_NAO_ENCONTRADO: veiculo com placa %s não encontrado", placa)
	}

	var veiculo Veiculo
	if err := json.Unmarshal(veiculoJSON, &veiculo); err != nil {
		return nil, fmt.Errorf("erro ao desserializar veiculo: %v", err)
	}
	return &veiculo, nil
}

// atualiza a data de alteracao e grava
func atualizarVeiculo(
	ctx contractapi.TransactionContextInterface,
	veiculo *Veiculo,
) error {
	agora, err := processo.DataTransacao(ctx)
	if err != nil {
		return err
	}
	veiculo.AtualizadoEm = agora
	return salvarVeiculo(ctx, veiculo)
}

func salvarVeiculo(
	ctx contractapi.TransactionContextInterface,
	veiculo *Veiculo,
) error {
	veiculoJSON, err := json.Marshal(veiculo)
	if err != nil {
		return fmt.Errorf("erro ao serializar veiculo: %v", err)
	}
	if err := ctx.GetStub().PutState(chaveVeiculo(veiculo.Placa), veiculoJSON); err != nil {
		return fmt.Errorf("erro ao salvar veiculo no ledger: %v", err)
	}
	return nil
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
