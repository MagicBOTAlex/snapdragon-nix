# DSP speaker protection with V/I feedback (2026-12-05, gen 94-96)

## Result
The ADSP's AudioReach speaker protection runs on the Acer with live V/I feedback
(`nixos/speaker-vi.nix`). Since gen 97 it is in botsnap's normal system
(`aspire.speakerVi.asDefault = true` in the host config); without that option it is the
`spk-protect` boot entry:
- SP RX (`0x070010E2`) in the WSA speaker graph, SP_VI (`0x070010E3`) on the WSA884x V/I
  sense stream (`WSA_CODEC_DMA_TX_0`, MultiMedia5 capture = `hw:0,4`, S32_LE 2 ch 48 kHz,
  V in the high 16 bits, I in the low 16), control link SP_VI -> SP (intent `0x08001204`).
- Both amplifiers deliver real V/I data; the DSP's coil temperature estimate reacts as
  expected (thermal-target tests below); `spkr-vi-feedback` follows PipeWire stream starts and
  stops, and mutes the speakers if V/I data goes missing.
- The kernel volume caps (WSA RX digital <= 81, PA <= 6) and the userspace high-pass/limiter
  stay. Hosts without the calibrated topology keep the Romulus topology and no VI link.

## Credit
This is a port of **x1e-speakers** by Kirill Mitrofanov
(<https://github.com/justririll/x1e-speakers>, commit 83c4f1f, GPL-2.0-only; topology m4
BSD-3-Clause from linux-msm/audioreach-topology), written for the Asus Vivobook S15 with the
same WSA884x amplifiers and SPv5 DSP modules. The design and its findings (VI channel map,
VI after playback, block packing of the VI ports, 48 kHz VI, R0/T0 param, the card-profile bus
reset) are theirs. Carried here:
- kernel patches 0001-0007 verbatim as `patches/2661`-`2667` (`From:` kept);
  0008/0009 (Windows gain, volume-limit bypass) and 0010 are not used;
- `nixos/speaker-vi/`: the V/I feedback service, `spkr-temp`, and the DT overlay, adapted
  (changes marked `[acer]`, see `nixos/speaker-vi/CREDITS`).

Patch 2665 (their 0005) supersedes our earlier 2632 (blob size fix): it sends one
`APM_CMD_SET_CFG` per param, largest packet 2248 bytes with the Acer calibration.

## Acer-specific findings
**Topology.** Built from the Acer's own ACDB (`acdb_cal_Tiguan.acdb`, SP instance `0x411A`, SP_VI
`0x4121`) with an own blob generator modelled on theirs; the base graph is byte-identical to the
Romulus topology the normal entry uses (the same T14s m4 at d6bb205), plus MultiMedia5 and the SP
modules. The file carries vendor calibration and stays outside the repo (vendor firmware tree,
`speaker-protection/X1E80100-ACER-Aspire-14-AI-SPVI-tplg.bin`). The Acer speakers are ~4 ohm
(ACDB Re 3.84 / 3.99 ohm, thermal target 90 C), not the Vivobook's ~7.5 ohm.

**Sense-gain mismatch (fixed).** Linux `wsa884x` programs VSENSE -24 dB / ISENSE 12 dB. The
Acer ACDB's V/I constants (`vsen2v` 15.17, `isen2a` 7.12, V full scale 9.8 V in
`0x08001535`) correspond to -21 dB / 6 dB. Measured: the 40 Hz pilot V/I ratio is 0.63 / 0.65
counts, 0.35x what the ACDB constants expect for a ~4 ohm coil. Unchanged, SP_VI would see the
coil resistance at 35 % and the coil at about -130 C, so thermal protection would never engage.
The topology rescales `vsen2v` x1.4125, `isen2a` x0.501 and `v_full_scale_V` x1.4125 (21.43 /
3.57 / 13.85 V: the Vivobook values, whose Linux gains are the same).

**Per-unit R0/T0.** With the rescaled constants the cold coils measure 3.790 / 3.954 ohm,
against the ACDB "safe" 4.307 ohm @ 36.5 C / 3.689 ohm @ 35.0 C: the DSP read the left coil
~6 C (too cold, protects too late) and the right one ~53 C. The topology now sends R0 = 3.790 /
3.954 ohm at T0 = 30 C (battery temperature; the coolest board sensors read 27-28 C, so the
coils are seen slightly warmer than they are, the safe side).

## Tests (all on the laptop, quiet)
| test | result |
|---|---|
| silent: graph with /dev/zero, DACs off, mutes | SP_VI + control link open, ADSP up, V/I words live (idle noise) |
| tone ladder 1 kHz, digital 41/51/61, PA 0 | V and I +10.0 dB per step on both amps, V/I ratio constant |
| thermal target 5 C, ACDB sense constants | no attenuation (coil seen far below 5 C) |
| thermal target 5 C, rescaled constants, ACDB R0 | right -12 dB (max), left released (seen ~6 C) |
| thermal target 20 C, rescaled + per-unit R0 | both -12.0 dB from the first second |
| thermal target 40 C, rescaled + per-unit R0 | both 0 dB |
| normal topology (90 C) | 0 dB, steady |
| `spkr-vi-feedback` under PipeWire, 5 plays + idle restarts | V/I started with every stream, stopped at idle, no warnings |
| boot of `spk-protect` (gen 95) and of the normal system (gen 97) | service waits for the card (~11 s), warm-up done, V/I follows playback |

Every run: amplifiers Attached, ADSP running, no APM/SoundWire errors.
Tools: `lab/tools/laptop/vi-silent-check.sh`, `lab/tools/laptop/vi-lowvol-check.sh`.

## Not done / open
- Loud or long tests (music at the caps, heating to the real target) were not run. With the
  kernel caps the real output stays well below the level the SP model assumes (the ACDB RX
  amp gain is 9.66 V at 0 dBFS, Windows' gain staging), so SP attenuates early rather than late.
- `spkr-temp` needs `aspire.speakerVi.spkrTemp` constants (host config) for degrees; raw mode
  otherwise.
- Superseded: the gen 93 stand-in test (SP_VI behind the VA mic DMA) crashed the ADSP; the
  real V/I stream does not.

## EL2 boot entry lost the wsa-vi overlay (2026-12-09)

Since the EL2 specialisation became the daily boot entry, V/I capture never
worked there: `arecord hw:0,4` EINVAL on every stream (60/60 in two days),
`spkr-vi-feedback` muted the amps (RX digital 0/81) and card-profile-toggled
on every playback start (speaker pops, KDE re-detecting the device, SoundWire
bus clashes/parity errors), and one failed profile restore left the card
`off` with no sinks. Root cause: the overlay in `speaker-vi.nix` carried
`filter = "x1p42100-acer-aspire-14-ai.dtb"`; NixOS matches overlay filters as
substrings of the DTB path, and the EL2 specialisation's DTB is
`x1p42100-acer-aspire-14-ai-el2.dtb`, so the overlay was silently skipped
(`lab/tools/laptop/vi-silent-check.sh` STAGE=static catches exactly this:
no `wsa-vi-dai-link`, `#sound-dai-cells = 0`). The Dec 05 tests ran in the
default entry where the filter matched.

Fix: drop the overlay filter (each configuration already selects exactly one
DTB via `hardware.deviceTree.filter`). Hardening in `spkr-vi-feedback.sh`:
`restart_playback()` verifies/retries the profile restore and never restores
`off` (falls back to the last live profile); `vi_failed()` backs off between
hopeless capture restarts instead of hammering the SoundWire bus; at startup
a missing wsa-vi DT link logs one ERROR and stays inert instead of
mute+toggle looping forever.
