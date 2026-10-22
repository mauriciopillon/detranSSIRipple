// Package processo: tipos e funcoes comuns aos chaincodes do Detran. Nao e
// chaincode: e compilado dentro de cada um (cc_veiculo, cc_transferencia).
// Contem so o necessario para a etapa AuthN/Z; pagamento e execucao do contrato
// entram quando essas etapas forem implementadas.
package processo

type Estado string

const (
	AGUARDANDO_IDENTIDADE Estado = "AGUARDANDO_IDENTIDADE"
	AGUARDANDO_PAGAMENTO  Estado = "AGUARDANDO_PAGAMENTO" // fim da AuthN/Z: pronto para pagar
)

// papeis das credenciais apresentadas na transferencia
const (
	CNH_VENDEDOR  = "CNH_VENDEDOR"
	CNH_COMPRADOR = "CNH_COMPRADOR"
	CRLV_VIGENTE  = "CRLV_VIGENTE"
)

// referencia a uma VC ja verificada pelo servico do Detran fora da chain;
// o conteudo da credencial nunca vai para a chain
type RefVC struct {
	ID    string `json:"id"`
	Papel string `json:"papel"` // CNH_VENDEDOR | CNH_COMPRADOR | CRLV_VIGENTE
}

// campos comuns a todo pedido
type PedidoBase struct {
	ID     string `json:"id"`
	Estado Estado `json:"estado"`

	// partes e credenciais (AuthN/Z)
	DIDOrigem        string  `json:"didOrigem"`
	DIDComprador     string  `json:"didComprador"`
	HashDIDOrigem    string  `json:"hashDIDOrigem"`    // hash do documento do DID lido pelo servico (D15)
	HashDIDComprador string  `json:"hashDIDComprador"` // comparado com o hash devolvido no ack do Indy
	Credenciais      []RefVC `json:"credenciais"`

	// condicoes da venda (vem do consentimento do vendedor na VP da CRLV); a AuthN/Z
	// termina devolvendo esses dados ao comprador na solicitacao de pagamento
	ValorVeiculo       string `json:"valorVeiculo"`       // inteiro em unidades minimas (sem float)
	ContaXRPLOrigem    string `json:"contaXRPLOrigem"`    // recebe o valor do veiculo
	ContaXRPLComprador string `json:"contaXRPLComprador"` // conta que vai pagar
	PrazoPagamento     string `json:"prazoPagamento"`     // definido ao entrar em AGUARDANDO_PAGAMENTO

	// sequencia do pacote ConsultaPartes (identifica a resposta do Indy no cc_ibc)
	SeqConsulta uint64 `json:"seqConsulta"`

	CriadoEm     string `json:"criadoEm"`
	AtualizadoEm string `json:"atualizadoEm"`
}

// parametros do processo, gravados pelo Detran (chave CONFIG)
type Config struct {
	PortaIBC          string `json:"portaIBC"`          // porta do cc_ibc das mensagens com o Indy (ex.: "detran")
	CanalIndy         string `json:"canalIndy"`         // channel do path Fabric <-> Indy
	DIDDetran         string `json:"didDetran"`         // emissor esperado de todas as VCs
	ContaXRPLDetran   string `json:"contaXRPLDetran"`   // recebe a taxa (informada na solicitacao de pagamento)
	TaxaDetran        string `json:"taxaDetran"`        // inteiro em unidades minimas
	TimeoutPacoteSeg  uint64 `json:"timeoutPacoteSeg"`  // prazo dos pacotes IBC
	PrazoPagamentoSeg int64  `json:"prazoPagamentoSeg"` // prazo para o comprador pagar
}
