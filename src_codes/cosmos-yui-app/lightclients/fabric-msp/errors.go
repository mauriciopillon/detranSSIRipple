/*
Erros do fabric-msp. Os três últimos são usados na checagem do delay period
(store.go).
*/
package fabric_msp

import "errors"

// ErrVerificationNotImplemented não é usado hoje: sobrou de antes de a
// verificação criptográfica existir.
var ErrVerificationNotImplemented = errors.New("fabric-msp: cryptographic verification not implemented yet")

var (
	ErrProcessedTimeNotFound   = errors.New("fabric-msp: processed time not found")
	ErrProcessedHeightNotFound = errors.New("fabric-msp: processed height not found")
	ErrDelayPeriodNotPassed    = errors.New("fabric-msp: connection delay period has not passed")
)
