/*
Conexão do relayer com o Fabric, pelo serviço Gateway do peer

Há três jeitos de chamar o cc_ibc:
  - evaluate: só consulta; roda num peer e não grava nada;
  - endorse: Propose -> Endorse, sem Submit; devolve o endosso e não grava
    nada (provas de estado: ProveCommitment);
  - submit: transação completa (Propose -> Endorse -> Submit -> Commit).

O endorse e o submit fazem os passos um a um, em vez de usar o atalho
SubmitTransaction, porque precisam guardar o endosso: o
ProposalResponsePayload e as assinaturas dos peers viram a CommitmentProof que
o light client fabric-msp da outra chain verifica. O fabric-msp confere só o
endosso (política, chaincode e escrita K = V), nunca o commit; por isso as
provas de estado não precisam ir para o ledger. Gravá-las regravava as chaves
lidas (ex.: o ClientState, lido a cada ciclo do relayer) e derrubava as
transações dos chaincodes com MVCC_READ_CONFLICT.

O submit refaz o endosso e o envio quando a transacao e invalidada por
MVCC_READ_CONFLICT: toda transacao do cc_ibc le a sequencia do Fabric
(fabric-msp/sequence), que o AdvanceSequence de outro relayer pode gravar no
mesmo bloco. A transacao invalidada nao grava nada, entao refazer e o mesmo
que enviar pela primeira vez; sem isso o yui-relayer so tenta no ciclo
seguinte e as Msgs que vinham depois esperam um ciclo inteiro.
*/
package fabric

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"os"

	"github.com/hyperledger-labs/yui-relayer/log"
	"github.com/hyperledger/fabric-gateway/pkg/client"
	"github.com/hyperledger/fabric-gateway/pkg/identity"
	"github.com/hyperledger/fabric-protos-go-apiv2/common"
	"github.com/hyperledger/fabric-protos-go-apiv2/gateway"
	"github.com/hyperledger/fabric-protos-go-apiv2/ledger/rwset"
	"github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	"google.golang.org/protobuf/proto"
)

// gatewayConn guarda a conexão gRPC e o contrato cc_ibc do channel configurado.
type gatewayConn struct {
	conn     *grpc.ClientConn
	gw       *client.Gateway
	contract *client.Contract
}

// connectGateway abre a conexão com o peer: lê o certificado e a chave da
// identidade (cert_path e key_path), configura o TLS com a CA do peer e
// seleciona o channel e o chaincode.
func connectGateway(c ChainConfig) (*gatewayConn, error) {
	certPEM, err := os.ReadFile(c.CertPath)
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to read cert_path: %w", err)
	}
	cert, err := identity.CertificateFromPEM(certPEM)
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to parse cert_path: %w", err)
	}
	id, err := identity.NewX509Identity(c.MspId, cert)
	if err != nil {
		return nil, err
	}

	keyPEM, err := os.ReadFile(c.KeyPath)
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to read key_path: %w", err)
	}
	pk, err := identity.PrivateKeyFromPEM(keyPEM)
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to parse key_path: %w", err)
	}
	sign, err := identity.NewPrivateKeySign(pk)
	if err != nil {
		return nil, err
	}

	tlsConf := &tls.Config{}
	if c.TlsCaCertPath != "" {
		caPEM, err := os.ReadFile(c.TlsCaCertPath)
		if err != nil {
			return nil, fmt.Errorf("fabric: failed to read tls_ca_cert_path: %w", err)
		}
		pool := x509.NewCertPool()
		if !pool.AppendCertsFromPEM(caPEM) {
			return nil, fmt.Errorf("fabric: failed to parse tls_ca_cert_path as PEM")
		}
		tlsConf.RootCAs = pool
	}
	if c.GatewayHostOverride != "" {
		tlsConf.ServerName = c.GatewayHostOverride
	}

	conn, err := grpc.NewClient(c.GatewayEndpoint, grpc.WithTransportCredentials(credentials.NewTLS(tlsConf)))
	if err != nil {
		return nil, fmt.Errorf("fabric: failed to dial gateway endpoint %s: %w", c.GatewayEndpoint, err)
	}

	gw, err := client.Connect(id, client.WithSign(sign), client.WithClientConnection(conn))
	if err != nil {
		conn.Close()
		return nil, err
	}

	network := gw.GetNetwork(c.ChannelId)
	contract := network.GetContract(c.ChaincodeName)

	return &gatewayConn{conn: conn, gw: gw, contract: contract}, nil
}

// Close fecha o gateway e a conexão gRPC.
func (g *gatewayConn) Close() error {
	if err := g.gw.Close(); err != nil {
		return err
	}
	return g.conn.Close()
}

// evaluate consulta o cc_ibc (EvaluateTransaction): roda num peer, sem endosso
// e sem gravar nada.
func (g *gatewayConn) evaluate(name string, args ...string) ([]byte, error) {
	return g.contract.EvaluateTransaction(name, args...)
}

// endorsedResult é o resultado de uma transação enviada com sucesso, junto
// com os dados do endosso.
type endorsedResult struct {
	TxID     string
	Result   []byte
	Proposal []byte   // ProposalResponsePayload bytes
	Idents   [][]byte // identidade por endossante (Endorsement.Endorser)
	Sigs     [][]byte // assinatura por endossante (Endorsement.Signature)
	NsIndex  uint32   // índice do namespace do cc_ibc dentro do TxReadWriteSet
}

// endorse endossa a transação sem enviá-la ao orderer: nada é gravado.
// Devolve o retorno do chaincode e os dados do endosso.
func (g *gatewayConn) endorse(name string, args ...string) (*endorsedResult, error) {
	_, result, err := g.endorseTransaction(name, args...)
	return result, err
}

// tentativas de uma transacao invalidada por MVCC_READ_CONFLICT
const tentativasMVCC = 3

// submit envia uma transacao completa e espera o commit, com nova tentativa
// (endosso novo) em MVCC_READ_CONFLICT. Devolve o id da transacao, o retorno
// do chaincode e os dados do endosso.
func (g *gatewayConn) submit(name string, args ...string) (*endorsedResult, error) {
	for tentativa := 1; ; tentativa++ {
		result, codigo, err := g.submitUmaVez(name, args...)
		if err == nil || codigo != peer.TxValidationCode_MVCC_READ_CONFLICT || tentativa == tentativasMVCC {
			return result, err
		}
		log.GetLogger().WithModule("fabric.gateway").Warn(fmt.Sprintf(
			"fabric: %s invalidada por MVCC_READ_CONFLICT, nova tentativa (%d de %d)",
			name, tentativa+1, tentativasMVCC))
	}
}

// submitUmaVez endossa, envia e espera o commit de uma transacao. Antes do
// Submit guarda o endosso (extractCommitmentProof), para montar a prova
// depois. Se a transacao foi invalidada, devolve tambem o codigo de validacao.
func (g *gatewayConn) submitUmaVez(name string, args ...string) (*endorsedResult, peer.TxValidationCode, error) {
	transaction, result, err := g.endorseTransaction(name, args...)
	if err != nil {
		return nil, peer.TxValidationCode_VALID, err
	}

	commit, err := transaction.Submit()
	if err != nil {
		return nil, peer.TxValidationCode_VALID, fmt.Errorf("fabric: submit failed: %w", err)
	}

	status, err := commit.Status()
	if err != nil {
		return nil, peer.TxValidationCode_VALID, fmt.Errorf("fabric: commit status failed: %w", err)
	}
	if !status.Successful {
		return nil, status.Code, fmt.Errorf("fabric: transaction %s failed to commit, code %v", transaction.TransactionID(), status.Code)
	}
	return result, peer.TxValidationCode_VALID, nil
}

// endorseTransaction faz Propose -> Endorse e tira o endosso da transação
// (extractCommitmentProof).
func (g *gatewayConn) endorseTransaction(name string, args ...string) (*client.Transaction, *endorsedResult, error) {
	proposal, err := g.contract.NewProposal(name, client.WithArguments(args...))
	if err != nil {
		return nil, nil, err
	}

	transaction, err := proposal.Endorse()
	if err != nil {
		return nil, nil, fmt.Errorf("fabric: endorse failed: %w", err)
	}

	proof, err := extractCommitmentProof(transaction, g.contract.ChaincodeName())
	if err != nil {
		return nil, nil, fmt.Errorf("fabric: failed to extract endorsement from transaction: %w", err)
	}

	return transaction, &endorsedResult{
		TxID:     transaction.TransactionID(),
		Result:   transaction.Result(),
		Proposal: proof.proposalResponsePayload,
		Idents:   proof.identities,
		Sigs:     proof.signatures,
		NsIndex:  proof.nsIndex,
	}, nil
}

type rawEndorsement struct {
	proposalResponsePayload []byte
	identities              [][]byte
	signatures              [][]byte
	nsIndex                 uint32
}

// extractCommitmentProof abre a transação já endossada (PreparedTransaction ->
// Envelope -> Payload -> Transaction -> ChaincodeActionPayload) e tira dela o
// ProposalResponsePayload, as identidades e as assinaturas dos peers. O
// fabric-gateway não expõe isso publicamente, então o caminho é refeito aqui.
func extractCommitmentProof(transaction *client.Transaction, chaincodeName string) (*rawEndorsement, error) {
	// Transaction.Bytes() serializa um
	// gateway.PreparedTransaction{TransactionId, Envelope}, não um
	// common.Envelope direto - unmarshaling direto como Envelope produz
	// "invalid wire-format data" (campos incompatíveis). Confirmado
	// lendo fabric-protos-go-apiv2/gateway/gateway.pb.go.
	preparedBytes, err := transaction.Bytes()
	if err != nil {
		return nil, err
	}
	prepared := &gateway.PreparedTransaction{}
	if err := proto.Unmarshal(preparedBytes, prepared); err != nil {
		return nil, fmt.Errorf("failed to unmarshal prepared transaction: %w", err)
	}
	envelope := prepared.GetEnvelope()
	payload := &common.Payload{}
	if err := proto.Unmarshal(envelope.GetPayload(), payload); err != nil {
		return nil, fmt.Errorf("failed to unmarshal payload: %w", err)
	}
	tx := &peer.Transaction{}
	if err := proto.Unmarshal(payload.GetData(), tx); err != nil {
		return nil, fmt.Errorf("failed to unmarshal transaction: %w", err)
	}
	if len(tx.GetActions()) == 0 {
		return nil, fmt.Errorf("transaction has no actions")
	}
	actionPayload := &peer.ChaincodeActionPayload{}
	if err := proto.Unmarshal(tx.GetActions()[0].GetPayload(), actionPayload); err != nil {
		return nil, fmt.Errorf("failed to unmarshal chaincode action payload: %w", err)
	}
	endorsedAction := actionPayload.GetAction()
	idents := make([][]byte, 0, len(endorsedAction.GetEndorsements()))
	sigs := make([][]byte, 0, len(endorsedAction.GetEndorsements()))
	for _, e := range endorsedAction.GetEndorsements() {
		idents = append(idents, e.GetEndorser())
		sigs = append(sigs, e.GetSignature())
	}

	nsIndex, err := findChaincodeNamespaceIndex(endorsedAction.GetProposalResponsePayload(), chaincodeName)
	if err != nil {
		return nil, err
	}

	return &rawEndorsement{
		proposalResponsePayload: endorsedAction.GetProposalResponsePayload(),
		identities:              idents,
		signatures:              sigs,
		nsIndex:                 nsIndex,
	}, nil
}

// findChaincodeNamespaceIndex acha a posição do namespace do cc_ibc dentro do
// read-write set da transação (o ns_index da CommitmentProof).
func findChaincodeNamespaceIndex(proposalResponsePayloadBz []byte, chaincodeName string) (uint32, error) {
	payload := &peer.ProposalResponsePayload{}
	if err := proto.Unmarshal(proposalResponsePayloadBz, payload); err != nil {
		return 0, fmt.Errorf("failed to unmarshal proposal response payload: %w", err)
	}
	action := &peer.ChaincodeAction{}
	if err := proto.Unmarshal(payload.GetExtension(), action); err != nil {
		return 0, fmt.Errorf("failed to unmarshal chaincode action: %w", err)
	}
	txRwSet := &rwset.TxReadWriteSet{}
	if err := proto.Unmarshal(action.GetResults(), txRwSet); err != nil {
		return 0, fmt.Errorf("failed to unmarshal tx read-write set: %w", err)
	}
	for i, ns := range txRwSet.GetNsRwset() {
		if ns.GetNamespace() == chaincodeName {
			return uint32(i), nil
		}
	}
	return 0, fmt.Errorf("fabric: namespace %q not found in read-write set", chaincodeName)
}
