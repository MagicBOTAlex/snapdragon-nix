#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Fit a lumped electro-mechanical Thiele-Small model to measured complex impedance.

usage: fit_ts.py measure.json OUT.json [--speaker 0|1] [--ohm 6.007,6.036]

Model: Z(f) = Re + j*w*Le + Bl^2 / (Rms + j*(w*Mms - Kms/w))
Optionally includes a skin-effect series branch L2||R2 if --branch is passed.
"""
import argparse
import json
import math
import sys

import numpy as np


def model_z(x, f, branch=False):
    if branch:
        Re, Le, L2, R2, Bl, Mms, Rms, Kms = x
    else:
        Re, Le, Bl, Mms, Rms, Kms = x
        L2 = R2 = 0.0
    w = 2 * np.pi * f
    Zm = Bl ** 2 / (Rms + 1j * (w * Mms - Kms / w))
    Ze = Re + 1j * w * Le
    if branch:
        Ze = Ze + (1j * w * L2 * R2) / (R2 + 1j * w * L2)
    return Ze + Zm


def lm_fit(f, Z, branch=False, max_iter=200):
    # initial estimates from the measured curve
    f = np.asarray(f, dtype=float)
    Z = np.asarray(Z, dtype=complex)
    Re0 = max(0.1, float(np.median(Z[:max(2, len(Z)//5)].real)))
    Zmag = np.abs(Z)
    fp = float(f[int(np.argmax(Zmag))])
    M0 = 0.15e-3
    K0 = M0 * (2 * math.pi * fp) ** 2
    Rms0 = max(0.01, 2 * math.pi * fp * M0 / 4.0)
    x0 = np.array([Re0, 20e-6, 0.8, M0, Rms0, K0]) if not branch else \
         np.array([Re0, 20e-6, 4e-6, 0.05, 0.8, M0, Rms0, K0])
    # work in log space for positive parameters
    logx = np.log(x0)

    def res(lx):
        x = np.exp(lx)
        Zm = model_z(x, f, branch)
        r = np.concatenate([(Zm.real - Z.real), (Zm.imag - Z.imag)])
        return r

    r = res(logx)
    lam = 1e-3
    for it in range(max_iter):
        J = np.zeros((len(r), len(logx)))
        for j in range(len(logx)):
            d = np.zeros_like(logx)
            d[j] = 1e-6
            J[:, j] = (res(logx + d) - r) / 1e-6
        # scale columns by parameter? log derivatives already relative
        A = J.T @ J
        g = J.T @ r
        try:
            step = np.linalg.solve(A + lam * np.diag(np.diag(A) + 1e-12), -g)
        except np.linalg.LinAlgError:
            lam *= 10
            continue
        new = logx + step
        rn = res(new)
        if np.dot(rn, rn) < np.dot(r, r):
            logx = new
            r = rn
            lam = max(1e-9, lam * 0.3)
            if np.linalg.norm(step) < 1e-10:
                break
        else:
            lam *= 3
    x = np.exp(logx)
    return x, float(np.sqrt(np.mean(r ** 2)))


def fit_speaker(data, ch, branch=False):
    ohm = data['ohm_per_count'][ch]
    f, Z = [], []
    for fs, arr in data['frequencies'].items():
        if ch >= len(arr) or not arr[ch].get('ok'):
            continue
        zc = arr[ch]['z_complex_ohm']
        f.append(float(fs))
        Z.append(zc[0] + 1j * zc[1])
    order = np.argsort(f)
    f = np.array(f)[order]
    Z = np.array(Z)[order]
    x, rms = lm_fit(f, Z, branch)
    if branch:
        Re, Le, L2, R2, Bl, Mms, Rms, Kms = x
    else:
        Re, Le, Bl, Mms, Rms, Kms = x
        L2 = R2 = 0.0
    Fres = 1 / (2 * math.pi) * math.sqrt(Kms / Mms)
    Qms = math.sqrt(Kms * Mms) / Rms
    return {
        'Re_ohm': float(Re),
        'Le_mH': float(Le * 1e3),
        'L2_mH': float(L2 * 1e3),
        'R2_ohm': float(R2),
        'Bl': float(Bl),
        'Mms_g': float(Mms * 1e3),
        'Rms_kg_s': float(Rms),
        'Kms_N_mm': float(Kms / 1e3),
        'Fres_hz': float(Fres),
        'Qms': float(Qms),
        'fit_rms_ohm': rms,
        'n_freqs': int(len(f)),
        'freqs': [float(v) for v in f],
        'measured_real': [float(v) for v in Z.real],
        'measured_imag': [float(v) for v in Z.imag],
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('measure')
    ap.add_argument('out')
    ap.add_argument('--branch', action='store_true')
    args = ap.parse_args()
    data = json.load(open(args.measure))
    out = {'source': args.measure, 'branch': args.branch, 'speakers': []}
    for ch in range(2):
        out['speakers'].append(fit_speaker(data, ch, args.branch))
    json.dump(out, open(args.out, 'w'), indent=1)
    for i, s in enumerate(out['speakers']):
        print('ch', i, 'Re', round(s['Re_ohm'], 3), 'Le_mH', round(s['Le_mH'], 4),
              'Bl', round(s['Bl'], 3), 'Mms_g', round(s['Mms_g'], 4),
              'Rms', round(s['Rms_kg_s'], 4), 'Kms', round(s['Kms_N_mm'], 3),
              'Fres', round(s['Fres_hz'], 1), 'Qms', round(s['Qms'], 2),
              'rms', round(s['fit_rms_ohm'], 3))


if __name__ == '__main__':
    main()
