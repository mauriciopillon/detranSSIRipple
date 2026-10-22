package processo

import (
	"fmt"
	"math/big"
	"slices"
	"time"

	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
)

// MSP da organizacao do Detran (project_config/detran_BFT.yaml)
const MSP_DETRAN = "DetranMSP"

// fuso usado nas datas gravadas no ledger
var fusoBRT = time.FixedZone("BRT", -3*60*60)

// ExigirDetran recusa a chamada se quem assinou a transacao nao for o Detran:
// identidade com o atributo papel=detran ou admin da DetranMSP.
func ExigirDetran(
	ctx contractapi.TransactionContextInterface,
) error {
	id := ctx.GetClientIdentity()

	if valor, ok, err := id.GetAttributeValue("papel"); err == nil && ok && valor == "detran" {
		return nil
	}

	msp, err := id.GetMSPID()
	if err != nil {
		return fmt.Errorf("NAO_AUTORIZADO: erro ao ler o MSP de quem chamou: %v", err)
	}
	cert, err := id.GetX509Certificate()
	if err != nil {
		return fmt.Errorf("NAO_AUTORIZADO: erro ao ler o certificado de quem chamou: %v", err)
	}
	if msp == MSP_DETRAN && slices.Contains(cert.Subject.OrganizationalUnit, "admin") {
		return nil
	}
	return fmt.Errorf("NAO_AUTORIZADO: exige o atributo papel=detran ou um admin da %s", MSP_DETRAN)
}

// TempoTransacao devolve o timestamp
func TempoTransacao(
	ctx contractapi.TransactionContextInterface,
) (time.Time, error) {
	ts, err := ctx.GetStub().GetTxTimestamp()
	if err != nil {
		return time.Time{}, fmt.Errorf("erro ao ler o timestamp da transacao: %v", err)
	}
	return ts.AsTime(), nil
}

// DataTransacao devolve o timestamp da transacao em RFC3339 no fuso de Brasilia
func DataTransacao(
	ctx contractapi.TransactionContextInterface,
) (string, error) {
	t, err := TempoTransacao(ctx)
	if err != nil {
		return "", err
	}
	return FormatarData(t), nil
}

func FormatarData(t time.Time) string {
	return t.In(fusoBRT).Format(time.RFC3339)
}

// ValorPositivo confere que o valor e um inteiro maior que zero
func ValorPositivo(valor string) error {
	n, ok := new(big.Int).SetString(valor, 10)
	if !ok || n.Sign() <= 0 {
		return fmt.Errorf("valor %q deve ser um inteiro maior que zero", valor)
	}
	return nil
}
