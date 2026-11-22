#!/usr/bin/env python3
"""Check a Privacy Pass issuer the way Apple's onboarding is reported to: no redirects, a well-formed
issuer directory, and any OHTTP key configuration in RFC 9458 format. Standard library only.

  check-issuer.py BASE_URL [--production] [--cacert FILE] [--ohttp-path PATH ...]
  check-issuer.py --same-key ISSUER_KEY_PEM SERVED_TOKEN_KEY   (deploy.sh: is this the key it serves?)
  check-issuer.py --self-test

Checks:
- GET /.well-known/private-token-issuer-directory answers 200 itself. A redirect fails (redirects are
  never followed). The body is an RFC 9578 directory: "issuer-request-uri" and "token-keys", each key
  token-type 2 (blind RSA) with a base64url RSASSA-PSS SubjectPublicKeyInfo. Two reads return the same key.
- POST to the issuer request URI without a token is refused with 401, not redirected or missing.
- OHTTP: Apple's relay design has a third-party provider run the gateway, so this service isn't
  expected to serve a key configuration. If one of the probed paths answers, it must be
  application/ohttp-keys and parse as RFC 9458 key configurations (JSON fails).
--production also requires HTTPS and an absolute https issuer-request-uri. The directory's media type is
always a warning: RFC 9578 names application/private-token-issuer-directory, but Apple's PIRService
example serves application/json, which is what Apple's client is tested against.
"""
from urllib.parse import urljoin, urlsplit, urlunsplit
import argparse
import base64
import http.client
import json
import re
import ssl
import subprocess
import sys

DIRECTORY_PATH = '/.well-known/private-token-issuer-directory'
OHTTP_PATHS = ['/.well-known/ohttp-gateway', '/ohttp-keys', '/ohttp-configs', '/.well-known/ohttp-keys']
RSASSA_PSS_OID = bytes.fromhex('06092a864886f70d01010a')  # 1.2.840.113549.1.1.10
# RFC 9180 KEM ids -> encapsulated public key length (Npk).
KEM_NPK = {0x0010: 65, 0x0011: 97, 0x0012: 133, 0x0020: 32, 0x0021: 56}
KDFS = {0x0001, 0x0002, 0x0003}
AEADS = {0x0001, 0x0002, 0x0003}  # 0xFFFF is export-only and can't encrypt OHTTP messages


def parse_key_config(data, offset=0):
    """One RFC 9458 section 3 key configuration starting at offset. Returns (summary, next offset)."""
    if len(data) - offset < 3:
        raise ValueError('too short for key_id and kem_id')
    key_id = data[offset]
    kem = int.from_bytes(data[offset + 1:offset + 3], 'big')
    if kem not in KEM_NPK:
        raise ValueError(f'unknown KEM 0x{kem:04x}')
    offset += 3 + KEM_NPK[kem]
    if len(data) < offset + 2:
        raise ValueError('public key or cipher suite length cut short')
    suites_length = int.from_bytes(data[offset:offset + 2], 'big')
    offset += 2
    if suites_length == 0 or suites_length % 4 or len(data) < offset + suites_length:
        raise ValueError(f'bad symmetric algorithms length {suites_length}')
    suites = []
    for i in range(offset, offset + suites_length, 4):
        kdf, aead = int.from_bytes(data[i:i + 2], 'big'), int.from_bytes(data[i + 2:i + 4], 'big')
        if kdf not in KDFS or aead not in AEADS:
            raise ValueError(f'unknown KDF 0x{kdf:04x} or AEAD 0x{aead:04x}')
        suites.append((kdf, aead))
    return {'key_id': key_id, 'kem': kem, 'suites': suites}, offset + suites_length


def parse_ohttp_keys(data):
    """application/ohttp-keys: key configurations, each prefixed by a 2-byte length (RFC 9458 section 3.2)."""
    if data[:1] in (b'{', b'['):
        raise ValueError('JSON, not RFC 9458 key configurations')
    configs, offset = [], 0
    while offset < len(data):
        if len(data) - offset < 2:
            raise ValueError('trailing byte')
        length = int.from_bytes(data[offset:offset + 2], 'big')
        config, end = parse_key_config(data, offset + 2)
        if end != offset + 2 + length:
            raise ValueError('length prefix does not match the key configuration')
        configs.append(config)
        offset = end
    if not configs:
        raise ValueError('empty')
    return configs


def der_item(data, offset):
    """(tag, content start, content end) of the DER item at offset."""
    tag, length = data[offset], data[offset + 1]
    offset += 2
    if length & 0x80:
        count = length & 0x7F
        length = int.from_bytes(data[offset:offset + count], 'big')
        offset += count
    if offset + length > len(data):
        raise ValueError('DER item runs past the end')
    return tag, offset, offset + length


def rsa_modulus(spki):
    """The RSA modulus in a SubjectPublicKeyInfo, whether rsaEncryption or RSASSA-PSS."""
    tag, start, _ = der_item(spki, 0)                      # SubjectPublicKeyInfo SEQUENCE
    tag, _, end = der_item(spki, start)                    # AlgorithmIdentifier
    tag, bits, _ = der_item(spki, end)                     # BIT STRING
    if tag != 0x03:
        raise ValueError('no BIT STRING')
    tag, inner, _ = der_item(spki, bits + 1)               # RSAPublicKey SEQUENCE (after unused-bits byte)
    tag, n_start, n_end = der_item(spki, inner)            # INTEGER n
    if tag != 0x02:
        raise ValueError('no modulus')
    return int.from_bytes(spki[n_start:n_end], 'big')


def same_key(pem_path, served):
    """True when the base64url token key `served` is the public half of the private key at pem_path."""
    der = subprocess.run(['openssl', 'pkey', '-in', pem_path, '-pubout', '-outform', 'DER'],
                         check=True, capture_output=True).stdout
    return rsa_modulus(der) == rsa_modulus(base64.urlsafe_b64decode(served + '=' * (-len(served) % 4)))


def request(base, path, method='GET', body=None, cacert=None, accept='*/*'):
    url = urlsplit(urljoin(base, path))
    if url.scheme == 'https':
        context = ssl.create_default_context(cafile=cacert)
        conn = http.client.HTTPSConnection(url.hostname, url.port or 443, timeout=15, context=context)
    else:
        conn = http.client.HTTPConnection(url.hostname, url.port or 80, timeout=15)
    conn.request(method, url.path or '/', body=body, headers={'Accept': accept})
    response = conn.getresponse()
    data = response.read()
    headers = {k.lower(): v for k, v in response.getheaders()}
    conn.close()
    return response.status, headers, data


def check(base, production=False, cacert=None, ohttp_paths=OHTTP_PATHS):
    results = []  # (level, message): level is ok, fail, warn or info
    def add(level, message): results.append((level, message))
    try:
        return checks(base, production, cacert, ohttp_paths, results, add)
    except (OSError, http.client.HTTPException, ValueError) as error:
        add('fail', f'request failed: {error.__class__.__name__}: {error}')
        return results


def checks(base, production, cacert, ohttp_paths, results, add):
    if production and urlsplit(base).scheme != 'https':
        add('fail', f'{base} is not HTTPS')
    status, headers, body = request(base, DIRECTORY_PATH, cacert=cacert)
    if 300 <= status < 400:
        add('fail', f'issuer directory redirects ({status} to {headers.get("location")}); it must be served directly')
        return results
    if status != 200:
        add('fail', f'issuer directory answered {status}')
        return results
    add('ok', 'issuer directory answers 200 itself, with no redirect')
    media = headers.get('content-type', '').split(';')[0].strip()
    if media == 'application/private-token-issuer-directory':
        add('ok', 'media type application/private-token-issuer-directory (RFC 9578)')
    else:
        add('warn', f'media type is {media or "missing"}; RFC 9578 names application/private-token-issuer-directory '
                    '(Apple\'s PIRService serves application/json)')
    try:
        directory = json.loads(body)
    except ValueError:
        add('fail', 'issuer directory is not JSON')
        return results
    if not isinstance(directory, dict):
        add('fail', 'issuer directory is not a JSON object')
        return results
    uri = directory.get('issuer-request-uri')
    keys = directory.get('token-keys')
    if not isinstance(uri, str) or not isinstance(keys, list) or not keys:
        add('fail', 'directory lacks issuer-request-uri or a non-empty token-keys list')
        return results
    if urlsplit(uri).scheme == 'https':
        add('ok', f'issuer-request-uri {uri}')
    else:
        add('fail' if production else 'warn', f'issuer-request-uri {uri} is not an absolute https URL')
    for key in keys:
        if not isinstance(key, dict):
            add('fail', 'a token-keys entry is not an object')
            continue
        if key.get('token-type') != 2:
            add('fail', f'token-type {key.get("token-type")}; blind RSA is 2')
            continue
        text = key.get('token-key')
        if not isinstance(text, str) or not re.fullmatch(r'[A-Za-z0-9_-]+=*', text):
            add('fail', 'token-key is not base64url')
            continue
        try:
            spki = base64.urlsafe_b64decode(text + '=' * (-len(text) % 4))
        except ValueError:
            add('fail', 'token-key is not base64url')
            continue
        # A substring check: the PSS parameters (SHA-384, salt 48) and the modulus size aren't parsed.
        if RSASSA_PSS_OID in spki and len(spki) > 256:
            add('ok', f'token-key is an RSASSA-PSS public key ({len(spki)} bytes)')
        else:
            add('fail', 'token-key is not an RSASSA-PSS SubjectPublicKeyInfo')
    again = json.loads(request(base, DIRECTORY_PATH, cacert=cacert)[2])
    if [k.get('token-key') for k in again.get('token-keys', [])] == [k.get('token-key') for k in keys]:
        add('ok', 'the same token key on a second read')
    else:
        add('fail', 'the token key changed between two reads')
    target = urlsplit(urljoin(base, uri))
    if production and target.netloc != urlsplit(base).netloc:
        add('fail', f'issuer-request-uri names {target.netloc}, not the host checked ({urlsplit(base).netloc})')
    # POST to the issuer-request-uri itself, wherever it points.
    status, headers, _ = request(urlunsplit((target.scheme, target.netloc, '', '', '')), target.path, 'POST', b'', cacert)
    if status == 401:
        add('ok', 'POST /issue without a token is refused (401)')
    elif 300 <= status < 400:
        add('fail', f'POST /issue redirects ({status})')
    else:
        add('fail', f'POST /issue without a token answered {status}, expected 401')
    served = False
    for path in ohttp_paths:
        status, headers, body = request(base, path, cacert=cacert, accept='application/ohttp-keys')
        if status == 404:
            continue
        served = True
        if 300 <= status < 400:
            add('fail', f'OHTTP key configuration at {path} redirects ({status})')
            continue
        media = headers.get('content-type', '').split(';')[0].strip()
        try:
            configs = parse_ohttp_keys(body)
            level = 'ok' if media == 'application/ohttp-keys' else 'fail'
            add(level, f'OHTTP key configuration at {path}: {len(configs)} RFC 9458 config(s), media type {media or "missing"}')
        except ValueError as error:
            add('fail', f'OHTTP key configuration at {path} is not RFC 9458: {error}')
    if not served:
        add('info', 'no OHTTP key configuration served (expected: in Apple\'s relay design a third-party provider runs the gateway)')
    return results


def self_test():
    x25519 = bytes([1]) + (0x0020).to_bytes(2, 'big') + bytes(32) + (4).to_bytes(2, 'big') + (1).to_bytes(2, 'big') + (1).to_bytes(2, 'big')
    good = len(x25519).to_bytes(2, 'big') + x25519
    assert parse_ohttp_keys(good)[0]['kem'] == 0x0020
    assert len(parse_ohttp_keys(good + good)) == 2
    for bad, why in [(b'{"keys": []}', 'JSON'), (good[:-1], 'cut short'), ((len(x25519) + 1).to_bytes(2, 'big') + x25519, 'length'),
                     (len(x25519).to_bytes(2, 'big') + x25519[:1] + (0x9999).to_bytes(2, 'big') + x25519[3:], 'KEM'), (b'', 'empty'),
                     (len(x25519).to_bytes(2, 'big') + x25519[:-2] + (0xFFFF).to_bytes(2, 'big'), 'export-only AEAD')]:
        try:
            parse_ohttp_keys(bad)
            raise AssertionError(f'accepted a bad key configuration: {why}')
        except ValueError:
            pass
    # A short made-up SPKI: SEQ { SEQ { OID }, BIT STRING { SEQ { INTEGER 0x00c5, INTEGER 3 } } }.
    rsa = bytes.fromhex('3010' '0603' '2a0304' '0309' '00' '3006' '020200c5' '020103')
    assert rsa_modulus(rsa) == 0xC5
    try:
        rsa_modulus(rsa[:-3])
        raise AssertionError('accepted a cut-short SPKI')
    except (ValueError, IndexError):
        pass
    print('check-issuer self-test passed (RFC 9458 parse: one, two, JSON, cut short, bad length, unknown KEM, empty, '
          'export-only AEAD; RSA modulus from SPKI).')


def main():
    if '--self-test' in sys.argv:
        self_test()
        return 0
    if len(sys.argv) == 4 and sys.argv[1] == '--same-key':
        try:
            match = same_key(sys.argv[2], sys.argv[3])
        except (OSError, ValueError, IndexError, subprocess.CalledProcessError) as error:
            print(f'FAIL  could not compare the keys: {error.__class__.__name__}', file=sys.stderr)
            return 1
        print('OK    the service serves the public half of this issuer key' if match else 'FAIL  the service serves a different issuer key')
        return 0 if match else 1
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('base_url')
    parser.add_argument('--production', action='store_true')
    parser.add_argument('--cacert')
    parser.add_argument('--ohttp-path', action='append')
    args = parser.parse_args()
    results = check(args.base_url, args.production, args.cacert, args.ohttp_path or OHTTP_PATHS)
    for level, message in results:
        print(f'{level.upper():5} {message}')
    failed = [m for level, m in results if level == 'fail']
    print(f'{"FAILED" if failed else "PASSED"}: {len(failed)} failure(s)' + ('' if args.production else ' (local mode: HTTPS rules are warnings)'))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
