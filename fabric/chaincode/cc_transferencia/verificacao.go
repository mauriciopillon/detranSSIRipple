package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"processo"
)

// Verificacao das provas AnonCreds pelo servico de credenciais do Detran

const TIMEOUT_SERVICO = 10 * time.Second

var clienteHTTP = &http.Client{Timeout: TIMEOUT_SERVICO}

// prova de uma parte, como a carteira entrega: id do pedido de prova emitido
// pelo servico, a prova e o nonce assinado com a chave do DID
type ProvaParte struct {
	Pedido     string          `json:"pedido"`
	Prova      json.RawMessage `json:"prova"`
	Assinatura string          `json:"assinatura"`
}

// resposta do servico
type Veredito struct {
	Valida bool   `json:"valida"`
	Motivo string `json:"motivo"`
	// recusa so porque o registro de revogacao mudou depois da prova; o cliente
	// refaz a prova com o estado novo
	Desatualizada bool                         `json:"desatualizada"`
	Revelados     map[string]map[string]string `json:"revelados"`
	Titular       string                       `json:"titular"`
	CredDefs      []CredDefVerificada          `json:"credDefs"`
}

type CredDefVerificada struct {
	ID      string `json:"id"`
	Hash    string `json:"hash"`
	Emissor string `json:"emissor"`
}

// envia a prova ao servico e confere o veredito: aceita, com titular e so com
// CredDefs emitidas pelo DID do Detran
func verificarParte(
	cfg *processo.Config,
	papel string,
	provaJSON string,
) (*Veredito, error) {
	var prova ProvaParte

	if err := json.Unmarshal([]byte(provaJSON), &prova); err != nil {
		return nil, fmt.Errorf("PROVA_INVALIDA: prova do %s não é JSON: %v", papel, err)
	}

	if prova.Pedido == "" || prova.Assinatura == "" || len(prova.Prova) == 0 {
		return nil, fmt.Errorf("PROVA_INVALIDA: prova do %s sem pedido, prova ou assinatura", papel)
	}
	corpo, err := json.Marshal(prova)

	if err != nil {
		return nil, fmt.Errorf("erro ao serializar a prova do %s: %v", papel, err)
	}

	resp, err := clienteHTTP.Post(strings.TrimSuffix(cfg.URLServico, "/")+"/verificar", "application/json", bytes.NewReader(corpo))

	if err != nil {
		return nil, fmt.Errorf("SERVICO_INDISPONIVEL: %v", err)
	}

	defer resp.Body.Close()
	dados, err := io.ReadAll(resp.Body)

	if err != nil {
		return nil, fmt.Errorf("SERVICO_INDISPONIVEL: resposta ilegível: %v", err)
	}

	if resp.StatusCode != http.StatusOK {
		var falha struct {
			Erro string `json:"erro"`
		}
		_ = json.Unmarshal(dados, &falha)
		// 503: a indy_besu falhou nas tentativas do servico; a prova nao foi julgada
		if resp.StatusCode == http.StatusServiceUnavailable {
			return nil, fmt.Errorf("SERVICO_INDISPONIVEL: %s: %s", papel, falha.Erro)
		}
		return nil, fmt.Errorf("VERIFICACAO_FALHOU: %s (%d): %s", papel, resp.StatusCode, falha.Erro)
	}

	var v Veredito
	if err := json.Unmarshal(dados, &v); err != nil {
		return nil, fmt.Errorf("VERIFICACAO_FALHOU: veredito do %s ilegível: %v", papel, err)
	}
	if !v.Valida && v.Desatualizada {
		return nil, fmt.Errorf("PROVA_DESATUALIZADA: %s: %s", papel, v.Motivo)
	}
	if !v.Valida {
		return nil, fmt.Errorf("PROVA_RECUSADA: %s: %s", papel, v.Motivo)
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
