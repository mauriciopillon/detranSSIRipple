package main

import (
	"crypto/ed25519"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"time"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"

	"processo"
)

// Verificacao das provas AnonCreds pelo atestado do servico de credenciais do
// Detran. O cliente pede a verificacao ao servico (POST /verificar) antes de
// enviar a transacao e entrega o veredito assinado (atestado). Aqui so se
// confere a assinatura Ed25519 com a chave publica da Config, sem chamar o
// servico: a simulacao segura o commitRWLock do ledger, e uma chamada HTTP
// dentro dela atrasa o commit dos blocos.

// rotulo da assinatura; o servico assina "VERSAO_ATESTADO\n" + dados
const VERSAO_ATESTADO = "detran-veredito-v1"

// validade maxima de um atestado (o servico emite com 120 s)
const VALIDADE_ATESTADO_SEG = 120

// tolerancia para o relogio do servico adiantado em relacao ao da transacao
const TOLERANCIA_RELOGIO_SEG = 30

// prefixo das chaves dos nonces ja usados (pedido de prova de uso unico)
const PREFIXO_NONCE = "NONCE_USADO"

// atestado como o servico entrega: dados e o texto JSON exato que foi
// assinado (nao reserializar), assinatura em hex
type Atestado struct {
	Dados      string `json:"dados"`
	Assinatura string `json:"assinatura"`
}

// conteudo assinado pelo servico; papel e placa vem do pedido guardado no
// servico, nao do cliente
type Veredito struct {
	Versao        string                       `json:"versao"`
	Papel         string                       `json:"papel"`
	Placa         string                       `json:"placa"`
	Nonce         string                       `json:"nonce"`
	Titular       string                       `json:"titular"`
	Revelados     map[string]map[string]string `json:"revelados"`
	CredDefs      []CredDefVerificada          `json:"credDefs"`
	HashDocumento string                       `json:"hashDocumento"`
	EmitidoEm     int64                        `json:"emitidoEm"`
	ExpiraEm      int64                        `json:"expiraEm"`
}

type CredDefVerificada struct {
	ID      string `json:"id"`
	Hash    string `json:"hash"`
	Emissor string `json:"emissor"`
}

// chave publica Ed25519 do servico em hex (32 bytes)
func chaveServico(texto string) (ed25519.PublicKey, error) {
	chave, err := hex.DecodeString(texto)
	if err != nil || len(chave) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("chaveServico deve ser a chave publica Ed25519 do servico em hex (32 bytes): %q", texto)
	}
	return ed25519.PublicKey(chave), nil
}

func chaveNonce(
	ctx contractapi.TransactionContextInterface,
	nonce string,
) (string, error) {
	return ctx.GetStub().CreateCompositeKey(PREFIXO_NONCE, []string{nonce})
}

// confere o atestado de uma parte: assinatura do servico, versao, papel e placa
// da chamada, nonce ainda nao usado, validade pelo timestamp da transacao, e o
// veredito com titular e so CredDefs emitidas pelo DID do Detran
func verificarParte(
	ctx contractapi.TransactionContextInterface,
	cfg *processo.Config,
	papel string,
	placa string,
	atestadoJSON string,
	agora time.Time,
) (*Veredito, error) {
	var a Atestado

	if err := json.Unmarshal([]byte(atestadoJSON), &a); err != nil {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: atestado do %s não é JSON: %v", papel, err)
	}

	if a.Dados == "" || a.Assinatura == "" {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: atestado do %s sem dados ou assinatura", papel)
	}

	chave, err := chaveServico(cfg.ChaveServico)
	if err != nil {
		return nil, err
	}

	assinatura, err := hex.DecodeString(a.Assinatura)
	mensagem := []byte(VERSAO_ATESTADO + "\n" + a.Dados)
	if err != nil || !ed25519.Verify(chave, mensagem, assinatura) {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: assinatura do atestado do %s não confere com a chave do serviço", papel)
	}

	var v Veredito
	if err := json.Unmarshal([]byte(a.Dados), &v); err != nil {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: dados do atestado do %s ilegíveis: %v", papel, err)
	}

	if v.Versao != VERSAO_ATESTADO {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: versão %q do atestado do %s (esperada %s)", v.Versao, papel, VERSAO_ATESTADO)
	}

	if v.Papel != papel {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: atestado de %q usado como %s", v.Papel, papel)
	}

	if v.Placa != placa {
		return nil, fmt.Errorf("PLACA_DIVERGENTE: o atestado do %s é da placa %q, não de %s", papel, v.Placa, placa)
	}

	if v.Nonce == "" {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: atestado do %s sem nonce", papel)
	}

	chaveN, err := chaveNonce(ctx, v.Nonce)
	if err != nil {
		return nil, fmt.Errorf("erro ao montar a chave do nonce: %v", err)
	}

	if usado, err := ctx.GetStub().GetState(chaveN); err != nil {
		return nil, fmt.Errorf("erro ao ler o ledger: %v", err)
	} else if usado != nil {
		return nil, fmt.Errorf("PROVA_REUTILIZADA: o pedido de prova do %s já foi usado em %s", papel, string(usado))
	}

	t := agora.Unix()
	if v.ExpiraEm <= v.EmitidoEm || v.ExpiraEm-v.EmitidoEm > VALIDADE_ATESTADO_SEG || v.EmitidoEm > t+TOLERANCIA_RELOGIO_SEG {
		return nil, fmt.Errorf("ATESTADO_INVALIDO: validade do atestado do %s fora do permitido (%d a %d)", papel, v.EmitidoEm, v.ExpiraEm)
	}

	if t > v.ExpiraEm {
		return nil, fmt.Errorf("ATESTADO_EXPIRADO: atestado do %s expirou em %d (transação em %d)", papel, v.ExpiraEm, t)
	}

	if v.Titular == "" || len(v.CredDefs) == 0 {
		return nil, fmt.Errorf("PROVA_RECUSADA: %s: veredito sem titular ou sem CredDefs", papel)
	}

	for _, c := range v.CredDefs {
		if c.Emissor != cfg.DIDDetran {
			return nil, fmt.Errorf("EMISSOR_DIVERGENTE: %s: CredDef %s emitida por %s, não pelo Detran (%s)", papel, c.ID, c.Emissor, cfg.DIDDetran)
		}
	}
	return &v, nil
}

// marca o nonce do atestado como usado pelo pedido de transferencia
func marcarNonce(
	ctx contractapi.TransactionContextInterface,
	v *Veredito,
	pedidoID string,
) error {
	chave, err := chaveNonce(ctx, v.Nonce)
	if err != nil {
		return fmt.Errorf("erro ao montar a chave do nonce: %v", err)
	}
	return ctx.GetStub().PutState(chave, []byte(pedidoID))
}

// valor do atributo revelado na prova (em qualquer credencial)
func revelado(
	v *Veredito,
	atributo string,
) string {
	for _, item := range v.Revelados {
		if valor, ok := item[atributo]; ok {
			return valor
		}
	}
	return ""
}
