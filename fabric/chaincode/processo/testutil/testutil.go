// Package testutil: stub falso do Fabric para os testes unitarios dos chaincodes.
// So e importado pelos arquivos _test.go; nao entra no binario dos chaincodes.
package testutil

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/pem"
	"fmt"
	"math/big"
	"sort"
	"testing"
	"time"

	"github.com/hyperledger/fabric-chaincode-go/v2/pkg/cid"
	"github.com/hyperledger/fabric-chaincode-go/v2/shim"
	"github.com/hyperledger/fabric-contract-api-go/v2/contractapi"
	"github.com/hyperledger/fabric-protos-go-apiv2/ledger/queryresult"
	"github.com/hyperledger/fabric-protos-go-apiv2/msp"
	"github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"
)

// Stub implementa so o que os chaincodes usam; qualquer outro metodo do
// ChaincodeStubInterface gera panic (interface embutida nula).
type Stub struct {
	shim.ChaincodeStubInterface

	Estado  map[string][]byte
	TxID    string
	Tempo   time.Time
	Criador []byte
	Eventos map[string][]byte

	// C2C: recebe o nome do chaincode e os argumentos (args[0] = funcao)
	C2C func(chaincode string, args []string) *peer.Response
}

func NovoStub(criador []byte) *Stub {
	return &Stub{
		Estado:  map[string][]byte{},
		TxID:    "a1b2c3d4e5f60718293a4b5c6d7e8f90",
		Tempo:   time.Date(2026, 10, 14, 22, 0, 0, 0, time.UTC),
		Criador: criador,
		Eventos: map[string][]byte{},
	}
}

func (s *Stub) GetState(chave string) ([]byte, error) { return s.Estado[chave], nil }

func (s *Stub) PutState(chave string, valor []byte) error {
	if chave == "" {
		return fmt.Errorf("chave vazia")
	}
	s.Estado[chave] = valor
	return nil
}

func (s *Stub) DelState(chave string) error { delete(s.Estado, chave); return nil }

// chave composta no formato do shim: \x00 tipo \x00 atributo \x00 ...
func (s *Stub) CreateCompositeKey(tipo string, atributos []string) (string, error) {
	chave := "\x00" + tipo + "\x00"
	for _, a := range atributos {
		chave += a + "\x00"
	}
	return chave, nil
}

// GetStateByRange devolve as chaves de [inicio, fim) em ordem, como o peer
func (s *Stub) GetStateByRange(inicio, fim string) (shim.StateQueryIteratorInterface, error) {
	var chaves []string
	for k := range s.Estado {
		if k >= inicio && (fim == "" || k < fim) {
			chaves = append(chaves, k)
		}
	}
	sort.Strings(chaves)
	it := &iterador{}
	for _, k := range chaves {
		it.itens = append(it.itens, &queryresult.KV{Key: k, Value: s.Estado[k]})
	}
	return it, nil
}

// iterador sobre um resultado ja calculado do GetStateByRange
type iterador struct {
	itens []*queryresult.KV
	pos   int
}

func (it *iterador) HasNext() bool { return it.pos < len(it.itens) }

func (it *iterador) Next() (*queryresult.KV, error) {
	if !it.HasNext() {
		return nil, fmt.Errorf("iterador sem itens")
	}
	kv := it.itens[it.pos]
	it.pos++
	return kv, nil
}

func (it *iterador) Close() error { return nil }

func (s *Stub) GetTxID() string { return s.TxID }

func (s *Stub) GetTxTimestamp() (*timestamppb.Timestamp, error) { return timestamppb.New(s.Tempo), nil }

func (s *Stub) GetCreator() ([]byte, error) { return s.Criador, nil }

func (s *Stub) SetEvent(nome string, payload []byte) error { s.Eventos[nome] = payload; return nil }

func (s *Stub) InvokeChaincode(chaincode string, args [][]byte, canal string) *peer.Response {
	if s.C2C == nil {
		return &peer.Response{Status: 500, Message: "C2C nao configurado no teste"}
	}
	sargs := make([]string, len(args))
	for i, a := range args {
		sargs[i] = string(a)
	}
	return s.C2C(chaincode, sargs)
}

// Contexto monta o TransactionContext do contractapi com a identidade do stub
func Contexto(t *testing.T, stub *Stub) *contractapi.TransactionContext {
	t.Helper()
	id, err := cid.New(stub)
	if err != nil {
		t.Fatalf("erro ao montar a identidade: %v", err)
	}
	ctx := &contractapi.TransactionContext{}
	ctx.SetStub(stub)
	ctx.SetClientIdentity(id)
	return ctx
}

// Identidade gera um SerializedIdentity com certificado x509 de teste.
// ou: "admin", "client"...; atributos: viram a extensao de atributos do Fabric CA.
func Identidade(t *testing.T, mspID, ou string, atributos map[string]string) []byte {
	t.Helper()
	chave, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}

	modelo := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "teste", OrganizationalUnit: []string{ou}},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
	}
	if len(atributos) > 0 {
		valor := `{"attrs":{`
		primeiro := true
		for k, v := range atributos {
			if !primeiro {
				valor += ","
			}
			valor += fmt.Sprintf("%q:%q", k, v)
			primeiro = false
		}
		valor += "}}"
		// mesma extensao que o Fabric CA usa para os atributos (lida pelo pacote cid)
		modelo.ExtraExtensions = []pkix.Extension{{Id: asn1.ObjectIdentifier{1, 2, 3, 4, 5, 6, 7, 8, 1}, Value: []byte(valor)}}
	}

	der, err := x509.CreateCertificate(rand.Reader, modelo, modelo, &chave.PublicKey, chave)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})

	bz, err := proto.Marshal(&msp.SerializedIdentity{Mspid: mspID, IdBytes: certPEM})
	if err != nil {
		t.Fatal(err)
	}
	return bz
}

// respostas prontas para o C2C falso
func Ok(payload string) *peer.Response { return &peer.Response{Status: 200, Payload: []byte(payload)} }

func Erro(msg string) *peer.Response { return &peer.Response{Status: 500, Message: msg} }
