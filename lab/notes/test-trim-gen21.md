# Trim regression test — gen21 (2026-12-03)

One-shot boot of the trimmed system, generation 21
`toplevel /nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-…-nixos-system-botsnap-26.11.20260920.44a9189`
(kernel `aspire14-trim`; baseline non-trim toplevel `i1v1446p…`).
Regression: **12/12 passed, 0 failed units**. Promotion to default is
being promoted separately — this test does **not** make it the default.

## Checks

| # | Check | Result | Evidence |
|---|---|---|---|
| 1 | Boot / failed units | PASS | `systemctl --failed`: 0 units |
| 2 | Wi-Fi | PASS | −40 dBm, ping OK |
| 3 | Bluetooth | PASS | powered, LE scan |
| 4 | ALSA | PASS | card `X1E80100-ACER-Aspire-14-AI` present |
| 5 | EC hwmon / fans | PASS | `acer_aspire_ec` live; idle fan1 5800 / fan2 6000 rpm; under 8× `yes` load fan1 5400 rpm within 15 s (`stress-ng` not on PATH, `yes` fallback used) |
| 6 | Webcam | PASS | `ov05c10`, `cam -l` |
| 7 | Iris video | PASS | `video0` = decoder, `video1` = encoder |
| 8 | NPU | PASS | `fastrpc_test` 2/3 (`libhap_example` 0x4e, known EL1 failure) |
| 9 | Battery / charge limit | PASS | `upower` `charge-threshold-supported: yes`, end 80 % |
| 10 | Keyboard HID | PASS | `hid_acer_aspire_kbd` bound |
| 11 | Sleep | PASS | `mem_sleep` `[s2idle]` |
| 12 | EL2 entries | PASS | EL2 entries present (not booted) for gens 19 / 20 / 21 |

Static check re-run on the integration build: `tools/kernel-trim/check-modules.py`
RESULT OK — 5,778 → 4,527 `.ko`; 206 loaded / 85 must-have / 64 DT-bound,
all 0 missing; kernel derivation bit-identical pre/post merge.

Verdict: **regression passed, promotion pending** (in progress elsewhere).
