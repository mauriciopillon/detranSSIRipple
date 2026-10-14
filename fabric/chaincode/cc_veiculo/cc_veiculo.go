package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"time"

	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
)

type SmartContract struct {
	contractapi.Contract
}

type SituacaoVeiculo string

const (
	REGULAR          SituacaoVeiculo = "Regular"
	EM_TRANSFERENCIA SituacaoVeiculo = "Em Transferência"
	BLOQUEADO        SituacaoVeiculo = "Bloqueado"
)

type Veiculo struct {
	Placa         string `json:"placa"`
	Modelo        string `json:"modelo"`
	AnoFabricacao int    `json:"anoFabricacao"`
	Cor           string `json:"cor"`

	DIDProprietario string `json:"didProprietario"`

	Situacao       SituacaoVeiculo `json:"situacao"`
	MotivoBloqueio string          `json:"motivoBloqueio"`
	CriadoEm       string          `json:"criadoEm"`
	AtualizadoEm   string          `json:"atualizadoEm"`
}

type Titularidade struct {
	VeiculoID       string `json:"veiculoID"`
	DIDProprietario string `json:"didProprietario"`
}

// ============== Funcoes Principais ==============

// Funcao para criar um novo veiculo
func (s *SmartContract) CriarVeiculo(
	ctx contractapi.TransactionContextInterface,
	placa string,
	modelo string,
	anoFabricacao int,
	cor string,
	didProprietario string,
) error {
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
		// TODO: valida DID do proprietario via IBC ou consulta cross-chain
		return fmt.Errorf("didProprietario não pode ser vazio")
	}

	// ============== Valida se existe veiculo com a mesma placa ==============
	// sem essa checagem o PutState sobrescreveria o veiculo (e o dono) existente
	chave := chaveVeiculo(placa)
	existe, err := ctx.GetStub().GetState(chave)
	if err != nil {
		return fmt.Errorf("erro ao verificar existencia de veiculo: %v", err)
	}
	if existe != nil {
		return fmt.Errorf("veiculo com placa %s já existe", placa)
	}

	// ============= Cria o veiculo ==============
	// data da transacao (igual em todos os endossantes), nunca time.Now()
	agora, err := dataTransacao(ctx)
	if err != nil {
		return err
	}

	veiculo := Veiculo{
		Placa:           placa,
		Modelo:          modelo,
		AnoFabricacao:   anoFabricacao,
		Cor:             cor,
		DIDProprietario: didProprietario,
		Situacao:        REGULAR,
		MotivoBloqueio:  "",
		CriadoEm:        agora,
		AtualizadoEm:    agora,
	}

	veiculoJSON, err := json.Marshal(veiculo)
	if err != nil {
		return fmt.Errorf("erro ao serializar veiculo: %v", err)
	}

	err = ctx.GetStub().PutState(chave, veiculoJSON)
	if err != nil {
		return fmt.Errorf("erro ao salvar veiculo no ledger: %v", err)
	}

	return nil
}

// Funcao para buscar um veiculo pela placa
func (s *SmartContract) GetVeiculo(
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
		return nil, fmt.Errorf("veiculo com placa %s não encontrado", placa)
	}

	var veiculo Veiculo
	err = json.Unmarshal(veiculoJSON, &veiculo)
	if err != nil {
		return nil, fmt.Errorf("erro ao desserializar veiculo: %v", err)
	}

	return &veiculo, nil
}

// ============== Funcoes Auxiliares ==============

// monta a chave do veiculo no world state (VEICULO:<placa>); o prefixo evita
// colisao com outros registros do chaincode (titularidades, reservas)
func chaveVeiculo(placa string) string {
	return "VEICULO:" + placa
}

// retorna a data da transacao no formato RFC3339 (YYYY-MM-DDTHH:MM:SSZ)
func dataTransacao(
	ctx contractapi.TransactionContextInterface,
) (string, error) {
	ts, err := ctx.GetStub().GetTxTimestamp()
	if err != nil {
		return "", fmt.Errorf("erro ao ler o timestamp da transacao: %v", err)
	}
	loc := time.FixedZone("BRT", -3*60*60)
	return ts.AsTime().In(loc).Format(time.RFC3339), nil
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
