/*
Avaliação de políticas de endosso do Fabric dentro do Cosmos.

Usa o código do próprio Fabric (pacotes msp e cauthdsl), sem reimplementar
nada: a partir dos MSPConfig confiáveis (LastMspInfos), monta um MSPManager
que sabe validar certificados e assinaturas, e com ele avalia uma política
como "OR('Org1MSP.member')" sobre uma lista de assinaturas.

Também tem o VerifyEndorsedMessage, a prova mais simples: assinaturas diretas
sobre uma mensagem (usada para ChaincodeInfo e MSPHeaders).
*/
package fabric_msp

import (
	"fmt"

	"github.com/hyperledger/fabric-lib-go/bccsp/factory"
	fabricpeer "github.com/hyperledger/fabric-protos-go-apiv2/peer"
	cauthdsl "github.com/hyperledger/fabric/common/cauthdsl"
	"github.com/hyperledger/fabric/common/policies"
	fabricmsp "github.com/hyperledger/fabric/msp"
	"github.com/hyperledger/fabric/protoutil"
	"google.golang.org/protobuf/proto"
)

// getPolicyEvaluator lê a política (ApplicationPolicy com SignaturePolicy) e
// devolve um avaliador que usa os MSPs confiáveis para checar as identidades.
func getPolicyEvaluator(policyBytes []byte, configs []*MSPPBConfig) (policies.Policy, error) {
	var ap fabricpeer.ApplicationPolicy
	if err := proto.Unmarshal(policyBytes, &ap); err != nil {
		return nil, err
	}
	sigPolicy := ap.GetSignaturePolicy()
	if sigPolicy == nil {
		return nil, fmt.Errorf("fabric-msp: policy não é uma SignaturePolicy")
	}

	mgr, err := setupVerifyingMSPManager(configs)
	if err != nil {
		return nil, err
	}
	pp := cauthdsl.EnvelopeBasedPolicyProvider{Deserializer: mgr}
	return pp.NewPolicy(sigPolicy)
}

// setupVerifyingMSPManager monta um MSPManager do Fabric com um MSP para cada
// organização confiável.
func setupVerifyingMSPManager(mspConfigs []*MSPPBConfig) (fabricmsp.MSPManager, error) {
	var msps []fabricmsp.MSP
	for _, conf := range mspConfigs {
		m, err := setupVerifyingMSP(conf)
		if err != nil {
			return nil, err
		}
		msps = append(msps, m)
	}
	mgr := fabricmsp.NewMSPManager()
	if err := mgr.Setup(msps); err != nil {
		return nil, err
	}
	return mgr, nil
}

// setupVerifyingMSP monta o MSP de uma organização a partir do MSPConfig dela
// (só para verificar, sem chave privada).
func setupVerifyingMSP(mspConf *MSPPBConfig) (fabricmsp.MSP, error) {
	bccspConfig := factory.GetDefaultOpts()
	cryptoProvider, err := (&factory.SWFactory{}).Get(bccspConfig)
	if err != nil {
		return nil, err
	}
	opts := fabricmsp.Options[fabricmsp.ProviderTypeToString(fabricmsp.FABRIC)]
	m, err := fabricmsp.New(opts, cryptoProvider)
	if err != nil {
		return nil, err
	}
	if err := m.Setup(mspConf); err != nil {
		return nil, err
	}
	return m, nil
}

// VerifyEndorsedMessage confere que as assinaturas sobre value satisfazem a
// política.
func VerifyEndorsedMessage(policyBytes []byte, proof MessageProof, value []byte, configs []*MSPPBConfig) error {
	policy, err := getPolicyEvaluator(policyBytes, configs)
	if err != nil {
		return err
	}
	sigs := makeSignedDataListWithMessageProof(proof, value)
	return policy.EvaluateSignedData(sigs)
}

// makeSignedDataListWithMessageProof monta a lista (dado, identidade,
// assinatura), com todas as assinaturas sobre o mesmo value.
func makeSignedDataListWithMessageProof(proof MessageProof, value []byte) []*protoutil.SignedData {
	var sigSet []*protoutil.SignedData
	for i := 0; i < len(proof.Signatures); i++ {
		sigSet = append(sigSet, &protoutil.SignedData{
			Data:      value,
			Identity:  proof.Identities[i],
			Signature: proof.Signatures[i],
		})
	}
	return sigSet
}
