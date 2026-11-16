/*
Formato do pagamento enviado para a XRPLEVM pela porta fabric-events.

O Fabric confere a estrutura da VP, mas nao verifica a assinatura Ethereum,
saldo ou nonce. A transacao ja assinada segue intacta; a XRPLEVM executa e
devolve o resultado no ack. O texto no data nao e comparado ao id_pedido aqui.
*/
package ibcadapter

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"
)

const (
	PortaPagamento     = "fabric-events"
	VersaoPagamento    = "fabric-events-1"
	ChainPagamento     = "fabric_detran"
	MaxPacotePagamento = 12288
)

// VPPagamento e o envelope usado pelo create_vp.py. A autorizacao financeira
// esta na assinatura da raw_transaction, nao na identidade Fabric que envia.
type VPPagamento struct {
	Contexto  []string `json:"@context"`
	Tipo      []string `json:"type"`
	Pagamento struct {
		IDPedido  string `json:"id_pedido"`
		Transacao string `json:"raw_transaction"`
	} `json:"payment"`
}

// PacotePagamento preserva o protocolo v3 entendido pelo x/fabricevents.
type PacotePagamento struct {
	Versao   uint32          `json:"version"`
	Origem   string          `json:"source_chain_id"`
	Acao     string          `json:"action"`
	IDPedido string          `json:"id_pedido"`
	VP       json.RawMessage `json:"vp"`
}

// ResultadoPagamento e o resultado EVM dentro de um ack IBC de sucesso.
// rejected nao consome nonce; reverted consome gas/nonce, sem pagar o receiver.
type ResultadoPagamento struct {
	IDPedido string `json:"id_pedido"`
	Status   string `json:"status"`
	Hash     string `json:"hash,omitempty"`
	Motivo   string `json:"reason,omitempty"`
	GasUsado uint64 `json:"gas_used,omitempty"`
}

// IDPagamentoValido exige o hash bytes32 nao nulo e em hexadecimal minusculo.
func IDPagamentoValido(id string) bool {
	bz, err := hex.DecodeString(strings.TrimPrefix(id, "0x"))
	return err == nil && strings.HasPrefix(id, "0x") && len(id) == 66 && id == strings.ToLower(id) && !bytes.Equal(bz, make([]byte, 32))
}

// DecodificarVPPagamento rejeita campos desconhecidos, duplicados e JSON extra.
// Devolve tambem os bytes assinados para identificar reenvios da mesma transacao.
func DecodificarVPPagamento(raw []byte) (VPPagamento, []byte, error) {
	var vp VPPagamento
	if err := decodificarJSONPagamento(raw, &vp, 10000); err != nil {
		return vp, nil, err
	}
	if len(vp.Contexto) != 1 || vp.Contexto[0] != "https://www.w3.org/ns/credentials/v2" || len(vp.Tipo) != 1 || vp.Tipo[0] != "VerifiablePresentation" || !IDPagamentoValido(vp.Pagamento.IDPedido) {
		return vp, nil, fmt.Errorf("pagamento: contexto, tipo ou id_pedido invalido na VP")
	}
	tx := vp.Pagamento.Transacao
	bz, err := hex.DecodeString(strings.TrimPrefix(tx, "0x"))
	if err != nil || !strings.HasPrefix(tx, "0x") || len(bz) == 0 || len(bz) > 4096 {
		return vp, nil, fmt.Errorf("pagamento: raw_transaction deve conter de 1 a 4096 bytes hexadecimais com prefixo 0x")
	}
	return vp, bz, nil
}

// CodificarPacotePagamento monta o pacote sem transformar a transacao assinada.
func CodificarPacotePagamento(vp VPPagamento) ([]byte, error) {
	raw, err := json.Marshal(vp)
	if err != nil {
		return nil, err
	}
	if _, _, err := DecodificarVPPagamento(raw); err != nil {
		return nil, err
	}
	bz, err := json.Marshal(PacotePagamento{Versao: 3, Origem: ChainPagamento, Acao: "executeTransaction", IDPedido: vp.Pagamento.IDPedido, VP: raw})
	if err != nil {
		return nil, err
	}
	if len(bz) > MaxPacotePagamento {
		return nil, fmt.Errorf("pagamento: pacote excede %d bytes", MaxPacotePagamento)
	}
	return bz, nil
}

// DecodificarAckPagamento separa erro IBC de resultado da execucao EVM.
// Um ack IBC de sucesso pode conter status rejected ou reverted.
func DecodificarAckPagamento(raw []byte, id string) (*ResultadoPagamento, string, error) {
	var ack struct {
		Resultado []byte `json:"result"`
		Erro      string `json:"error"`
	}
	if err := decodificarJSONPagamento(raw, &ack, 8192); err != nil {
		return nil, "", err
	}
	if (len(ack.Resultado) == 0) == (ack.Erro == "") {
		return nil, "", fmt.Errorf("pagamento: ack deve conter result ou error, nao ambos")
	}
	if ack.Erro != "" {
		return nil, ack.Erro, nil
	}
	var res ResultadoPagamento
	if err := decodificarJSONPagamento(ack.Resultado, &res, 4096); err != nil {
		return nil, "", err
	}
	if !IDPagamentoValido(id) || res.IDPedido != id {
		return nil, "", fmt.Errorf("pagamento: ack pertence a outro id_pedido")
	}
	switch res.Status {
	case "success", "reverted":
		if !IDPagamentoValido(res.Hash) {
			return nil, "", fmt.Errorf("pagamento: resultado executado sem hash EVM valido")
		}
	case "rejected":
		if res.GasUsado != 0 || (res.Hash != "" && !IDPagamentoValido(res.Hash)) {
			return nil, "", fmt.Errorf("pagamento: resultado rejected invalido")
		}
	default:
		return nil, "", fmt.Errorf("pagamento: status EVM desconhecido")
	}
	return &res, "", nil
}

func decodificarJSONPagamento(raw []byte, destino any, limite int) error {
	if len(raw) == 0 || len(raw) > limite || !utf8.Valid(raw) {
		return fmt.Errorf("pagamento: tamanho ou UTF-8 do JSON invalido")
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if err := conferirChavesPagamento(d, 0); err != nil {
		return err
	}
	if _, err := d.Token(); err != io.EOF {
		return fmt.Errorf("pagamento: JSON com dados adicionais")
	}
	d = json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if err := d.Decode(destino); err != nil {
		return fmt.Errorf("pagamento: estrutura JSON invalida")
	}
	return nil
}

// conferirChavesPagamento evita interpretacoes distintas de uma VP ambigua.
func conferirChavesPagamento(d *json.Decoder, nivel int) error {
	if nivel > 12 {
		return fmt.Errorf("pagamento: JSON muito aninhado")
	}
	token, err := d.Token()
	if err != nil {
		return fmt.Errorf("pagamento: JSON invalido")
	}
	delim, composto := token.(json.Delim)
	if !composto {
		return nil
	}
	switch delim {
	case '{':
		vistas := map[string]bool{}
		for d.More() {
			token, err := d.Token()
			if err != nil {
				return fmt.Errorf("pagamento: JSON invalido")
			}
			chave, ok := token.(string)
			if !ok || vistas[strings.ToLower(chave)] {
				return fmt.Errorf("pagamento: campo JSON duplicado")
			}
			vistas[strings.ToLower(chave)] = true
			if err := conferirChavesPagamento(d, nivel+1); err != nil {
				return err
			}
		}
	case '[':
		for d.More() {
			if err := conferirChavesPagamento(d, nivel+1); err != nil {
				return err
			}
		}
	default:
		return fmt.Errorf("pagamento: JSON invalido")
	}
	_, err = d.Token()
	return err
}
