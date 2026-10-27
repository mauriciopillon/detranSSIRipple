// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Leitura de certificados X.509 em Solidity, só o necessário para o MSP do
Fabric (FabricMSP.sol).

Der: leitor do formato DER, no modo estrito.
FabricX509: converte PEM em DER e tira de um certificado o que a verificação
usa: hash do TBS (a parte que a CA assina), emissor, sujeito, validade, chave
pública P-256, assinatura da CA, se é CA, EKU, extensões críticas
desconhecidas e os OUs do sujeito.

Só o recorte que a rede do projeto usa: ECDSA P-256 com SHA-256. O que estiver
fora disso fica marcado e é recusado mais adiante.
*/
import {Bytes} from "@openzeppelin/contracts/utils/Bytes.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

library Der {
    error DerMalformed();
    error DerUnexpectedTag(uint8 want, uint8 got);

    uint8 internal constant BOOLEAN = 0x01;
    uint8 internal constant INTEGER = 0x02;
    uint8 internal constant BIT_STRING = 0x03;
    uint8 internal constant OCTET_STRING = 0x04;
    uint8 internal constant OID = 0x06;
    uint8 internal constant UTC_TIME = 0x17;
    uint8 internal constant GENERALIZED_TIME = 0x18;
    uint8 internal constant SEQUENCE = 0x30;
    uint8 internal constant SET = 0x31;

    // read lê um bloco TLV em [p, end) e devolve a tag, o início e o tamanho do
    // conteúdo e o fim do bloco. Só aceita DER estrito: tag de 1 byte e tamanho
    // na forma mínima (curta ou longa de 1-2 bytes).
    function read(bytes memory bs, uint256 p, uint256 end)
        internal
        pure
        returns (uint8 tag, uint256 cs, uint256 cl, uint256 next)
    {
        if (p + 2 > end) revert DerMalformed();
        tag = uint8(bs[p]);
        if (tag & 0x1f == 0x1f) revert DerMalformed();
        uint256 l = uint8(bs[p + 1]);
        cs = p + 2;
        if (l < 0x80) {
            cl = l;
        } else if (l == 0x81) {
            if (cs + 1 > end) revert DerMalformed();
            cl = uint8(bs[cs]);
            if (cl < 0x80) revert DerMalformed();
            cs += 1;
        } else if (l == 0x82) {
            if (cs + 2 > end) revert DerMalformed();
            cl = (uint256(uint8(bs[cs])) << 8) | uint8(bs[cs + 1]);
            if (cl < 0x100) revert DerMalformed();
            cs += 2;
        } else {
            revert DerMalformed();
        }
        next = cs + cl;
        if (next > end) revert DerMalformed();
    }

    // expect é o read que exige uma tag específica.
    function expect(bytes memory bs, uint256 p, uint256 end, uint8 want)
        internal
        pure
        returns (uint256 cs, uint256 cl, uint256 next)
    {
        uint8 tag;
        (tag, cs, cl, next) = read(bs, p, end);
        if (tag != want) revert DerUnexpectedTag(want, tag);
    }

    // keccakRange calcula o keccak256 de um trecho dos bytes, sem copiar.
    function keccakRange(bytes memory bs, uint256 start, uint256 len) internal pure returns (bytes32 h) {
        assembly {
            h := keccak256(add(add(bs, 32), start), len)
        }
    }

    // equals compara um trecho dos bytes com um valor fixo (ex.: um OID).
    function equals(bytes memory bs, uint256 start, uint256 len, bytes memory lit) internal pure returns (bool) {
        return len == lit.length && keccakRange(bs, start, len) == keccak256(lit);
    }

    // readPositiveUint lê um INTEGER positivo de até 256 bits em DER mínimo
    // (ex.: r e s do ECDSA); devolve ok = false se o formato não for o mínimo.
    function readPositiveUint(bytes memory bs, uint256 cs, uint256 cl) internal pure returns (bool ok, uint256 v) {
        if (cl == 0 || cl > 33) return (false, 0);
        uint8 first = uint8(bs[cs]);
        if (first & 0x80 != 0) return (false, 0); // negativo
        if (first == 0) {
            if (cl == 1) return (false, 0); // zero
            if (uint8(bs[cs + 1]) & 0x80 == 0) return (false, 0); // zero à esquerda não-mínimo
            cs += 1;
            cl -= 1;
        }
        if (cl > 32) return (false, 0);
        for (uint256 i = 0; i < cl; i++) {
            v = (v << 8) | uint8(bs[cs + i]);
        }
        return (true, v);
    }
}

library FabricX509 {
    error X509Malformed();
    error PemMalformed();

    // OIDs (conteúdo DER, sem tag/len)
    bytes internal constant OID_ECDSA_SHA256 = hex"2a8648ce3d040302"; // 1.2.840.10045.4.3.2
    bytes internal constant OID_EC_PUBLIC_KEY = hex"2a8648ce3d0201"; // 1.2.840.10045.2.1
    bytes internal constant OID_PRIME256V1 = hex"2a8648ce3d030107"; // 1.2.840.10045.3.1.7
    bytes internal constant OID_OU = hex"55040b"; // 2.5.4.11
    bytes internal constant OID_SKI = hex"551d0e"; // 2.5.29.14
    bytes internal constant OID_KEY_USAGE = hex"551d0f"; // 2.5.29.15
    bytes internal constant OID_SAN = hex"551d11"; // 2.5.29.17
    bytes internal constant OID_BASIC_CONSTRAINTS = hex"551d13"; // 2.5.29.19
    bytes internal constant OID_AKI = hex"551d23"; // 2.5.29.35
    bytes internal constant OID_EXT_KEY_USAGE = hex"551d25"; // 2.5.29.37
    bytes internal constant OID_EKU_ANY = hex"551d2500"; // 2.5.29.37.0
    bytes internal constant OID_EKU_SERVER_AUTH = hex"2b06010505070301"; // 1.3.6.1.5.5.7.3.1

    struct Cert {
        bytes32 tbsHash; // sha256 do TBSCertificate (TLV) - o que a CA assina; também identifica o cert
        bytes32 issuerHash; // keccak do Name issuer (TLV cru)
        bytes32 subjectHash; // keccak do Name subject (TLV cru)
        bool sigAlgIsEcdsaSha256; // algoritmo da assinatura da CA (interno == externo, ecdsa-with-SHA256)
        uint256 sigR;
        uint256 sigS;
        bool keyIsP256; // id-ecPublicKey + prime256v1, ponto não comprimido
        uint256 pubX;
        uint256 pubY;
        uint256 notBefore; // segundos Unix
        uint256 notAfter;
        bool isCA; // basicConstraints cA
        bool ekuAllowsServerAuth; // sem extKeyUsage, ou com serverAuth/any (x509.Verify com KeyUsages vazio)
        bool hasUnhandledCritical; // extensão crítica que este parser não trata (x509.Verify recusaria)
        bytes[] ous; // valores de OU (2.5.4.11) do subject, na ordem
    }

    // pemToDer converte um PEM "CERTIFICATE" em DER: confere cabeçalho e
    // rodapé, tira as quebras de linha e decodifica o base64.
    function pemToDer(bytes memory pem) internal pure returns (bytes memory) {
        bytes memory head = "-----BEGIN CERTIFICATE-----";
        bytes memory foot = "-----END CERTIFICATE-----";
        uint256 n = pem.length;
        if (n < head.length + foot.length || !Der.equals(pem, 0, head.length, head)) revert PemMalformed();
        // fim do rodapé: ignora quebras de linha finais
        uint256 end = n;
        while (end > 0 && (pem[end - 1] == 0x0a || pem[end - 1] == 0x0d)) {
            end--;
        }
        if (end < head.length + foot.length || !Der.equals(pem, end - foot.length, foot.length, foot)) {
            revert PemMalformed();
        }
        uint256 bodyStart = head.length;
        uint256 bodyEnd = end - foot.length;
        bytes memory b64 = new bytes(bodyEnd - bodyStart);
        uint256 k;
        for (uint256 i = bodyStart; i < bodyEnd; i++) {
            bytes1 ch = pem[i];
            if (ch == 0x0a || ch == 0x0d) continue;
            b64[k++] = ch;
        }
        assembly {
            mstore(b64, k)
        }
        if (k == 0) revert PemMalformed();
        return Base64.decode(string(b64));
    }

    // parse lê um certificado DER inteiro: guarda o hash do TBS, lê a
    // assinatura da CA e depois os campos do TBS.
    function parse(bytes memory der) internal pure returns (Cert memory c) {
        uint256 end = der.length;
        (uint256 certCs,, uint256 certNext) = Der.expect(der, 0, end, Der.SEQUENCE);
        if (certNext != end) revert X509Malformed();

        // tbsCertificate
        (uint256 tbsCs,, uint256 tbsNext) = Der.expect(der, certCs, end, Der.SEQUENCE);
        c.tbsHash = sha256(Bytes.slice(der, certCs, tbsNext));

        // signatureAlgorithm externo + signatureValue
        (,, uint256 algNext) = Der.expect(der, tbsNext, end, Der.SEQUENCE);
        bytes32 outerAlg = Der.keccakRange(der, tbsNext, algNext - tbsNext);
        (uint256 sigCs, uint256 sigCl, uint256 sigNext) = Der.expect(der, algNext, end, Der.BIT_STRING);
        if (sigNext != end) revert X509Malformed();
        _parseSignatureBitString(der, sigCs, sigCl, c);

        _parseTBS(der, tbsCs, tbsNext, outerAlg, c);
    }

    // _parseTBS lê o TBSCertificate: versão, serial, algoritmo (precisa ser
    // igual ao externo), emissor, validade, sujeito (e seus OUs), chave pública
    // e extensões.
    function _parseTBS(bytes memory der, uint256 p, uint256 end, bytes32 outerAlg, Cert memory c) private pure {
        uint8 tag;
        uint256 cs;
        uint256 cl;
        uint256 next;

        // [0] EXPLICIT version (opcional)
        (tag,,, next) = Der.read(der, p, end);
        if (tag == 0xa0) {
            p = next;
        }
        // serialNumber
        (,, p) = Der.expect(der, p, end, Der.INTEGER);
        // signature (AlgorithmIdentifier) - precisa bater com o externo
        (cs,, next) = Der.expect(der, p, end, Der.SEQUENCE);
        bytes32 innerAlg = Der.keccakRange(der, p, next - p);
        (uint256 oidCs, uint256 oidCl, uint256 oidNext) = Der.expect(der, cs, next, Der.OID);
        c.sigAlgIsEcdsaSha256 =
            innerAlg == outerAlg && oidNext == next && Der.equals(der, oidCs, oidCl, OID_ECDSA_SHA256);
        p = next;
        // issuer
        (,, next) = Der.expect(der, p, end, Der.SEQUENCE);
        c.issuerHash = Der.keccakRange(der, p, next - p);
        p = next;
        // validity
        (cs,, next) = Der.expect(der, p, end, Der.SEQUENCE);
        uint256 vNext;
        (c.notBefore, vNext) = _readTime(der, cs, next);
        (c.notAfter, vNext) = _readTime(der, vNext, next);
        if (vNext != next) revert X509Malformed();
        p = next;
        // subject
        (cs,, next) = Der.expect(der, p, end, Der.SEQUENCE);
        c.subjectHash = Der.keccakRange(der, p, next - p);
        c.ous = _readOUs(der, cs, next);
        p = next;
        // subjectPublicKeyInfo
        (cs,, next) = Der.expect(der, p, end, Der.SEQUENCE);
        _parseSPKI(der, cs, next, c);
        p = next;
        // issuerUniqueID [1] / subjectUniqueID [2] (opcionais) / extensions [3]
        c.ekuAllowsServerAuth = true;
        while (p < end) {
            (tag, cs, cl, next) = Der.read(der, p, end);
            if (tag == 0xa3) {
                _parseExtensions(der, cs, next, c);
            } else if (tag != 0x81 && tag != 0x82) {
                revert X509Malformed();
            }
            p = next;
        }
    }

    // _parseSignatureBitString lê a assinatura da CA (BIT STRING com r e s); se
    // não for um ECDSA válido, o certificado é marcado como não verificável.
    function _parseSignatureBitString(bytes memory der, uint256 cs, uint256 cl, Cert memory c) private pure {
        // BIT STRING: 1º byte = bits não usados (0), depois Ecdsa-Sig-Value
        if (cl < 1 || der[cs] != 0x00) revert X509Malformed();
        (bool ok, uint256 r, uint256 s) = parseEcdsaSig(der, cs + 1, cs + cl);
        if (ok) {
            c.sigR = r;
            c.sigS = s;
        } else {
            // assinatura que não é um ECDSA-Sig-Value válido: o cert não
            // tem como ser validado contra nenhuma CA P-256
            c.sigAlgIsEcdsaSha256 = false;
        }
    }

    // parseEcdsaSig lê uma assinatura ECDSA em DER (SEQUENCE com r e s). Não
    // reverte: assinatura malformada só devolve ok = false, como o bccsp do
    // Fabric.
    function parseEcdsaSig(bytes memory bs, uint256 p, uint256 end)
        internal
        pure
        returns (bool ok, uint256 r, uint256 s)
    {
        if (p + 2 > end || uint8(bs[p]) != Der.SEQUENCE) return (false, 0, 0);
        uint256 l = uint8(bs[p + 1]);
        uint256 cs = p + 2;
        if (l == 0x81) {
            if (cs >= end) return (false, 0, 0);
            l = uint8(bs[cs]);
            if (l < 0x80) return (false, 0, 0);
            cs += 1;
        } else if (l >= 0x80) {
            return (false, 0, 0);
        }
        if (cs + l != end) return (false, 0, 0);
        // r
        if (cs + 2 > end || uint8(bs[cs]) != Der.INTEGER) return (false, 0, 0);
        uint256 rl = uint8(bs[cs + 1]);
        if (rl >= 0x80 || cs + 2 + rl > end) return (false, 0, 0);
        (ok, r) = Der.readPositiveUint(bs, cs + 2, rl);
        if (!ok) return (false, 0, 0);
        cs = cs + 2 + rl;
        // s
        if (cs + 2 > end || uint8(bs[cs]) != Der.INTEGER) return (false, 0, 0);
        uint256 sl = uint8(bs[cs + 1]);
        if (sl >= 0x80 || cs + 2 + sl != end) return (false, 0, 0);
        (ok, s) = Der.readPositiveUint(bs, cs + 2, sl);
        if (!ok) return (false, 0, 0);
    }

    // _parseSPKI lê a chave pública e marca keyIsP256 só se for EC prime256v1
    // com o ponto não comprimido.
    function _parseSPKI(bytes memory der, uint256 p, uint256 end, Cert memory c) private pure {
        (uint256 algCs,, uint256 algNext) = Der.expect(der, p, end, Der.SEQUENCE);
        (uint256 o1Cs, uint256 o1Cl, uint256 o1Next) = Der.expect(der, algCs, algNext, Der.OID);
        bool isEc = Der.equals(der, o1Cs, o1Cl, OID_EC_PUBLIC_KEY);
        bool isP256;
        if (isEc && o1Next < algNext) {
            (uint8 t2, uint256 o2Cs, uint256 o2Cl, uint256 o2Next) = Der.read(der, o1Next, algNext);
            isP256 = t2 == Der.OID && o2Next == algNext && Der.equals(der, o2Cs, o2Cl, OID_PRIME256V1);
        }
        (uint256 kCs, uint256 kCl, uint256 kNext) = Der.expect(der, algNext, end, Der.BIT_STRING);
        if (kNext != end) revert X509Malformed();
        // 0x00 (bits não usados) + 0x04 (não comprimido) + X(32) + Y(32)
        if (isP256 && kCl == 66 && der[kCs] == 0x00 && der[kCs + 1] == 0x04) {
            c.keyIsP256 = true;
            c.pubX = _word(der, kCs + 2);
            c.pubY = _word(der, kCs + 34);
        }
    }

    // _parseExtensions lê as extensões: BasicConstraints (é CA?), ExtKeyUsage,
    // e marca se há alguma extensão crítica que este parser não trata.
    function _parseExtensions(bytes memory der, uint256 p, uint256 end, Cert memory c) private pure {
        (uint256 cs,, uint256 next) = Der.expect(der, p, end, Der.SEQUENCE);
        if (next != end) revert X509Malformed();
        p = cs;
        while (p < end) {
            (uint256 eCs,, uint256 eNext) = Der.expect(der, p, end, Der.SEQUENCE);
            (uint256 oCs, uint256 oCl, uint256 q) = Der.expect(der, eCs, eNext, Der.OID);
            bool critical;
            (uint8 tag, uint256 bCs, uint256 bCl, uint256 bNext) = Der.read(der, q, eNext);
            if (tag == Der.BOOLEAN) {
                if (bCl != 1) revert X509Malformed();
                critical = der[bCs] == 0xff;
                (tag, bCs, bCl, bNext) = Der.read(der, bNext, eNext);
            }
            if (tag != Der.OCTET_STRING || bNext != eNext) revert X509Malformed();

            if (Der.equals(der, oCs, oCl, OID_BASIC_CONSTRAINTS)) {
                c.isCA = _readBasicConstraintsCA(der, bCs, bNext);
            } else if (Der.equals(der, oCs, oCl, OID_EXT_KEY_USAGE)) {
                c.ekuAllowsServerAuth = _ekuAllowsServerAuth(der, bCs, bNext);
            } else if (
                critical && !Der.equals(der, oCs, oCl, OID_KEY_USAGE) && !Der.equals(der, oCs, oCl, OID_SAN)
                    && !Der.equals(der, oCs, oCl, OID_SKI) && !Der.equals(der, oCs, oCl, OID_AKI)
            ) {
                c.hasUnhandledCritical = true;
            }
            p = eNext;
        }
    }

    // _readBasicConstraintsCA devolve o campo cA do BasicConstraints.
    function _readBasicConstraintsCA(bytes memory der, uint256 p, uint256 end) private pure returns (bool) {
        (uint256 cs,, uint256 next) = Der.expect(der, p, end, Der.SEQUENCE);
        if (next != end) revert X509Malformed();
        if (cs == next) return false;
        (uint8 tag, uint256 bCs, uint256 bCl,) = Der.read(der, cs, next);
        if (tag != Der.BOOLEAN) return false;
        if (bCl != 1) revert X509Malformed();
        return der[bCs] == 0xff;
    }

    // _ekuAllowsServerAuth: o MSP do Fabric verifica a cadeia como se fosse
    // para serverAuth, então um certificado com EKU só passa se tiver
    // serverAuth ou anyExtendedKeyUsage.
    function _ekuAllowsServerAuth(bytes memory der, uint256 p, uint256 end) private pure returns (bool allowed) {
        (uint256 cs,, uint256 next) = Der.expect(der, p, end, Der.SEQUENCE);
        if (next != end) revert X509Malformed();
        p = cs;
        while (p < end) {
            (uint256 oCs, uint256 oCl, uint256 oNext) = Der.expect(der, p, end, Der.OID);
            if (Der.equals(der, oCs, oCl, OID_EKU_SERVER_AUTH) || Der.equals(der, oCs, oCl, OID_EKU_ANY)) {
                allowed = true;
            }
            p = oNext;
        }
    }

    // _readOUs devolve os valores de OU (2.5.4.11) do sujeito, na ordem.
    function _readOUs(bytes memory der, uint256 p, uint256 end) private pure returns (bytes[] memory ous) {
        uint256 n = _scanOUs(der, p, end, new bytes[](0), false);
        ous = new bytes[](n);
        _scanOUs(der, p, end, ous, true);
    }

    // _scanOUs percorre o Name: na primeira passada só conta os OUs, na segunda
    // copia os valores.
    function _scanOUs(bytes memory der, uint256 p, uint256 end, bytes[] memory out, bool fill)
        private
        pure
        returns (uint256 n)
    {
        while (p < end) {
            (uint256 setCs,, uint256 setNext) = Der.expect(der, p, end, Der.SET);
            uint256 q = setCs;
            while (q < setNext) {
                (uint256 aCs,, uint256 aNext) = Der.expect(der, q, setNext, Der.SEQUENCE);
                (uint256 oCs, uint256 oCl, uint256 oNext) = Der.expect(der, aCs, aNext, Der.OID);
                (, uint256 vCs, uint256 vCl, uint256 vNext) = Der.read(der, oNext, aNext);
                if (vNext != aNext) revert X509Malformed();
                if (Der.equals(der, oCs, oCl, OID_OU)) {
                    if (fill) {
                        out[n] = Bytes.slice(der, vCs, vCs + vCl);
                    }
                    n++;
                }
                q = aNext;
            }
            p = setNext;
        }
    }

    // _readTime converte UTCTime ("YYMMDDHHMMSSZ") ou GeneralizedTime
    // ("YYYYMMDDHHMMSSZ") em segundos Unix.
    function _readTime(bytes memory der, uint256 p, uint256 end) private pure returns (uint256 t, uint256 next) {
        (uint8 tag, uint256 cs, uint256 cl, uint256 n) = Der.read(der, p, end);
        next = n;
        uint256 year;
        if (tag == Der.UTC_TIME && cl == 13) {
            year = _digits(der, cs, 2);
            year += year < 50 ? 2000 : 1900;
            cs += 2;
        } else if (tag == Der.GENERALIZED_TIME && cl == 15) {
            year = _digits(der, cs, 4);
            cs += 4;
        } else {
            revert X509Malformed();
        }
        if (der[cs + 10] != "Z") revert X509Malformed();
        uint256 month = _digits(der, cs, 2);
        uint256 day = _digits(der, cs + 2, 2);
        uint256 hour = _digits(der, cs + 4, 2);
        uint256 minute = _digits(der, cs + 6, 2);
        uint256 second = _digits(der, cs + 8, 2);
        if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
            revert X509Malformed();
        }
        t = _daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second;
    }

    // _digits lê n dígitos decimais em ASCII.
    function _digits(bytes memory der, uint256 p, uint256 n) private pure returns (uint256 v) {
        for (uint256 i = 0; i < n; i++) {
            uint8 d = uint8(der[p + i]);
            if (d < 0x30 || d > 0x39) revert X509Malformed();
            v = v * 10 + (d - 0x30);
        }
    }

    // _daysFromCivil converte uma data (ano, mês, dia) em dias desde 1970-01-01
    // (algoritmo de H. Hinnant).
    function _daysFromCivil(uint256 y, uint256 m, uint256 d) private pure returns (uint256) {
        if (m <= 2) y -= 1;
        uint256 era = y / 400;
        uint256 yoe = y - era * 400;
        uint256 doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
        uint256 doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146097 + doe - 719468;
    }

    // _word lê 32 bytes a partir da posição p.
    function _word(bytes memory bs, uint256 p) private pure returns (uint256 w) {
        assembly {
            w := mload(add(add(bs, 32), p))
        }
    }
}
