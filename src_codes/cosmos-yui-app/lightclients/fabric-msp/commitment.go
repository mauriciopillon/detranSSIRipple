/*
O coração do fabric-msp: provar que um valor está gravado no Fabric.

No Fabric não existe raiz Merkle de estado. O que existe é o endosso: cada
peer que executa uma transação assina o resultado dela (o
ProposalResponsePayload), que contém o read-write set, ou seja, as chaves que
a transação leu e escreveu.

Para provar que a chave K tem o valor V, a CommitmentProof traz:
  - proposal: o ProposalResponsePayload de uma transação que escreveu K = V;
  - identities + signatures: os endossos dos peers sobre esse payload;
  - ns_index + write_set_index: onde, dentro do read-write set, está a
    escrita de K.

A verificação confere três coisas:
 1. as assinaturas satisfazem a política de endosso, com os MSPs confiáveis;
 2. a transação foi do chaincode esperado (cc_ibc);
 3. a escrita apontada é exatamente K = V.

O cc_ibc gera essas transações com a transação ProveCommitment.
*/
package fabric_msp

import (
	"bytes"
	"fmt"

	fabricpeer "github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"github.com/hyperledger/fabric/core/ledger/kvledger/txmgmt/rwsetutil"
	"github.com/hyperledger/fabric/protoutil"
	"google.golang.org/protobuf/proto"
)

// ToSignedData monta a lista (dado, identidade, assinatura) que a política
// avalia. No endosso do Fabric, cada peer assina proposal || identidade, por
// isso os dois vêm concatenados.
func (proof CommitmentProof) ToSignedData() []*protoutil.SignedData {
	var sigSet []*protoutil.SignedData
	for i := 0; i < len(proof.Signatures); i++ {
		msg := make([]byte, len(proof.Proposal)+len(proof.Identities[i]))
		copy(msg[:len(proof.Proposal)], proof.Proposal)
		copy(msg[len(proof.Proposal):], proof.Identities[i])
		sigSet = append(sigSet, &protoutil.SignedData{
			Data:      msg,
			Identity:  proof.Identities[i],
			Signature: proof.Signatures[i],
		})
	}
	return sigSet
}

// VerifyEndorsedCommitment faz as três checagens (política, chaincode e
// escrita). Devolve erro se a prova é inválida, e false se a chave está certa
// mas o valor é outro.
func VerifyEndorsedCommitment(ccID *fabricpeer.ChaincodeID, policyBytes []byte, proof CommitmentProof, key string, value []byte, configs []*MSPPBConfig) (bool, error) {
	policy, err := getPolicyEvaluator(policyBytes, configs)
	if err != nil {
		return false, err
	}
	if err := policy.EvaluateSignedData(proof.ToSignedData()); err != nil {
		return false, err
	}

	id, rwset, err := getTxReadWriteSetFromProposalResponsePayload(proof.Proposal)
	if err != nil {
		return false, err
	}
	if !equalChaincodeID(ccID, id) {
		return false, fmt.Errorf("fabric-msp: unexpected chaincodeID: expected=%v actual=%v", ccID, id)
	}
	return ensureWriteSetIncludesCommitment(rwset.NsRwSets, proof.NsIndex, proof.WriteSetIndex, key, value)
}

// getTxReadWriteSetFromProposalResponsePayload abre o ProposalResponsePayload
// e extrai o id do chaincode e o read-write set da transação.
func getTxReadWriteSetFromProposalResponsePayload(proposal []byte) (*fabricpeer.ChaincodeID, *rwsetutil.TxRwSet, error) {
	var payload fabricpeer.ProposalResponsePayload
	if err := proto.Unmarshal(proposal, &payload); err != nil {
		return nil, nil, err
	}
	var cact fabricpeer.ChaincodeAction
	if err := proto.Unmarshal(payload.Extension, &cact); err != nil {
		return nil, nil, err
	}
	txRWSet := &rwsetutil.TxRwSet{}
	if err := txRWSet.FromProtoBytes(cact.Results); err != nil {
		return nil, nil, err
	}
	return cact.GetChaincodeId(), txRWSet, nil
}

// ensureWriteSetIncludesCommitment pega a escrita indicada pelos índices,
// confere a chave e devolve se o valor é o esperado.
func ensureWriteSetIncludesCommitment(nsRwSets []*rwsetutil.NsRwSet, nsIdx, rwsIdx uint32, targetKey string, expectValue []byte) (bool, error) {
	if int(nsIdx) >= len(nsRwSets) {
		return false, fmt.Errorf("fabric-msp: ns index %d out of range (len=%d)", nsIdx, len(nsRwSets))
	}
	rws := nsRwSets[nsIdx].KvRwSet
	if rws == nil || len(rws.Writes) <= int(rwsIdx) {
		return false, fmt.Errorf("fabric-msp: write index %d not found (len=%d)", rwsIdx, len(rws.GetWrites()))
	}

	w := rws.Writes[rwsIdx]
	if targetKey != w.Key {
		return false, fmt.Errorf("fabric-msp: unexpected key %q (expected %q)", w.Key, targetKey)
	}
	return bytes.Equal(w.Value, expectValue), nil
}

// equalChaincodeID compara nome, path e versão de dois ids de chaincode.
func equalChaincodeID(a, b *fabricpeer.ChaincodeID) bool {
	return a.GetName() == b.GetName() && a.GetPath() == b.GetPath() && a.GetVersion() == b.GetVersion()
}
