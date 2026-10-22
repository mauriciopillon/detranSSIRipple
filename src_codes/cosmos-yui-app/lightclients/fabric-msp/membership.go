/*
VerifyMembership e VerifyNonMembership: as provas usadas no handshake e nos
pacotes.

O ibc-go pede: "prove que no caminho P do estado IBC da outra chain está o
valor V". No Fabric isso vira uma prova de commitment (commitment.go) sobre a
chave em que o cc_ibc gravou P no WorldState.

Essa chave não é o caminho P cru: o cc_ibc grava o estado do ibc-go com o
prefixo da store ("s/k:ibc/") e em hex (o Fabric exige texto). Por isso
fabricLedgerKey refaz exatamente essa transformação. Se o cc_ibc mudar a forma
de gravar (internal/fabricstore), este arquivo precisa mudar junto.

Non-membership: um write-set prova o que foi escrito, e não o que não existe.
A convenção é o cc_ibc gravar o valor sentinela 0x00 na chave para provar a
ausência, e o VerifyNonMembership conferir esse sentinela.
*/
package fabric_msp

import (
	"encoding/hex"
	"fmt"

	storetypes "cosmossdk.io/store/types"

	"github.com/cosmos/cosmos-sdk/codec"
	sdk "github.com/cosmos/cosmos-sdk/types"
	commitmenttypes "github.com/cosmos/ibc-go/v8/modules/core/23-commitment/types"
	"github.com/cosmos/ibc-go/v8/modules/core/exported"

	gogoproto "github.com/cosmos/gogoproto/proto"
)

// nonMembershipSentinel é o valor que o chaincode deve commitar numa
// chave pra provar ausência
var nonMembershipSentinel = []byte{0}

// VerifyMembership confere que value está gravado no caminho path, na altura
// (sequência) height.
func (cs *ClientState) VerifyMembership(ctx sdk.Context, clientStore storetypes.KVStore, cdc codec.BinaryCodec, height exported.Height, delayTimePeriod uint64, delayBlockPeriod uint64, proofBz []byte, path exported.Path, value []byte) error {
	ok, err := cs.verifyCommitmentAtPath(ctx, clientStore, height, delayTimePeriod, delayBlockPeriod, proofBz, path, value)
	if err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("fabric-msp: membership proof failed: value mismatch")
	}
	return nil
}

// VerifyNonMembership confere que o caminho path está vazio, ou seja, que a
// chave foi gravada com o sentinela 0x00.
func (cs *ClientState) VerifyNonMembership(ctx sdk.Context, clientStore storetypes.KVStore, cdc codec.BinaryCodec, height exported.Height, delayTimePeriod uint64, delayBlockPeriod uint64, proofBz []byte, path exported.Path) error {
	ok, err := cs.verifyCommitmentAtPath(ctx, clientStore, height, delayTimePeriod, delayBlockPeriod, proofBz, path, nonMembershipSentinel)
	if err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("fabric-msp: non-membership proof failed: key was found with a different value")
	}
	return nil
}

// verifyCommitmentAtPath é a parte comum das duas: checa a altura e o delay
// period, decodifica a CommitmentProof, monta a chave do ledger e chama o
// VerifyEndorsedCommitment com a endorsement_policy.
func (cs *ClientState) verifyCommitmentAtPath(ctx sdk.Context, clientStore storetypes.KVStore, height exported.Height, delayTimePeriod, delayBlockPeriod uint64, proofBz []byte, path exported.Path, expectedValue []byte) (bool, error) {
	if cs.GetLatestHeight().LT(height) {
		return false, fmt.Errorf("fabric-msp: client state height < proof height (%s < %s)", cs.GetLatestHeight(), height)
	}
	if err := verifyDelayPeriodPassed(ctx, clientStore, height, delayTimePeriod, delayBlockPeriod); err != nil {
		return false, err
	}

	var proof CommitmentProof
	if err := gogoproto.Unmarshal(proofBz, &proof); err != nil {
		return false, fmt.Errorf("fabric-msp: failed to unmarshal commitment proof: %w", err)
	}

	icsPath, err := ics24Path(path)
	if err != nil {
		return false, err
	}
	key := fabricLedgerKey(icsPath)

	configs, err := cs.LastMspInfos.GetMSPPBConfigs()
	if err != nil {
		return false, err
	}

	return VerifyEndorsedCommitment(cs.LastChaincodeInfo.GetFabricChaincodeID(), cs.LastChaincodeInfo.EndorsementPolicy, proof, string(key), expectedValue, configs)
}

// ics24Path tira o caminho ICS-24 (ex.: connections/connection-0) de dentro do
// MerklePath.
func ics24Path(path exported.Path) ([]byte, error) {
	merklePath, ok := path.(commitmenttypes.MerklePath)
	if !ok {
		return nil, fmt.Errorf("fabric-msp: expected %T, got %T", commitmenttypes.MerklePath{}, path)
	}
	if len(merklePath.KeyPath) == 0 {
		return nil, fmt.Errorf("fabric-msp: empty merkle path")
	}
	return []byte(merklePath.KeyPath[len(merklePath.KeyPath)-1]), nil
}

// fabricStoreKeyIBC é a store do cc_ibc onde o estado IBC é gravado (ver o
// topo do arquivo).
const fabricStoreKeyIBC = "ibc"

// fabricLedgerKey transforma o caminho ICS-24 na chave real do WorldState:
// hex("s/k:ibc/" + caminho).
func fabricLedgerKey(icsPath []byte) []byte {
	prefixed := append([]byte("s/k:"+fabricStoreKeyIBC+"/"), icsPath...)
	encoded := make([]byte, hex.EncodedLen(len(prefixed)))
	hex.Encode(encoded, prefixed)
	return encoded
}
