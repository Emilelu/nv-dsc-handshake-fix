#!/usr/bin/env python3
"""Verify that a patched nvlddmkm.sys contains the expected bytes."""
import argparse
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEF_PATH = os.path.join(HERE, '..', 'patches', 'patch-definitions.json')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--input', required=True)
    ap.add_argument('--version', default='v15')  # current candidate
    args = ap.parse_args()

    with open(DEF_PATH, 'r', encoding='utf-8') as f:
        defs = json.load(f)

    data = open(args.input, 'rb').read()
    print(f'file : {args.input}')
    print(f'size : {len(data)}')
    print(f'md5  : {hashlib.md5(data).hexdigest()}')

    ok = True
    for p in defs['versions'][args.version]:
        off = int(p['file_offset'], 16)
        want = bytes.fromhex(p['patched'])
        cur = bytes(data[off:off + len(want)])
        status = 'OK' if cur == want else 'MISMATCH'
        if cur != want:
            ok = False
        print(f"{p['name']:24s} @ {p['file_offset']}  want {want.hex()}  found {cur.hex()}  {status}")

    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
