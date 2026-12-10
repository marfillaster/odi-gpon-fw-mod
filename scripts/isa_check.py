#!/usr/bin/env python3
"""Count instructions beyond plain MIPS-I (and unaligned lwl/lwr/swl/swr) in a 32-bit BE MIPS ELF.

Uses .text when section headers exist, else every executable PT_LOAD segment.
With --fail-rdhwr, exits non-zero if any rdhwr instruction is found (the RTL9601D
Lexra RLX5281 + Realtek Linux 2.6.30 kernel does not emulate rdhwr and delivers SIGSEGV).
"""
import argparse
import os
import struct
import sys

OP = {
    0x30: 'll', 0x38: 'sc', 0x14: 'beql', 0x15: 'bnel', 0x16: 'blezl', 0x17: 'bgtzl',
    0x35: 'ldc1', 0x3D: 'sdc1', 0x31: 'lwc1', 0x39: 'swc1', 0x11: 'cop1',
    0x1C: 'special2', 0x1F: 'special3', 0x33: 'pref',
    0x22: 'lwl', 0x26: 'lwr', 0x2A: 'swl', 0x2E: 'swr',
}
SPF = {
    0x0A: 'movz', 0x0B: 'movn', 0x0F: 'sync', 0x30: 'tge', 0x31: 'tgeu',
    0x32: 'tlt', 0x33: 'tltu', 0x34: 'teq', 0x36: 'tne', 0x01: 'movci',
}


def regions(d: bytes):
    shoff, = struct.unpack('>I', d[32:36])
    shentsz, shnum, shstrndx = struct.unpack('>HHH', d[46:52])
    if shoff and shnum:
        sh = [struct.unpack('>10I', d[shoff + i * shentsz: shoff + i * shentsz + 40]) for i in range(shnum)]
        strtab = sh[shstrndx]
        for s in sh:
            name = d[strtab[4] + s[0]:].split(b'\0', 1)[0]
            if name == b'.text':
                return [(s[4], s[5])], '.text'
    phoff, = struct.unpack('>I', d[28:32])
    phentsz, phnum = struct.unpack('>HH', d[42:46])
    out = []
    for i in range(phnum):
        p = struct.unpack('>8I', d[phoff + i * phentsz: phoff + i * phentsz + 32])
        if p[0] == 1 and p[6] & 1:
            out.append((p[1], p[4]))
    return out, 'exec segments'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fail-rdhwr', action='store_true', help='exit 1 if any rdhwr instruction is found')
    ap.add_argument('files', nargs='+')
    args = ap.parse_args()

    rc = 0
    for path in args.files:
        with open(path, 'rb') as f:
            d = f.read()
        regs, kind = regions(d)
        c = {}
        n = 0
        for off, size in regs:
            for j in range(off, off + size - 3, 4):
                w, = struct.unpack('>I', d[j:j + 4])
                n += 1
                op = w >> 26
                name = OP.get(op) if op else SPF.get(w & 0x3F)
                if op == 0x1F and (w & 0x3F) == 0x3B:
                    name = 'rdhwr'
                if name:
                    c[name] = c.get(name, 0) + 1
        summary = ' '.join(f'{k}={v}' for k, v in sorted(c.items())) or 'mips1-only'
        print(f'{os.path.basename(path):22s} [{kind}, {n} words] {summary}')
        if args.fail_rdhwr and c.get('rdhwr', 0) > 0:
            print(f'ERROR: {path} contains {c["rdhwr"]} rdhwr instruction(s)', file=sys.stderr)
            rc = 1
    sys.exit(rc)


if __name__ == '__main__':
    main()
