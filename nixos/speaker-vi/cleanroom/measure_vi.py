#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Analyze a raw WSA884x V/I feedback capture (hw:0,4, S32_LE, 2 ch, 48 kHz).

Each 32-bit word per channel is V in bits 31..16 and I in bits 15..0 (signed 16-bit).
The capture is a sequence of single-frequency tones (any order/time as long as each
frequency appears at least once); the strongest coherent segment at each requested
frequency is located automatically.  No-data words (0x80008000 or 0) are ignored.

usage: measure_vi.py RAW FREQ1,FREQ2,... OUT.json [--fs 48000] [--ohm 6.007,6.036]
"""
import argparse
import json
import math
import sys

import numpy as np


def signed16(x):
    x = x.astype(np.int64) & 0xFFFF
    return ((x ^ 0x8000) - 0x8000).astype(np.float64)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('raw')
    ap.add_argument('freqs', help='comma-separated tone list')
    ap.add_argument('out')
    ap.add_argument('--fs', type=int, default=48000)
    ap.add_argument('--ohm', default='6.007,6.036', help='ohm per count, left,right')
    ap.add_argument('--win', type=float, default=0.25, help='analysis window seconds')
    args = ap.parse_args()
    freqs = [float(x) for x in args.freqs.split(',') if x.strip()]
    ohm = [float(x) for x in args.ohm.split(',')]
    fs = args.fs
    raw = open(args.raw, 'rb').read()
    n = len(raw) // 8
    if not n:
        sys.exit('empty capture')
    w = np.frombuffer(raw[:n * 8], dtype='<u4').reshape(n, 2)
    V = signed16(w >> 16)
    I = signed16(w & 0xFFFF)
    bad = ((w[:, 0] == 0x80008000) | (w[:, 0] == 0)) & \
          ((w[:, 1] == 0x80008000) | (w[:, 1] == 0))
    # remove DC offset of the live part; zero invalid samples so they do not leak
    live = ~bad
    for c in range(2):
        if live.any():
            V[live, c] -= V[live, c].mean()
            I[live, c] -= I[live, c].mean()
        V[bad, c] = 0
        I[bad, c] = 0
    t = np.arange(n, dtype=np.float64) / fs
    N = max(240, int(0.10 * fs))          # moving-average length for peak search
    M = max(2400, int(args.win * fs))     # analysis window
    hann = np.hanning(M)

    out = {
        'raw': args.raw, 'fs': fs, 'frames': int(n), 'duration_s': n / fs,
        'ohm_per_count': ohm, 'frequencies': {},
    }
    for f in freqs:
        e = np.exp(-2j * np.pi * f * t)
        per_ch = []
        for c in range(2):
            # zero bad samples; use cumulative sums for boxcar moving average
            mv = (V[:, c] * e)
            mi = (I[:, c] * e)
            cs_v = np.concatenate(([0j], np.cumsum(mv)))
            cs_i = np.concatenate(([0j], np.cumsum(mi)))
            mean_v = (cs_v[N:] - cs_v[:-N]) / N
            mean_i = (cs_i[N:] - cs_i[:-N]) / N
            # only consider windows with mostly live samples
            badcs = np.concatenate(([0], np.cumsum(bad.astype(int))))
            live_frac = 1 - (badcs[N:] - badcs[:-N]) / N
            mag = np.minimum(np.abs(mean_v), np.abs(mean_i))
            mag[live_frac < 0.999] = -1
            # reject candidate peaks whose analysis window touches a no-data boundary
            centers = np.arange(n - N + 1) + N // 2
            a_arr = np.clip(centers - M // 2, 0, max(0, n - M))
            b_arr = a_arr + M
            bad_in_win = badcs[b_arr] - badcs[a_arr]
            mag[(a_arr < 0) | (b_arr > n) | (bad_in_win > 0)] = -1
            k = int(np.argmax(mag))
            if mag[k] <= 0:
                per_ch.append({'ok': False, 'reason': 'no valid segment'})
                continue
            center = int(centers[k])
            a = int(a_arr[k])
            b = int(b_arr[k])
            good = ~bad[a:b]
            if good.mean() < 0.999:
                per_ch.append({'ok': False, 'reason': 'segment mostly no-data'})
                continue
            tw = t[a:b]
            ew = np.exp(-2j * np.pi * f * tw)
            v = V[a:b, c] * good
            i = I[a:b, c] * good
            # remove local mean on valid samples to suppress DC leakage
            if good.any():
                v = (V[a:b, c] - V[a:b, c][good].mean()) * good
                i = (I[a:b, c] - I[a:b, c][good].mean()) * good
            sw = (hann * good).sum()
            Av = (v * hann * ew).sum() * 2 / sw
            Ai = (i * hann * ew).sum() * 2 / sw
            Zc = Av / Ai if abs(Ai) > 0 else 0j
            # residual / SNR estimate from power at the tone vs total AC variance
            v_rms = float(np.sqrt(np.mean(v[good] ** 2))) if good.any() else 0.0
            i_rms = float(np.sqrt(np.mean(i[good] ** 2))) if good.any() else 0.0
            per_ch.append({
                'ok': True,
                'time_s': center / fs,
                'window_s': [a / fs, b / fs],
                'v_peak_counts': float(abs(Av)),
                'i_peak_counts': float(abs(Ai)),
                'v_rms_all': v_rms,
                'i_rms_all': i_rms,
                'ratio_counts': float(abs(Zc)),
                'phase_deg': float(math.degrees(np.angle(Zc))),
                'z_ohm': float(abs(Zc) * ohm[c]),
                'z_complex_ohm': [float(Zc.real * ohm[c]), float(Zc.imag * ohm[c])],
            })
        out['frequencies'][str(f)] = per_ch
    json.dump(out, open(args.out, 'w'), indent=1)
    print('wrote', args.out, 'frames', n, 'duration', round(n / fs, 2))


if __name__ == '__main__':
    main()
