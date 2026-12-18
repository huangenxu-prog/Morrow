#!/usr/bin/env python3
"""Prepare local PChat relay/core checkouts for a private notification gateway."""
import argparse
import base64
import hashlib
import re
from pathlib import Path
from urllib.parse import urlsplit

STOCK_URL = 'https://notifications.delta.chat/notify'
KEY_DECL = re.compile(
    r'const NOTIFIERS_PUBLIC_KEY: &str = "(-----BEGIN PGP PUBLIC KEY BLOCK-----.*?'
    r'-----END PGP PUBLIC KEY BLOCK-----)";', re.DOTALL)
BEGIN = '-----BEGIN PGP PUBLIC KEY BLOCK-----'
END = '-----END PGP PUBLIC KEY BLOCK-----'

def packet_tags(data):
    # Accept only definite-length public certificate packets.
    tags, i = [], 0
    while i < len(data):
        hdr = data[i]
        i += 1
        if not hdr & 0x80 or i == len(data):
            raise ValueError('bad certificate packet')
        if hdr & 0x40:
            tag, n = hdr & 0x3F, data[i]
            i += 1
            if 192 <= n <= 223:
                if i == len(data):
                    raise ValueError('truncated certificate')
                n = ((n - 192) << 8) + data[i] + 192
                i += 1
            elif n == 255:
                if i + 4 > len(data):
                    raise ValueError('truncated certificate')
                n = int.from_bytes(data[i:i+4], 'big')
                i += 4
            elif n >= 224:
                raise ValueError('partial lengths not accepted in certificates')
        else:
            tag, length_type = (hdr >> 2) & 0x0F, hdr & 3
            if length_type == 3:
                raise ValueError('indeterminate packet size')
            width = 1 << length_type
            if i + width > len(data):
                raise ValueError('truncated certificate')
            n = int.from_bytes(data[i:i+width], 'big')
            i += width
        if n == 0 or i + n > len(data):
            raise ValueError('bad certificate packet size')
        tags.append(tag)
        i += n
    return tags

def prepare(core, relay, public_key, endpoint, apply):
    u = urlsplit(endpoint)
    if (u.scheme != 'https' or not u.hostname or '.' not in u.hostname
            or u.hostname == 'notifications.delta.chat' or u.username or u.password
            or u.port not in (None, 443) or u.query or u.fragment or u.path != '/notify'
            or not re.fullmatch(r'[A-Za-z0-9.-]+', u.hostname)):
        raise ValueError('require the exact private HTTPS gateway URL ending in /notify')

    key = public_key.read_text(encoding='ascii').strip()
    line = key.splitlines()
    if len(line) < 4 or line[0] != BEGIN or line[-1] != END or len(key) > 32000:
        raise ValueError('expected exactly one armored public certificate, never a private key')
    body = [s for s in line[1:-1] if s and not s.startswith('=')]
    if not body or any(not re.fullmatch(r'[A-Za-z0-9+/=]+', s) for s in body):
        raise ValueError('expected unadorned public certificate from rsop extract-cert')
    wire = base64.b64decode(''.join(body), validate=True)
    tags = packet_tags(wire)
    if len(wire) < 40 or not tags or tags[0] != 6 or 14 not in tags or not set(tags) <= {2, 6, 13, 14, 17}:
        raise ValueError('not an OpenPGP public certificate packet')

    core_file = core / 'src' / 'push.rs'
    relay_file = relay / 'chatmaild' / 'src' / 'chatmaild' / 'notifier.py'
    src_core = core_file.read_text(encoding='utf-8')
    src_relay = relay_file.read_text(encoding='utf-8')
    keys = list(KEY_DECL.finditer(src_core))
    stock_decl = '    URL = "' + STOCK_URL + '"'
    if len(keys) != 1 or src_relay.count(stock_decl) != 1 or keys[0][1] == key:
        raise ValueError('unexpected source or stock key; refusing to apply')
    new_core = src_core[:keys[0].start(1)] + key + src_core[keys[0].end(1):]
    new_relay = src_relay.replace(stock_decl, '    URL = "' + endpoint + '"', 1)
    if apply:
        core_file.write_text(new_core, encoding='utf-8')
        relay_file.write_text(new_relay, encoding='utf-8')
    print('PCHAT_PUSH_SOURCE_' + ('APPLIED' if apply else 'CHECKED'))
    print('notifier_public_cert_sha256=' + hashlib.sha256(wire).hexdigest())

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--core', required=True, type=Path)
    p.add_argument('--relay', required=True, type=Path)
    p.add_argument('--public-key', required=True, type=Path)
    p.add_argument('--notify-url', required=True)
    p.add_argument('--apply', action='store_true', help='write both local source checkouts')
    a = p.parse_args()
    try:
        prepare(a.core, a.relay, a.public_key, a.notify_url, a.apply)
    except (OSError, ValueError) as e:
        p.exit(1, f'push preflight failed: {e}\n')

if __name__ == '__main__':
    main()
