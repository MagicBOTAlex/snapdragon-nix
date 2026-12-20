# SPDX-License-Identifier: GPL-2.0-only
#
# Live speaker coil temperature estimate from the V/I feedback probe of spkr-vi-feedback.
#
# Origin: userspace/spkr-temp.py of x1e-speakers by Kirill Mitrofanov <kmitrqq@gmail.com>,
# https://github.com/justririll/x1e-speakers, commit 83c4f1f (2026-10-23), GPL-2.0-only
# (commits carry a "Co-Authored-By: Claude" trailer). The probe format, the R = <V*I>/<I*I>
# estimator, the 0.3 V / 0.95 correlation gate and the display are upstream's.
#
# Changes for the Acer Aspire 14 AI (snapdragon-nix), marked "[acer]":
#  - No built-in unit constants. Upstream's REF (cold R in counts of one Vivobook) and R0
#    (Vivobook ACDB safe R0) do not apply here; they come from the environment instead
#    (SPKR_REF, SPKR_R0, SPKR_T0, SPKR_T_MAX, SPKR_VFS, SPKR_OHM_PER_COUNT), which the NixOS
#    module fills from values kept outside the repository.
#  - Without SPKR_REF it runs in raw mode: R in counts (and ohm if SPKR_OHM_PER_COUNT is set),
#    V/I rms in counts, V/I correlation. That is what the first low-volume test needs.
#  - --cold-ref N: average N clean probes on cold speakers and print the SPKR_REF line.
#
# usage: spkr-temp [interval_s] | spkr-temp --cold-ref [N]
#
# The service writes a 50 ms V/I probe (S32_LE, 2 ch, V hi16 | I lo16) to /run/spkr-vi-probe.raw
# every second. R = <V*I>/<I*I> in raw counts, relative to a cold reference measured on this unit
# with a 1 kHz tone (music gives a somewhat higher R: the speaker impedance depends on frequency).
# A rough estimate: the DSP measures the coil itself and is what limits it.
# dT = (R/R0 - 1) / alpha_Cu.
import math
import os
import struct
import sys
import time

PROBE = os.environ.get('SPKR_PROBE', '/run/spkr-vi-probe.raw')  # [acer] override for tests
MUTED = '/var/lib/spkr-vi-feedback/volume'


def pair(name):
    """[acer] "a,b" from the environment -> (a, b) floats, or None."""
    v = os.environ.get(name)
    if not v:
        return None
    a, b = (float(x) for x in v.split(','))
    return (a, b)


REF = pair('SPKR_REF')                       # [acer] cold R in counts (L, R), this unit
OHM_PER_COUNT = pair('SPKR_OHM_PER_COUNT')   # [acer] R counts -> ohm (vsen_2_v / isen_2_a)
T0 = float(os.environ.get('SPKR_T0', '25.0'))
T_MAX = float(os.environ.get('SPKR_T_MAX', '90.0'))   # [acer] Acer ACDB temp_tgt 90 C
ALPHA_CU = 0.0039
FULL_SCALE_V = float(os.environ.get('SPKR_VFS', '0'))  # [acer] 0 = show V rms in counts
AVG = 5                     # probes averaged for R
MIN_V_COUNTS = 0.3 / FULL_SCALE_V * 32768 if FULL_SCALE_V else 300.0  # [acer] counts gate w/o VFS


def probe():
    try:
        st = os.stat(PROBE)
        d = open(PROBE, 'rb').read()
    except OSError:
        return None, None
    n = len(d) // 8
    if not n:
        return None, st.st_mtime
    w = struct.unpack('<%di' % (2 * n), d[:n * 8])
    out = []
    for c in range(2):
        x = w[c::2]
        v = [s >> 16 for s in x]
        i = [((s & 0xffff) ^ 0x8000) - 0x8000 for s in x]
        mv, mi = sum(v) / n, sum(i) / n
        v = [a - mv for a in v]
        i = [b - mi for b in i]
        vi, ii, vv = sum(a * b for a, b in zip(v, i)), sum(b * b for b in i), sum(a * a for a in v)
        # Only loud enough, clean probes (V rms > 0.3 V, V/I correlation > 0.95; music gives
        # 0.97..0.99): on pauses and fade-outs noise makes R jump (seen: "+70 K" in 3 s at 0.2 V)
        ok = vv / n > MIN_V_COUNTS ** 2 and vi > 0.95 * math.sqrt(ii * vv)
        corr = vi / math.sqrt(ii * vv) if ii and vv else 0.0
        out.append((vi, ii, vv / n, ok, ii / n, corr))
    nodata = all(s & 0xffffffff in (0x80008000, 0) for s in w)
    return (None if nodata else out), st.st_mtime


def state_of(p, mtime):
    if os.path.exists(MUTED):
        return 'MUTED: no V/I feedback'
    if mtime is None or time.time() - mtime > 3:
        return 'idle (speakers off)'
    if p is None:
        return 'NO V/I DATA'
    return 'ok'


def raw_mode(interval):
    """[acer] R / V / I in counts, no temperature model."""
    print('  time  | L: R cnt  R ohm  Vrms  Irms  corr ok | R: R cnt  R ohm  Vrms  Irms  corr ok | state')
    while True:
        p, mtime = probe()
        state = state_of(p, mtime)
        cols = []
        for c in range(2):
            if state == 'ok':
                vi, ii, vv, ok, iims, corr = p[c]
                r = vi / ii if ii else float('nan')
                ohm = r * OHM_PER_COUNT[c] if OHM_PER_COUNT else float('nan')
                cols.append('%7.4f %6.2f %5.0f %5.0f %5.3f %s' % (r, ohm, math.sqrt(vv), math.sqrt(iims), corr, 'y' if ok else 'n'))
            else:
                cols.append('%-37s' % '  -')
        print('%s | %s | %s | %s' % (time.strftime('%H:%M:%S'), cols[0], cols[1], state), flush=True)
        time.sleep(interval)


def cold_ref(nprobes):
    """[acer] Average clean probes on cold speakers (1 kHz tone, quiet) -> SPKR_REF."""
    acc = [[0.0, 0.0], [0.0, 0.0]]
    got = [0, 0]
    last = None
    while min(got) < nprobes:
        p, mtime = probe()
        if state_of(p, mtime) == 'ok' and mtime != last:
            for c in range(2):
                vi, ii, vv, ok, _, _ = p[c]
                if ok:
                    acc[c][0] += vi
                    acc[c][1] += ii
                    got[c] += 1
            print('clean probes: L %d R %d / %d' % (got[0], got[1], nprobes), file=sys.stderr, flush=True)
        last = mtime
        time.sleep(0.5)
    print('SPKR_REF=%.4f,%.4f' % (acc[0][0] / acc[0][1], acc[1][0] / acc[1][1]))


def main():
    if len(sys.argv) > 1 and sys.argv[1] == '--cold-ref':
        cold_ref(int(sys.argv[2]) if len(sys.argv) > 2 else 20)
        return
    interval = float(sys.argv[1]) if len(sys.argv) > 1 else 1.0
    if REF is None:
        raw_mode(interval)
        return
    hist = [[], []]
    last = None
    print('        |        left                     |        right                    |')
    print('  time  | R/R0   dT     T      V rms      | R/R0   dT     T      V rms      | state')
    while True:
        p, mtime = probe()
        state = state_of(p, mtime)
        cols = []
        for c in range(2):
            if state == 'ok' and mtime != last:
                vi, ii, vv, ok = p[c][:4]
                if ok:
                    hist[c] = (hist[c] + [(vi, ii)])[-AVG:]
            if state == 'ok' and hist[c]:
                q = sum(a for a, b in hist[c]) / sum(b for a, b in hist[c]) / REF[c]
                dt = (q - 1) / ALPHA_CU
                vrms = math.sqrt(p[c][2]) / 32768 * FULL_SCALE_V if FULL_SCALE_V else math.sqrt(p[c][2])
                warn = ' HOT' if T0 + dt > T_MAX - 10 else '    '
                cols.append('%5.3f %+5.0fK %4.0fC %5.2f %s%s' % (q, dt, T0 + dt, vrms, 'V' if FULL_SCALE_V else 'c', warn))
            elif state == 'ok':
                cols.append('%-31s' % '  quiet (no clean probe)')
            else:
                cols.append('%-31s' % ('  -'))
        last = mtime
        print('%s | %s | %s | %s' % (time.strftime('%H:%M:%S'), cols[0], cols[1], state), flush=True)
        time.sleep(interval)


try:
    main()
except KeyboardInterrupt:
    pass
