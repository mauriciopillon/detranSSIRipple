// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Leitura do ConsultaPartes e escrita da RespostaConsulta em JSON, no formato do
processo/mensagens.go do Fabric.

	{"pedidoID":"...","dids":["...",...],"vcs":["...",...]}

O parser e estrito: aceita so essa ordem de campos, sem espacos, e listas
vazias como null ou []. Strings com escape (\) sao recusadas: DIDs e ids de VC
nao precisam de escape, e assim a resposta pode repetir os valores sem
reescapar. Nunca reverte: devolve ok=false, para o contrato responder com ack
de erro em vez de travar o pacote.
*/
library ConsultaPartesJSON {
    // limite de itens por lista (o pedido tem 2 DIDs e poucas VCs)
    uint256 internal constant MAX_ITENS = 16;

    struct Consulta {
        string pedidoID;
        string[] dids;
        string[] vcs;
    }

    // decodifica o ConsultaPartes; ok=false se o JSON nao estiver no formato
    function decodificar(bytes memory dados) internal pure returns (bool ok, Consulta memory c) {
        uint256 i;
        (ok, i) = _esperar(dados, 0, '{"pedidoID":');
        if (!ok) return (false, c);
        (ok, i, c.pedidoID) = _lerString(dados, i);
        if (!ok) return (false, c);
        (ok, i) = _esperar(dados, i, ',"dids":');
        if (!ok) return (false, c);
        (ok, i, c.dids) = _lerLista(dados, i);
        if (!ok) return (false, c);
        (ok, i) = _esperar(dados, i, ',"vcs":');
        if (!ok) return (false, c);
        (ok, i, c.vcs) = _lerLista(dados, i);
        if (!ok) return (false, c);
        (ok, i) = _esperar(dados, i, "}");
        if (!ok || i != dados.length) return (false, c);
        return (true, c);
    }

    // true se a string pode ir no JSON sem escape 
    function semEscape(bytes memory s) internal pure returns (bool) {
        for (uint256 k = 0; k < s.length; k++) {
            bytes1 b = s[k];
            if (b == '"' || b == "\\" || uint8(b) < 0x20) return false;
        }
        return true;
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

    function _lerLista(bytes memory dados, uint256 i) private pure returns (bool, uint256, string[] memory) {
        string[] memory vazia = new string[](0);
        bool ok;
        (ok, i) = _esperar(dados, i, "null");
        if (ok) return (true, i, vazia);
        (ok, i) = _esperar(dados, i, "[");
        if (!ok) return (false, i, vazia);
        if (i < dados.length && dados[i] == "]") return (true, i + 1, vazia);

        string[] memory tmp = new string[](MAX_ITENS);
        uint256 n;
        while (true) {
            if (n == MAX_ITENS) return (false, i, vazia);
            (ok, i, tmp[n]) = _lerString(dados, i);
            if (!ok) return (false, i, vazia);
            n++;
            if (i >= dados.length) return (false, i, vazia);
            if (dados[i] == "]") break;
            if (dados[i] != ",") return (false, i, vazia);
            i++;
        }
        string[] memory lista = new string[](n);
        for (uint256 k = 0; k < n; k++) {
            lista[k] = tmp[k];
        }
        return (true, i + 1, lista);
    }
}
