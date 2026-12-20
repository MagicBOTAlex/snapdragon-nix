# mics3 test — 2.4 MHz DMIC clock (2026-12-03, gen22)

One-shot boot of branch `fix/mics3` @ `90683a7`
(toplevel `c3a23849…`). DT-only change:
`qcom,dmic-sample-rate = <2400000>`, live-verified at
`/proc/device-tree/…/qcom,dmic-sample-rate` = `0x249f00` (2,400,000).
Sweep of 8 quiet captures (`../snapdragon-nix-wt/mics3/tools/mics2/*.wav`),
analysed with `ana.py` / `spec.py` (see `notes/HANDOFF-mics.md` for method).

## Captures (quiet, key pairs)

| Pair | ch0 RMS | ch1 RMS | corr 1–4k / 4–16k | Note |
|---|---|---|---|---|
| DMIC1 / DMIC3 | −47.1 dB | −43.8 dB | −0.063 / −0.011 | decorrelated, plausible levels — not the old flat −4.7 dBFS garbage; identity unproven |
| DMIC2 / DMIC3 (q06/q07) | −41.5 dB | −41.5 dB | 1.000 / 1.000 | identical signals, lid-pair collapse persists exactly |

Spec: the 11.4 kHz tone **persists** — 24.3 dB peak on DMIC3 at
11.44–11.47 kHz, ~32 dB above DMIC0 (previously ~11.15 kHz at 4.8 MHz,
so it shifted rather than disappearing).

## Verdict

**FAIL for 2.4 MHz** as the fix for the tone + lid-pair collapse: the tone
is still there and DMIC2 ≡ DMIC3 is unchanged. DMIC1 decorrelating from
DMIC3 is suggestive but not yet a proven real mic — needs a tap/speech
test. The pure clock hypothesis for the tone is falsified (tone moved
11.15 → 11.45 kHz instead of vanishing).
