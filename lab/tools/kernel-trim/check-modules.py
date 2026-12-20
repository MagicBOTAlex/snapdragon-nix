#!/usr/bin/env python3
"""Compare a trimmed kernel's modules against the baseline (notes/kernel-trim.md).

usage: check-modules.py BASE_MODDIR TRIM_MODDIR LSMOD_FILE MUSTHAVE_FILE DT_COMPAT_FILE...
  *_MODDIR   = .../lib/modules/<version> (a system's kernel-modules tree, so
               out-of-tree modules from boot.extraModulePackages count too)
  LSMOD_FILE = `lsmod` output from the laptop
  MUSTHAVE   = extra module names (one per line, # comments) that must survive
  DT_COMPAT  = compatible strings (one per line) of DTs we boot; every module
               the baseline binds to them must survive
Exit status 1 if anything required is missing.
"""
import os, re, sys, fnmatch
from collections import Counter

def norm(n): return n.replace('-', '_')

def mods(d):
    out = {}
    for root, _, files in os.walk(d, followlinks=True):
        for f in files:
            m = re.match(r'(.+)\.ko(\.xz|\.zst|\.gz)?$', f)
            if m: out[norm(m.group(1))] = os.path.relpath(os.path.join(root, f), d)
    return out

def builtin(d):
    p = os.path.join(d, 'modules.builtin')
    return {norm(os.path.basename(l.strip()).split('.ko')[0]) for l in open(p)} if os.path.exists(p) else set()

def aliases(d):
    a = {}
    p = os.path.join(d, 'modules.alias')
    for l in open(p):
        parts = l.split()
        if len(parts) == 3 and parts[0] == 'alias':
            a.setdefault(norm(parts[2]), []).append(parts[1])
    return a

base_d, trim_d, lsmod_f, must_f, *dt_fs = sys.argv[1:]
B, T = mods(base_d), mods(trim_d)
BB, TB = builtin(base_d), builtin(trim_d)
BA = aliases(base_d)
have = set(T) | TB
fail = False

print(f'modules (.ko): baseline {len(B)}  trimmed {len(T)}  removed {len(set(B)-set(T))}  added {len(set(T)-set(B))}')
print(f'built-in:      baseline {len(BB)}  trimmed {len(TB)}')

loaded = [norm(l.split()[0]) for l in open(lsmod_f) if l.strip() and not l.startswith('Module')
          and re.match(r'^\w', l) and len(l.split()) >= 3]
miss = sorted(m for m in loaded if m not in have)
print(f'\n[1] currently loaded modules (lsmod): {len(loaded)}, missing in trimmed build: {len(miss)}')
for m in miss: print('   MISSING', m); fail = True

must = [norm(l.split('#')[0].strip()) for l in open(must_f) if l.split('#')[0].strip()]
miss = sorted(m for m in must if m not in have)
print(f'[2] must-have list: {len(must)}, missing: {len(miss)}')
for m in miss: print('   MISSING', m, '(in baseline)' if m in B or m in BB else '(not in baseline either)'); fail = fail or (m in B or m in BB)

compat = set()
for f in dt_fs: compat |= {l.strip() for l in open(f) if l.strip()}
need = set()
for mod, al in BA.items():
    for a in al:
        if not a.startswith('of:'): continue
        m = re.match(r'of:N.*?T.*?C(.*)$', a)
        if not m: continue
        pat = re.sub(r'C\*$', '', m.group(1))
        if pat in ('', '*'): continue  # node-name/type-only aliases (e.g. grcan), not a compatible match
        if any(fnmatch.fnmatchcase(c, pat) for c in compat):
            need.add(mod)
miss = sorted(m for m in need if m not in have)
print(f'[3] modules the baseline binds to our DT compatibles ({len(compat)} compatibles): {len(need)}, missing: {len(miss)}')
for m in miss: print('   MISSING', m); fail = True

removed = sorted(set(B) - set(T))
usbish = [m for m in removed if any(a.startswith(('usb:', 'hid:', 'sdio:', 'pci:')) for a in BA.get(m, []))]
print(f'[4] removed modules with usb:/hid:/sdio:/pci: aliases: {len(usbish)}')
for m in usbish:
    kinds = sorted({a.split(':')[0] for a in BA.get(m, [])})
    print(f'   {m:28s} {",".join(kinds):12s} {B[m]}')

d = Counter(os.path.dirname(B[m]).replace('kernel/', '', 1) for m in removed)
print('[5] removed modules by directory:')
for k, v in sorted(d.items(), key=lambda x: (-x[1], x[0])): print(f'   {v:4d} {k}')
print('\nRESULT:', 'FAIL' if fail else 'OK')
sys.exit(1 if fail else 0)
