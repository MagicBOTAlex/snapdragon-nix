# Clean-room speaker protection topology (Acer Aspire 14 AI, X1P42100)

This directory builds the DSP speaker-protection topology for the Acer Aspire 14 AI
from:

- the public `audioreach-topology` m4 sources (linux-msm, BSD-3-Clause, commit `d6bb205`),
- the public `justririll/x1e-speakers` topology/m4 structure (BSD-3-Clause),
- the 3-channel internal-mic change already used on this laptop, and
- **independently measured values for this laptop's speakers and V/I sense path**.

No vendor calibration data is read or embedded. `sp_cleanroom.py` generates the SP RX /
SP_VI module config from `measured.json` and the conservative protection defaults below;
everything else is public topology code.

## Measured speaker parameters

`measure_vi.py` drives the WSA884x V/I feedback capture (`hw:0,4`, S32_LE, 48 kHz,
2 channels, V in bits 31..16, I in bits 15..0) while playing one quiet tone per frequency.
A filled frequency sweep was captured at:

- WSA RX digital volume `81` (-3 dB), PA volume `0` (-9 dB), tone `-15 dBFS` per frequency,
- frequencies 30 Hz .. 8 kHz, 0.6 s tone / 0.2 s gap.

`fit_ts.py` fits the lumped electro-mechanical model

```
Z(f) = Re + j*w*Le + Bl^2 / (Rms + j*(w*Mms - Kms/w))
```

to the complex impedance for each speaker. Results (`fitted-ts.json`):

| | left | right |
|---|---:|---:|
| Re / R0 | 3.938 Ω | 4.079 Ω |
| Le | 0.0061 mH | 0.0058 mH |
| Bl | 0.725 | 0.692 |
| Mms | 0.1595 g | 0.1484 g |
| Rms | 0.2742 kg/s | 0.2643 kg/s |
| Kms | 4.664 N/mm | 4.311 N/mm |
| Fres | 860.6 Hz | 857.8 Hz |
| Qms | 3.15 | 3.03 |

The sweep was taken near idle/room temperature. `measured.json` uses a conservative cold
reference `T0 = 35 °C` with the fitted `Re` as `R0`, so the thermal estimator sees the coils
warmer rather than colder.

The V/I sense scale constants (`vsen2v`, `isen2a`, `v_full_scale_v`) are the Linux WSA884x
gain scaling used for this hardware; they were checked against the measured impedance and
the known cold coil resistance. `measurement-sweep.json` contains the analyzed complex
impedance points.

## Conservative protection defaults

Values not taken from measurements are chosen conservatively in `sp_cleanroom.py`:

- thermal target **75 °C**, max rated **90 °C**, thermal resistance **40 °C/W**,
  thermal time constants **2 s / 8 s**, PI prop/integral 1.0 / 0.5,
- max attenuation **-12 dB**, both channels linked,
- excursion limit **Xmax 0.25 mm**, DC excursion 0.04 mm, max power 4 W,
- speaker input high-pass: own 80 Hz 2nd-order Butterworth,
- excursion band splitter: own 2 kHz complementary all-pass pair,
- **no** vendor battery/power-limiter (CPS) tuning tables,
- **no** legacy 520-byte per-speaker VI excursion model struct (not needed for the
  SP RX excursion model and the VI thermal/feedback path; it contains vendor model data).

The generated config enables the thermal + excursion + pilot features in SP RX
(`features = 7`) and sends SP_VI static/thermal/rated-temperature/R0-T0 parameters only.
The VI channel map is supplied by the kernel (`[2,1,4,3]`).

## Build

```sh
cd nixos/speaker-vi/cleanroom
./build.sh /tmp/cleanroom-tplg.bin measured.json
```

Dependencies: `git`, `python3`, `m4`, `alsatplg`; the script clones
`audioreach-topology` at `d6bb205` unless `AR=/path/to/checkout` is set.

Install as the machine topology (the same name the Acer machine driver requests):

```
qcom/x1e80100/X1E80100-ACER-Aspire-14-AI-tplg.bin
```

The existing `aspire.speakerVi` module consumes that file from the private firmware tree;
nothing in this directory depends on any vendor file. Because that private firmware tree is
outside the flake, build the NixOS host with `--impure` (otherwise pure flake evaluation
cannot see the firmware-backup directory and silently drops the opt-in topology/service).

## Verification and known limitation

On the laptop this clean-room topology was loaded live by pointing
`firmware_class.path` at a temporary firmware directory and unbinding/rebinding
`snd-x1e80100`. With a 1 kHz tone:

- V/I feedback is clean at 1 kHz (not doubled), correlation ~0.98,
- the SP RX 40 Hz pilot is present (~23 counts peak),
- output level and V/I correlation match the previous working topology,
- ADSP stays attached, no APM errors, and PipeWire's protected sink and
  `spkr-vi-feedback` work.

Known limitation: after loading this topology, a hot **unbind/rebind of the
`snd-x1e80100` card driver** can leave the ADSP APM buffer pool exhausted so the next card
bind fails (`Audio Start: Buffer Allocation failed`) until the ADSP is reset by reboot. Normal
boot-time loading and PipeWire card-profile off/on work; use a reboot when changing the
topology file.

## Credits / licenses

- Topology m4: Linaro / linux-msm `audioreach-topology` (BSD-3-Clause); SP RX/VI m4
  structure adapted from `justririll/x1e-speakers` topology (BSD-3-Clause).
- Python tools and generator: GPL-2.0-only, ours.
- Measurement values and defaults: independently obtained on this unit.
