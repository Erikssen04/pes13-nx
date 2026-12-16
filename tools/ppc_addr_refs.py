#!/usr/bin/env python3
"""pes13-nx: find code that builds an absolute address with `lis rX,hi` + a D-form use of rX (addi/lwz/stw/lfs/...).

Usage: ppc_addr_refs.py --image IMG [--base 0x82000000] [--lo A --hi B] ADDR [ADDR...]
Prints each instruction address whose `lis`+displacement pair yields one of ADDR (or lies within +-0x40 of it with
--near). Simple linear scan: the use must follow the lis within 12 instructions, with rX not rewritten in between.
"""
import argparse
import struct

D_FORM = {14: 'addi', 32: 'lwz', 33: 'lwzu', 34: 'lbz', 36: 'stw', 37: 'stwu', 38: 'stb', 40: 'lhz', 44: 'sth',
          48: 'lfs', 50: 'lfd', 52: 'stfs', 54: 'stfd', 42: 'lha', 58: 'ld', 62: 'std'}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--image', required=True)
    ap.add_argument('--base', type=lambda s: int(s, 0), default=0x82000000)
    ap.add_argument('--lo', type=lambda s: int(s, 0), default=None)
    ap.add_argument('--hi', type=lambda s: int(s, 0), default=None)
    ap.add_argument('--near', type=lambda s: int(s, 0), default=0)
    ap.add_argument('addrs', nargs='+', type=lambda s: int(s, 0))
    a = ap.parse_args()
    data = open(a.image, 'rb').read()
    lo = a.lo if a.lo is not None else a.base
    hi = a.hi if a.hi is not None else a.base + len(data)
    n = (hi - lo) // 4
    words = struct.unpack_from('>%dI' % n, data, lo - a.base)
    for i, w in enumerate(words):
        if (w >> 26) != 15 or ((w >> 16) & 31) != 0:  # lis = addis rD,0,imm
            continue
        rd = (w >> 21) & 31
        hi16 = w & 0xFFFF
        for j in range(i + 1, min(i + 13, n)):
            u = words[j]
            op = u >> 26
            if op in D_FORM and ((u >> 16) & 31) == rd:
                d = u & 0xFFFF
                if op in (58, 62):
                    d &= 0xFFFC
                d = d - 0x10000 if d & 0x8000 else d
                addr = ((hi16 << 16) + d) & 0xFFFFFFFF
                for t in a.addrs:
                    if abs(addr - t) <= a.near:
                        print('%08X  %-5s -> %08X (target %08X%+d)' % (lo + 4 * j, D_FORM[op], addr, t, addr - t))
            # rX rewritten as a destination (rough: D-form loads/addi write rD)
            if op in D_FORM and op not in (36, 37, 38, 44, 52, 54, 62) and ((u >> 21) & 31) == rd:
                break
            if op == 15 and ((u >> 21) & 31) == rd:
                break


if __name__ == '__main__':
    main()
