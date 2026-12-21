#!/usr/bin/env python3
"""Apply byte patches to nvlddmkm.sys.

Usage:
    python apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched            # default: v15
    python apply_patch.py --input nvlddmkm.sys --output out.sys --version v9        # older candidate
    python apply_patch.py --input nvlddmkm.sys --list
"""
import argparse
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEF_PATH = os.path.join(HERE, '..', 'patches', 'patch-definitions.json')


def load_defs():
    with open(DEF_PATH, 'r', encoding='utf-8') as f:
        return json.load(f)


def md5(path):
    h = hashlib.md5()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--input')
    ap.add_argument('--output')
    ap.add_argument('--version', default='v15')  # current candidate; v9 = last stable
    ap.add_argument('--list', action='store_true')
    ap.add_argument('--force', action='store_true', help='skip MD5 check')
    args = ap.parse_args()

    defs = load_defs()
    drv = defs['driver']

    if args.list:
        print(f"driver {drv['version']}  size={drv['size']}  md5={drv['md5']}")
        for ver, patches in defs['versions'].items():
            print(f"  {ver}: {len(patches)} patch(es)")
            for p in patches:
                print(f"     {p['name']:24s} {p['file_offset']:>10s}  {p['original']} -> {p['patched']}")
        return 0

    if not args.input or not args.output:
        ap.error('--input and --output are required')

    if not os.path.exists(args.input):
        print(f'ERROR: {args.input} not found', file=sys.stderr)
        return 2

    size = os.path.getsize(args.input)
    digest = md5(args.input)
    print(f'input : {args.input}')
    print(f'size  : {size}')
    print(f'md5   : {digest}')

    if size != drv['size'] or digest != drv['md5']:
        print('WARNING: input does not match the recorded build.', file=sys.stderr)
        print(f'  expected size {drv["size"]}  md5 {drv["md5"]}', file=sys.stderr)
        if not args.force:
            print('Refusing to patch. Use --force to override (offsets may be wrong).', file=sys.stderr)
            return 3

    if args.version not in defs['versions']:
        print(f'ERROR: unknown version {args.version}', file=sys.stderr)
        return 2

    data = bytearray(open(args.input, 'rb').read())
    for p in defs['versions'][args.version]:
        off = int(p['file_offset'], 16)
        orig = bytes.fromhex(p['original'])
        patched = bytes.fromhex(p['patched'])
        if len(orig) != len(patched):
            print(f"ERROR: {args.version}/{p['name']} changes length ({len(orig)} -> {len(patched)}); "
                  "record-only definition, this tool cannot apply it", file=sys.stderr)
            return 5
        cur = bytes(data[off:off + len(orig)])
        print(f"{p['name']:24s} @ {p['file_offset']}  expect {orig.hex()}  found {cur.hex()}")
        if cur != orig:
            print('ERROR: bytes do not match, aborting (wrong build?)', file=sys.stderr)
            return 4
        data[off:off + len(patched)] = patched

    with open(args.output, 'wb') as f:
        f.write(data)

    print(f'written: {args.output}')
    print(f'md5    : {md5(args.output)}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
