#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build a clean-room AudioReach SP/SP_VI module-config blob for the Acer Aspire 14 AI.

The module parameter layout follows the public AudioReach SPv5 interface and the public
justririll/x1e-speakers topology tooling, but every value in the generated config is either
(a) independently measured on this laptop, or (b) a conservative algorithm constant chosen
here and documented below.  No vendor calibration data is read or embedded.

usage: sp_cleanroom.py measured.json RX_IID VI_IID > sp_cfg.m4
"""
import json
import math
import struct
import sys

CFG_TYPE = 0x01001006
SP_STATIC_CFG = 0x080011E8
SP_TRANSITION_ASP_ENABLE = 0x080011EA
SP_TRANSITION_ASP_CALIB = 0x080011EB
SP_TH_PI_DERV = 0x08001314
SP_DYNAMIC_CFG = 0x08001532
SP_VI_STATIC_CFG = 0x080011F6
SP_VI_GENERIC_A = 0x080011C2
SP_VI_ALGO_CONST = 0x08001364
SP_VI_MAX_RATED_TEMP = 0x08001510
SP_TH_VI_DYNAMIC_CFG = 0x08001535
SP_TH_VI_R0T0_CFG = 0x080011F5

Q30 = 1 << 30


def qn(v, n):
    return int(round(v * (1 << n)))


def biquad_hpf(fs, fc, q):
    """RBJ 2nd-order high-pass, normalised a0=1; returns b0,b1,b2,a1,a2."""
    w0 = 2 * math.pi * fc / fs
    alpha = math.sin(w0) / (2 * q)
    c = math.cos(w0)
    a0 = 1 + alpha
    b0 = (1 + c) / 2 / a0
    b1 = -(1 + c) / a0
    b2 = (1 + c) / 2 / a0
    a1 = -2 * c / a0
    a2 = (1 - alpha) / a0
    return b0, b1, b2, a1, a2


def _coeff_arrays(stages, sections):
    assert 0 <= stages <= 5 and len(sections) == stages
    num = [0] * 15
    den = [0] * 10
    numq = [0] * 5
    denq = [0] * 5
    for s, (b0, b1, b2, a1, a2) in enumerate(sections):
        num[3 * s:3 * s + 3] = [qn(b0, 30), qn(b1, 30), qn(b2, 30)]
        den[2 * s:2 * s + 2] = [qn(a1, 30), qn(a2, 30)]
        numq[s] = 1
        denq[s] = 1
    return num, den, numq, denq


def nch_filt_cfg(stages, sections):
    """RX notch/HPF config (120 bytes, no numCh/stages header)."""
    num, den, numq, denq = _coeff_arrays(stages, sections)
    return struct.pack('<15i10i5h5h', *num, *den, *numq, *denq)


def filt_cfg(fs, stages, sections):
    """TDF2-style filter config (124 bytes)."""
    num, den, numq, denq = _coeff_arrays(stages, sections)
    return struct.pack('<hh15i10i5h5h', 1, stages, *num, *den, *numq, *denq)


def hpf_cfg(fs, fc=80.0):
    b0, b1, b2, a1, a2 = biquad_hpf(fs, fc, 1 / math.sqrt(2))
    return nch_filt_cfg(1, [(b0, b1, b2, a1, a2)])


def band_split_cfgs(fs, fc=2000.0):
    """Complementary all-pass phase splitter: even = 1st-order allpass, odd = identity.

    (even +/- odd)/2 are first-order low/high bands crossing at fc.  This is our own
    simple network, not vendor calibration data.
    """
    p = (1 - math.tan(math.pi * fc / fs)) / (1 + math.tan(math.pi * fc / fs))
    even = filt_cfg(fs, 1, [(-p, 1.0, 0.0, -p, 0.0)])
    odd = filt_cfg(fs, 1, [(1.0, 0.0, 0.0, 0.0, 0.0)])
    return even, odd


def pack_static_cfg(features=0b011):
    fields8 = [48000, 16, 2, 1, features, 0, 1000, 1]
    # temp_loop_dly_ms, pow_est_smooth_flag, pt_lvl_switch_en, pt_masking_delay_ms
    mid = struct.pack('<hhHH', 20, 1, 1, 13)
    last = [qn(0.0005, 27), 8, qn(1.0, 27), 4, 0, 2000, 40]
    return struct.pack('<8I', *fields8) + mid + struct.pack('<7i', *last)


def pack_dynamic_cfg(m, fs=48000):
    notch = hpf_cfg(fs, 80.0)
    hdr = [
        1,                  # link_all_channels_gain
        2,                  # temp_control_mthd
        qn(50.0, 6),        # temp_nominal_q6
        qn(-30.0, 6),       # temp_min_q6
        qn(200.0, 6),       # temp_max_q6
        qn(64.0, 6),        # temp_max_chg_sec_q6
        qn(0.0031, 31),     # temp_smoothing_factor_q31
        qn(-12.0, 7),       # max_attenuation_db_q7
        32767,              # attack_gain_smoothing_factor
        32767,              # release_gain_smoothing_factor
        qn(1.0, 6),         # temp_dead_zone_q6
        qn(1.0, 15),        # dead_zone_scaling_q15
        0,                  # clip_time_out_ms
        300000,             # vbat_time_out_ms
        1,                  # link_all_channels_ex_gain
        1000,               # max_release_time_ms
        0,                  # dyn_proc_type
        qn(900.0, 20),      # dyn_proc_fc_q20
        qn(4.5, 24),        # dyn_proc_Q_q24
        qn(-12.0, 23),      # dyn_proc_threshold_dBq23
        qn(100.0, 24),      # dyn_proc_ratio_q24
        qn(1.0, 27),        # dyn_proc_makeup_gain_q27
        10,                 # dyn_proc_attack_time_ms
        100,                # dyn_proc_release_time_ms
        1,                  # dyn_proc_auto_release_flag
        0,                  # lfsn_type
        qn(700.0, 20),      # lfsn_fc_q20
        qn(3.0, 24),        # lfsn_Q_q24
        qn(0.5012, 27),     # lfsn_min_gain_q27
        10,                 # lfsn_attack_time_ms
        100,                # lfsn_release_time_ms
        1,                  # lfsn_auto_release_flag
        0,                  # exc_ctrl_attack_time_ms
        100,                # exc_ctrl_release_time_ms
        0,                  # exc_ctrl_auto_release_flag
        qn(0.2506, 27),     # exc_ctrl_min_gain_q27
        0,                  # pow_lim_enable_flag
        0,                  # limiter_attack_time_ms
        100,                # limiter_release_time_ms
        0,                  # limiter_auto_release_flag
        len(m['speakers']), # num_ch
    ]
    assert len(hdr) == 41
    out = notch + struct.pack('<41i', *hdr)

    for spk in m['speakers']:
        th = [
            2621,               # pi_scale_u16q18 (~0.01)
            64880,              # rx_scale_u16q16 (~0.99)
            qn(spk['R0_ohm'], 8),          # r_spk_coil_q8
            qn(m['amp_full_scale_v'], 10),
            qn(40.0, 6),        # thermal_resistance_q6
            qn(2.0, 10),        # thermal_time_constant_low_q10
            qn(8.0, 10),        # thermal_time_constant_high_q10
            qn(m.get('temp_target_c', 75.0), 6),
            qn(1.0, 12),        # pi_ctrl_prop_value_q12
            qn(0.5, 12),        # pi_ctrl_intg_value_q12
        ]
        out += struct.pack('<10i', *th)

    even, odd = band_split_cfgs(fs, 2000.0)
    for spk in m['speakers']:
        ex = [
            qn(m['amp_full_scale_v'], 24),  # amp_gain_q24 (conservative upper bound)
            qn(0.007071, 27),               # ptone_excursion_mm_q27
            qn(0.04, 27),                   # dc_excursion_mm_q27
            qn(m.get('xmax_mm', 0.25), 27),
            qn(0.9, 27),                    # max_amplitude_q27
            qn(m.get('max_power_w', 4.0), 27),
            0,                              # trace_resistance_rx_q24
            qn(1.0, 27),                    # exc_model_tuning_factor_q27
            qn(spk['Re_ohm'], 24),
            qn(spk['Bl'], 24),
            qn(spk['Mms_g'], 24),
            qn(spk['Rms_kg_s'], 24),
            qn(spk['Kms_N_mm'], 24),
            qn(spk['Qms'], 24),
            qn(spk['Fres_hz'], 20),
            qn(6.3, 24),                    # dc_sensitivity_Vmm_q24
        ]
        out += struct.pack('<16i', *ex) + even + odd

    assert len(out) == 988, len(out)
    return out


def pack_vi_static():
    fields = [2, 48000, 40, 1000, 1, 0, 0, 8, 0, 0, 200]
    return struct.pack('<11I', *fields)


def pack_th_vi(m):
    out = struct.pack('<I', len(m['speakers']))
    for i, spk in enumerate(m['speakers']):
        out += struct.pack(
            '<iIihhhHHhHHHh',
            qn(spk['R0_ohm'], 24),          # r0_safe_ohm
            2621,                           # pilot_tone_scale_q18 (~1% FS)
            0,                              # trace_resistance_ohm
            qn(spk['R0_ohm'], 8),           # r_spk_coil_typ_ohm
            qn(2.0, 10),                    # r_spk_coil_open_factor
            qn(m['v_full_scale_v'][i], 10),
            qn(1 / 0.00393, 7),             # resistivity_inv_alpha (copper)
            0x4286,                         # dT_dR_ratio_raw (copper constant)
            qn(spk['T0_c'], 6),
            qn(m['vsen2v'][i], 11),
            qn(m['isen2a'][i], 11),
            qn(0.25, 16),                   # v_pilot_thsd
            0)
    for spk in m['speakers']:
        out += struct.pack('<iiiHhhh',
                           200,      # wait_time_ms
                           2000,     # cali_time_ms
                           100,      # vi_wait_time_ms
                           0,        # r0_under_est_fac
                           qn(1.5, 10),
                           0,
                           qn(50.0, 6))
    assert len(out) == 4 + 52 * len(m['speakers'])
    return out


def pack_r0t0(m):
    out = struct.pack('<I', len(m['speakers']))
    for spk in m['speakers']:
        out += struct.pack('<ihh', qn(spk['R0_ohm'], 24), qn(spk['T0_c'], 6), 0)
    return out


def blob(params, iid):
    body = b''
    for pid, data in params:
        body += struct.pack('<IIII', iid, pid, len(data), 0) + data
        body += b'\0' * (-len(data) % 8)
    return struct.pack('<IIII', 16 + len(body), CFG_TYPE, 0, 0) + body


def m4_bytes(name, b):
    return "define(`%s', `%s') dnl\n" % (name, ','.join('0x%02x' % x for x in b))


def main():
    m = json.load(open(sys.argv[1]))
    rx_iid, vi_iid = int(sys.argv[2], 0), int(sys.argv[3], 0)
    rx_params = [
        (SP_STATIC_CFG, pack_static_cfg(int(m.get('features', 0b011)))),
        (SP_TRANSITION_ASP_ENABLE, struct.pack('<I', 0)),
        (SP_TRANSITION_ASP_CALIB, struct.pack('<III', qn(0.9, 31), 2000, 1000)),
        (SP_TH_PI_DERV, struct.pack('<I2i', 2, qn(0.17, 12), qn(0.17, 12))),
        (SP_DYNAMIC_CFG, pack_dynamic_cfg(m)),
    ]
    # The legacy 520-byte per-speaker VI excursion struct is deliberately not sent:
    # it contains vendor/complex model coefficients we do not need for thermal protection
    # and excursion control in SP RX, and the VI excursion tuning flag is off.
    vi_params = [
        (SP_VI_GENERIC_A, struct.pack('<I', 0)),
        (SP_VI_STATIC_CFG, pack_vi_static()),
        # Fixed VI algorithm constants (dimensionless; [0, 1.0, 3.0] in Q27).
        (SP_VI_ALGO_CONST, struct.pack('<III', 0, 1 << 27, 3 << 27)),
        (SP_VI_MAX_RATED_TEMP, struct.pack('<I2i', 2,
                                           qn(m.get('max_temp_c', 90.0), 6),
                                           qn(m.get('max_temp_c', 90.0), 6))),
        (SP_TH_VI_DYNAMIC_CFG, pack_th_vi(m)),
        (SP_TH_VI_R0T0_CFG, pack_r0t0(m)),
    ]
    rx, vi = blob(rx_params, rx_iid), blob(vi_params, vi_iid)
    sys.stdout.write('dnl generated by sp_cleanroom.py from independent measurements\n')
    sys.stdout.write(m4_bytes('SP_RX_CFG_BYTES', rx))
    sys.stdout.write(m4_bytes('SP_VI_CFG_BYTES', vi))
    sys.stderr.write('RX %d params %d bytes, VI %d params %d bytes\n'
                     % (len(rx_params), len(rx), len(vi_params), len(vi)))


if __name__ == '__main__':
    main()
