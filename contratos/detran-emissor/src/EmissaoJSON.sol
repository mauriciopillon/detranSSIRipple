// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Leitura do SolicitaEmissaoCRLV enviado pelo cc_transferencia e do issuerId de
uma CredDef gravada no CredentialDefinitionRegistry.

	{"pedidoID":"...","placa":"...","didVendedor":"...","didComprador":"...",
	 "crlvAnterior":"...","credDefCRLV":"..."}

O parser e estrito: so essa ordem de campos (a do json.Marshal do Go), sem
espacos. Strings com escape (\) ou caracteres de controle sao recusadas, para o
ack poder repetir os valores sem reescapar. Nunca reverte.
*/
library EmissaoJSON {
    struct Solicitacao {
        string pedidoID;
        string placa;
        string didVendedor;
        string didComprador;
        string crlvAnterior;
        string credDefCRLV;
    }

    // decodifica o SolicitaEmissaoCRLV; ok=false se o JSON nao estiver no formato
    function decodificar(bytes memory dados) internal pure returns (bool ok, Solicitacao memory s) {
        uint256 i;
        (ok, i, s.pedidoID) = _campo(dados, 0, '{"pedidoID":');
        if (!ok) return (false, s);
        (ok, i, s.placa) = _campo(dados, i, ',"placa":');
        if (!ok) return (false, s);
        (ok, i, s.didVendedor) = _campo(dados, i, ',"didVendedor":');
        if (!ok) return (false, s);
        (ok, i, s.didComprador) = _campo(dados, i, ',"didComprador":');
        if (!ok) return (false, s);
        (ok, i, s.crlvAnterior) = _campo(dados, i, ',"crlvAnterior":');
        if (!ok) return (false, s);
        (ok, i, s.credDefCRLV) = _campo(dados, i, ',"credDefCRLV":');
        if (!ok) return (false, s);
        (ok, i) = _esperar(dados, i, "}");
        if (!ok || i != dados.length) return (false, s);
        return (true, s);
    }

    // issuerId do JSON da CredDef como o VDR grava ({..."issuerId":"did:..."...});
    // ok=false se nao achar ou se o valor tiver escape
    function issuerId(bytes memory credDef) internal pure returns (bool ok, string memory id) {
        bytes memory chave = '"issuerId":';
        if (credDef.length < chave.length) return (false, "");
        for (uint256 i = 0; i + chave.length <= credDef.length; i++) {
            bool achou;
            (achou,) = _esperar(credDef, i, chave);
            if (achou) {
                (ok,, id) = _lerString(credDef, i + chave.length);
                return (ok, id);
            }
        }
        return (false, "");
    }

    // texto que pode entrar no JSON do ack sem escape
    function semEscape(string memory texto) internal pure returns (bool) {
        bytes memory b = bytes(texto);
        for (uint256 k = 0; k < b.length; k++) {
            if (b[k] == '"' || b[k] == "\\" || uint8(b[k]) < 0x20) return false;
        }
        return true;
    }

    function _campo(bytes memory dados, uint256 i, bytes memory chave)
        private
        pure
        returns (bool ok, uint256, string memory valor)
    {
        (ok, i) = _esperar(dados, i, chave);
        if (!ok) return (false, i, "");
        return _lerString(dados, i);
    }

    function _esperar(bytes memory dados, uint256 i, bytes memory literal) private pure returns (bool, uint256) {
        if (i + literal.length > dados.length) return (false, i);
        for (uint256 k = 0; k < literal.length; k++) {
            if (dados[i + k] != literal[k]) return (false, i);
        }
        return (true, i + literal.length);
    }

    function _lerString(bytes memory dados, uint256 i) private pure returns (bool, uint256, string memory) {
        if (i >= dados.length || dados[i] != '"') return (false, i, "");
        uint256 inicio = i + 1;
        uint256 fim = inicio;
        while (fim < dados.length && dados[fim] != '"') {
            bytes1 b = dados[fim];
            if (b == "\\" || uint8(b) < 0x20) return (false, i, "");
            fim++;
        }
        if (fim >= dados.length) return (false, i, "");
        bytes memory s = new bytes(fim - inicio);
        for (uint256 k = 0; k < s.length; k++) {
            s[k] = dados[inicio + k];
        }
        return (true, fim + 1, string(s));
    }
}
