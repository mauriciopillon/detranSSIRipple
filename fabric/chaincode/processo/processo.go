// Package processo: tipos e funcoes comuns aos chaincodes do Detran. Nao e
// chaincode: e compilado dentro de cada um (cc_veiculo, cc_transferencia).
package processo

type Estado string

const (
	AGUARDANDO_IDENTIDADE Estado = "AGUARDANDO_IDENTIDADE"
	AGUARDANDO_PAGAMENTO  Estado = "AGUARDANDO_PAGAMENTO" // fim da AuthN/Z: pronto para pagar
)

// CredDef usada nas provas, com o hash informado pelo servico do Detran
// (keccak256 do id, a chave no CredentialDefinitionRegistry); o ack do Indy
// tem de devolver o mesmo hash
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
	CredDefs     []RefCredDef `json:"credDefs"` // comparadas com os hashes do ack do Indy

	// condicoes da venda
	// termina devolvendo esses dados ao comprador na solicitacao de pagamento
	ValorVeiculo       string `json:"valorVeiculo"`       // inteiro em unidades minimas (sem float)
	ContaXRPLOrigem    string `json:"contaXRPLOrigem"`    // recebe o valor do veiculo
	ContaXRPLComprador string `json:"contaXRPLComprador"` // conta que vai pagar
	PrazoPagamento     string `json:"prazoPagamento"`     // definido ao entrar em AGUARDANDO_PAGAMENTO

	// sequencia do pacote ConsultaPartes
	SeqConsulta uint64 `json:"seqConsulta"`

	CriadoEm     string `json:"criadoEm"`
	AtualizadoEm string `json:"atualizadoEm"`
}

// parametros do processo, gravados pelo Detran (chave CONFIG)
type Config struct {
	PortaIBC          string `json:"portaIBC"`          // porta do cc_ibc das mensagens com o Indy (ex.: "detran")
	CanalIndy         string `json:"canalIndy"`         // channel do path Fabric <-> Indy
	DIDDetran         string `json:"didDetran"`         // emissor das credenciais (conferido pelo DetranVerifier)
	ContaXRPLDetran   string `json:"contaXRPLDetran"`   // recebe a taxa (informada na solicitacao de pagamento)
	TaxaDetran        string `json:"taxaDetran"`        // inteiro em unidades minimas
	TimeoutPacoteSeg  uint64 `json:"timeoutPacoteSeg"`  // prazo dos pacotes IBC
	PrazoPagamentoSeg int64  `json:"prazoPagamentoSeg"` // prazo para o comprador pagar
}
