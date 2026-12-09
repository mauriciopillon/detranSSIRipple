// Package processo: tipos e funcoes comuns aos chaincodes do Detran.
package processo

type Estado string

const (
	AGUARDANDO_PAGAMENTO Estado = "AGUARDANDO_PAGAMENTO"
	AGUARDANDO_CRLV      Estado = "AGUARDANDO_CRLV" // pago; emissao da nova CRLV pedida por IBC
	CONCLUIDO            Estado = "CONCLUIDO"       // propriedade transferida
)

// formatos de prova aceitos no pedido
const FORMATO_ANONCREDS = "ANONCREDS"

// CredDef usada nas provas, com o hash informado pelo servico do Detran
// (keccak256 do id, a chave no CredentialDefinitionRegistry da indy_besu)
type RefCredDef struct {
	ID   string `json:"id"`
	Hash string `json:"hash"`
}

// campos comuns a todo pedido
type PedidoBase struct {
	ID     string `json:"id"`
	Estado Estado `json:"estado"`

	// partes e provas (AuthN/Z)
	DIDOrigem    string       `json:"didOrigem"`
	DIDComprador string       `json:"didComprador"`
	Formato      string       `json:"formato"`  // ANONCREDS
	CredDefs     []RefCredDef `json:"credDefs"` // CredDefs das provas aceitas

	// condicoes da venda
	// termina devolvendo esses dados ao comprador na solicitacao de pagamento
	ValorVeiculo       string `json:"valorVeiculo"`       // inteiro em unidades minimas
	ContaXRPLOrigem    string `json:"contaXRPLOrigem"`    // recebe o valor do veiculo
	ContaXRPLComprador string `json:"contaXRPLComprador"` // conta que vai pagar
	PrazoPagamento     string `json:"prazoPagamento"`     // definido ao entrar em AGUARDANDO_PAGAMENTO

	CriadoEm     string `json:"criadoEm"`
	AtualizadoEm string `json:"atualizadoEm"`
}

// parametros do processo, gravados pelo Detran (chave CONFIG)
type Config struct {
	DIDDetran         string `json:"didDetran"`         // emissor das credenciais
	ContaXRPLDetran   string `json:"contaXRPLDetran"`   // recebe a taxa (informada na solicitacao de pagamento)
	TaxaDetran        string `json:"taxaDetran"`        // inteiro em unidades minimas
	PrazoPagamentoSeg int64  `json:"prazoPagamentoSeg"` // prazo para o comprador pagar
	ChaveServico      string `json:"chaveServico"`      // chave publica Ed25519 (hex) dos atestados do servico de credenciais

	// emissao da nova CRLV pelo DetranEmissor na indy_besu
	CredDefCRLV      string `json:"credDefCRLV"`      // CredDef da CRLV do Detran: a do vendedor e a da nova
	PortaEmissao     string `json:"portaEmissao"`     // porta do cc_ibc para o DetranEmissor
	CanalEmissao     string `json:"canalEmissao"`     // channel do path da emissao; vazio ate o handshake
	TimeoutPacoteSeg uint64 `json:"timeoutPacoteSeg"` // prazo dos pacotes IBC

	// pagamento na XRPLEVM pelo modulo fabric-events
	PortaPagamento      string `json:"portaPagamento"`      // porta do cc_ibc para a XRPLEVM (fabric-events)
	CanalPagamento      string `json:"canalPagamento"`      // channel do path do pagamento; vazio ate o handshake
	TimeoutPagamentoSeg uint64 `json:"timeoutPagamentoSeg"` // prazo do pacote do pagamento
	ChainIDPagamento    uint64 `json:"chainIdPagamento"`    // chainId EVM da XRPLEVM exigido na transacao assinada
}
