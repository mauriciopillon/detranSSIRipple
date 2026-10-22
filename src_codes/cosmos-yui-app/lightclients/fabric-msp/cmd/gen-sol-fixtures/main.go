/*
gen-sol-fixtures: gera fixtures (bytes protobuf em hex) a partir do fabric-msp
em Go, para os testes da versão Solidity (FabricMSPClient.sol, em
bcs/besu/lightclients/fabric/lightclient/test/fixtures).

Serve para garantir que o decoder escrito em Solidity lê exatamente os mesmos
bytes que o Go produz. Gera:
  - o ClientState e o ConsensusState reais, montados com os artefatos da rede
    (saída do gen-fabric-config);
  - versões com todos os campos preenchidos, para cobrir o schema inteiro;
  - Headers nos formatos que o relayer manda;
  - as mesmas mensagens dentro de um Any, como chegam no IBCHandler.

Uso: gen-sol-fixtures <diretório de artefatos> <diretório de saída>
*/
package main

import (
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"

	codectypes "github.com/cosmos/cosmos-sdk/codec/types"
	gogoproto "github.com/cosmos/gogoproto/proto"

	fabricmsp "github.com/rianvalcanaia/cosmos-yui-app/lightclients/fabric-msp"
)

// main lê os argumentos e chama run.
func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "uso: gen-sol-fixtures <artifacts_dir> <out_dir>")
		os.Exit(1)
	}
	artifacts, out := os.Args[1], os.Args[2]
	if err := run(artifacts, out); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

// run lê os artefatos, monta as mensagens e grava cada uma como <nome>.hex.
func run(artifacts, out string) error {
	read := func(name string) ([]byte, error) { return os.ReadFile(filepath.Join(artifacts, name)) }
	mspConfig, err := read("org1_msp_config.pb")
	if err != nil {
		return err
	}
	endorsementPolicy, err := read("endorsement_policy.pb")
	if err != nil {
		return err
	}
	ibcPolicy, err := read("ibc_policy.pb")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(out, 0o755); err != nil {
		return err
	}

	// 1) Mesmo caminho do Prover.CreateInitialLightClientState
	// (relayer/chains/fabric/prover.go) com a config real de
	// relayer/configs/chains/fabric_chain_0.json: só a sequência/timestamp
	// são fixos (numa rede viva vêm do querySequence).
	ccInfo := fabricmsp.NewChaincodeInfo("channel-all", fabricmsp.NewChaincodeID("", "cc_ibc", "1.0"), endorsementPolicy, ibcPolicy)
	mspInfos := fabricmsp.NewMSPInfos([]fabricmsp.MSPInfo{fabricmsp.NewMSPInfo("Org1MSP", mspConfig, nil)})
	realCS := fabricmsp.NewClientState("fabric_chain_0", fabricmsp.NewChaincodeHeader(1, 1790000000), ccInfo, mspInfos)
	realCons := fabricmsp.NewConsensusState(1790000000)

	// 2) Cobertura de todos os campos do schema: campos nullable
	// presentes, repeated com mais de um elemento, bool/enum setados,
	// int64 negativo (varint de 10 bytes).
	commitmentProof := fabricmsp.CommitmentProof{
		Proposal:      []byte("proposal-response-payload"),
		NsIndex:       1,
		WriteSetIndex: 2,
		Identities:    [][]byte{[]byte("identity-peer0"), []byte("identity-peer1")},
		Signatures:    [][]byte{[]byte("signature-peer0"), []byte("signature-peer1")},
	}
	msgProof := &fabricmsp.MessageProof{
		Identities: [][]byte{[]byte("admin-identity")},
		Signatures: [][]byte{[]byte("admin-signature")},
	}
	fullCCInfo := ccInfo
	fullCCInfo.ChaincodeId.Path = "github.com/example/cc_ibc"
	fullCCInfo.Proof = msgProof
	org2 := fabricmsp.NewMSPInfo("Org2MSP", []byte("org2-msp-config"), []byte("org2-policy"))
	org2.Freezed = true
	fullCS := fabricmsp.NewClientState(
		"fabric_chain_0",
		fabricmsp.ChaincodeHeader{Sequence: fabricmsp.Sequence{Value: 300, Timestamp: -5}, Proof: commitmentProof},
		fullCCInfo,
		fabricmsp.NewMSPInfos([]fabricmsp.MSPInfo{fabricmsp.NewMSPInfo("Org1MSP", mspConfig, nil), org2}),
	)

	// 3) Header como o Prover.SetupHeadersForUpdate monta de verdade: só
	// ChaincodeHeader (com CommitmentProof), ChaincodeInfo/MSPHeaders nil.
	updateHeader := fabricmsp.NewHeader(&fabricmsp.ChaincodeHeader{
		Sequence: fabricmsp.Sequence{Value: 2, Timestamp: 1790000100},
		Proof:    commitmentProof,
	}, nil, nil)

	// 4) Header com os três campos + MSPHeaders (vários tipos, um com
	// proof nil e outro com proof presente).
	fullHeader := fabricmsp.NewHeader(
		&fabricmsp.ChaincodeHeader{Sequence: fabricmsp.Sequence{Value: 3, Timestamp: 1790000200}, Proof: commitmentProof},
		&fullCCInfo,
		&fabricmsp.MSPHeaders{Headers: []fabricmsp.MSPHeader{
			{Type: fabricmsp.MSPHeaderType_MSP_HEADER_TYPE_CREATE, MspId: "Org2MSP", Config: []byte("org2-msp-config"), Policy: []byte("org2-policy"), Proof: msgProof},
			{Type: fabricmsp.MSPHeaderType_MSP_HEADER_TYPE_FREEZE, MspId: "Org3MSP"},
		}},
	)

	// 5) Header só com ChaincodeInfo (nenhum avanço de altura).
	infoOnlyHeader := fabricmsp.NewHeader(nil, &ccInfo, nil)

	fixtures := map[string]gogoproto.Message{
		"client_state_real":    realCS,
		"consensus_state_real": realCons,
		"client_state_full":    fullCS,
		"header_update":        updateHeader,
		"header_full":          fullHeader,
		"header_info_only":     infoOnlyHeader,
		"commitment_proof":     &commitmentProof,
	}
	for name, msg := range fixtures {
		bz, err := gogoproto.Marshal(msg)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		if err := writeHex(out, name, bz); err != nil {
			return err
		}
	}

	// Formato exato que chega no IBCHandler.createClient/updateClient:
	// o relayer (ethereum-ibc-relay-chain, TxCreateClient/TxUpdateClient)
	// faz proto.Marshal do Any inteiro.
	anyFixtures := map[string]gogoproto.Message{
		"any_client_state_real":    realCS,
		"any_consensus_state_real": realCons,
		"any_header_update":        updateHeader,
	}
	for name, msg := range anyFixtures {
		anyMsg, err := codectypes.NewAnyWithValue(msg)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		bz, err := gogoproto.Marshal(anyMsg)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		if err := writeHex(out, name, bz); err != nil {
			return err
		}
	}
	return nil
}

// writeHex grava os bytes como texto "0x<hex>" em <dir>/<nome>.hex.
func writeHex(dir, name string, bz []byte) error {
	return os.WriteFile(filepath.Join(dir, name+".hex"), []byte("0x"+hex.EncodeToString(bz)), 0o644)
}
