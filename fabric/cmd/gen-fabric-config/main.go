/*
gen-fabric-config: gera, a partir da rede Fabric ja criada, os arquivos que o
relayer precisa para falar com o Fabric e montar o light client fabric-msp.
Adaptado do gen-fabric-config do Interoperabilidade_YUI (fixo em Org1MSP): aqui
a org, as politicas e a identidade do relayer vem por flag.

Uso:

	gen-fabric-config -msp-dir <msp da org> -out <dir de saida> [flags]

Flags:
  - -msp-id: MSP ID da org (padrao DetranMSP);
  - -endorsement-policy: politica de endosso do cc_ibc, igual a do lifecycle
    no detran_BFT.yaml (padrao OR('<msp-id>.member'));
  - -ibc-policy: quem pode submeter headers IBC (padrao OR('<msp-id>.member'));
  - -usuario: pasta em users/ com a identidade que assina as transacoes do
    relayer (padrao Admin).

Arquivos gerados:
  - msp_config.pb: configuracao do MSP da org (certificados das CAs), que o
    fabric-msp usa para saber quem pode assinar endossos;
  - endorsement_policy.pb e ibc_policy.pb: as politicas que o fabric-msp exige;
  - relayer_cert.pem e relayer_key.pem: a identidade com que o relayer assina as
    transacoes no Fabric;
  - peer_tls_ca.pem: a CA do TLS do peer, para o relayer se conectar ao
    gateway.
*/
package main

import (
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"

	fabricmsp "github.com/hyperledger/fabric/msp"

	apiv2peer "github.com/hyperledger/fabric-protos-go-apiv2/peer"
	"github.com/hyperledger/fabric/common/policydsl"
	"google.golang.org/protobuf/proto"
)

// main le o MSP da org e grava os artefatos no diretorio de saida.
func main() {
	orgMSPDir := flag.String("msp-dir", "", "diretorio msp da org (.../peerOrganizations/<org>/msp)")
	outDir := flag.String("out", "", "diretorio de saida")
	mspID := flag.String("msp-id", "DetranMSP", "MSP ID da org")
	endorsementPolicy := flag.String("endorsement-policy", "", "politica de endosso do cc_ibc (padrao OR('<msp-id>.member'))")
	ibcPolicy := flag.String("ibc-policy", "", "politica para submeter headers IBC (padrao OR('<msp-id>.member'))")
	usuario := flag.String("usuario", "Admin", "pasta em users/ (sem o @dominio) da identidade do relayer")
	flag.Parse()

	if *orgMSPDir == "" || *outDir == "" {
		flag.Usage()
		os.Exit(1)
	}
	padrao := fmt.Sprintf("OR('%s.member')", *mspID)
	if *endorsementPolicy == "" {
		*endorsementPolicy = padrao
	}
	if *ibcPolicy == "" {
		*ibcPolicy = padrao
	}

	orgBaseDir := filepath.Dir(*orgMSPDir)

	if err := os.MkdirAll(*outDir, 0o755); err != nil {
		panic(err)
	}

	mspConfig, err := fabricmsp.GetVerifyingMspConfig(*orgMSPDir, *mspID, fabricmsp.ProviderTypeToString(fabricmsp.FABRIC))
	if err != nil {
		panic(fmt.Errorf("falha ao montar o MSPConfig de %s: %w", *orgMSPDir, err))
	}
	mspConfigBz, err := proto.Marshal(mspConfig)
	if err != nil {
		panic(err)
	}
	mustWrite(filepath.Join(*outDir, "msp_config.pb"), mspConfigBz)

	mustWritePolicy(filepath.Join(*outDir, "endorsement_policy.pb"), *endorsementPolicy)
	mustWritePolicy(filepath.Join(*outDir, "ibc_policy.pb"), *ibcPolicy)

	userDir := filepath.Join(orgBaseDir, "users", *usuario+"@*", "msp")
	relayerCert := mustGlobOne(filepath.Join(userDir, "signcerts", "*.pem"))
	relayerKey := mustGlobOne(filepath.Join(userDir, "keystore", "*_sk"))
	peerTLSCA := mustGlobOne(filepath.Join(orgBaseDir, "peers", "*", "tls", "ca.crt"))

	mustCopy(relayerCert, filepath.Join(*outDir, "relayer_cert.pem"))
	mustCopy(relayerKey, filepath.Join(*outDir, "relayer_key.pem"))
	mustCopy(peerTLSCA, filepath.Join(*outDir, "peer_tls_ca.pem"))

	fmt.Printf("artefatos gravados em %s (msp %s, endosso %s, ibc %s, usuario %s)\n",
		*outDir, *mspID, *endorsementPolicy, *ibcPolicy, *usuario)
}

// mustGlobOne acha exatamente um arquivo pelo padrao
func mustGlobOne(pattern string) string {
	matches, err := filepath.Glob(pattern)
	if err != nil {
		panic(err)
	}
	if len(matches) != 1 {
		panic(fmt.Errorf("esperava exatamente 1 arquivo casando com %q, achou %d", pattern, len(matches)))
	}
	return matches[0]
}

// mustCopy copia um arquivo, com permissao 0600 porque pode ser uma chave privada
func mustCopy(src, dst string) {
	in, err := os.Open(src)
	if err != nil {
		panic(err)
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		panic(err)
	}
	defer out.Close()
	if _, err := io.Copy(out, in); err != nil {
		panic(err)
	}
}

// mustWritePolicy converte uma politica em texto para o protobuf ApplicationPolicy e grava.
func mustWritePolicy(path, policyStr string) {
	envelope, err := policydsl.FromString(policyStr)
	if err != nil {
		panic(err)
	}
	ap := &apiv2peer.ApplicationPolicy{Type: &apiv2peer.ApplicationPolicy_SignaturePolicy{SignaturePolicy: envelope}}
	bz, err := proto.Marshal(ap)
	if err != nil {
		panic(err)
	}
	mustWrite(path, bz)
}

// mustWrite grava bytes num arquivo.
func mustWrite(path string, data []byte) {
	if err := os.WriteFile(path, data, 0o644); err != nil {
		panic(err)
	}
}
