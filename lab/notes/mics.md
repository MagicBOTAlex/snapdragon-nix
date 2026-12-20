# Internal microphones (and speaker defaults) on the Aspire 14 AI

_2026-12-02, live on botsnap (gen 10, kernel 7.3.3, 2513 DT), branch `fix/mics`._
Labels: **[V]** measured or read, **[I]** inferred.

## TL;DR

- The VA macro has two DMIC data lines:
  - `dmic01`: clk lpass gpio6, data gpio7. It carries DMIC0 on the rising edge and DMIC1 on the falling edge.
  - `dmic23`: clk gpio8, data gpio9. It carries DMIC2 and DMIC3.
- What each line gives today:
  - **DMIC0** is a real mic. **[V]**
  - **DMIC1** is empty: nothing drives that half of the line, so it reads full-scale white noise. **[V]**
  - **DMIC2/DMIC3** read zero only because 2513 never muxed their pins (only `dmic01_default`). **[V]**
- Today's UCM (T14s) records DMIC0 + DMIC1, i.e. one real mic plus -5 dBFS white noise. Any mono mix is hiss.
- Fix on `fix/mics`, build-verified, not deployed:
  - DT: add `dmic23_default`, and power DMIC2/3 (plus the vdd-micb rail for all DMICs)
  - UCM: Mic = **DMIC2 (FL) + DMIC3 (FR)**, the likely lid pair **[I]**
  - speaker defaults tidied (see "Speaker defaults" below).
- The earlier observations ("exact zeros", "a bit-identical copy of playback in both channels") didn't reproduce in this session. **[V]**
  - The UCM Mic `DisableSequence` sets `VA DMIC MUX0/1 = ZERO` and `VA_DEC Volume 0`. So whenever the Mic UCM device is inactive, hw:0,3 returns exact zeros. That's the likely source of the zeros. **[I]**
  - A "copy of playback that tracks the playback volume" sounds like a sink monitor being recorded. Nothing in the VA path can carry playback:
    - `WSA RX_MIX EC0/EC1_MUX` = ZERO
    - `WSA_AIF_VI` mixers off
    - `VA DEC0-3 MUX` = VA_DMIC
    - only `VA_AIF1_CAP` DEC0/1 on
    - MultiMedia4 is fed only by VA_CODEC_DMA_TX_0.
  - With PipeWire's source (pw-record on `alsa_input…HiFi__Mic__source`), I got the same as with raw arecord: ch0 = DMIC0 real, ch1 = DMIC1 noise. **[V]**

## Measurements **[V]**

Captures were 48 kHz S16 stereo on hw:0,3 (arecord as root, PipeWire not holding it), with `VA_DEC0/1 Volume 100`.
The VA DMIC MUXes were swept. RMS is after skipping 100 ms:

| MUX0 / MUX1 | ch0 | ch1 |
|---|---|---|
| DMIC0 / DMIC1 | -55 … -57 dBFS, ~700 distinct values, real noise | **-4.7 dBFS, 13 % clipped, flat spectrum 20 Hz-24 kHz** |
| DMIC1 / DMIC0 | -4.7 dBFS noise | -41 dBFS (room) |
| DMIC0 / ZERO, DMIC2, DMIC3 | -56 dBFS | exact 0 (ZERO, or DMIC2/3 with unmuxed pins) |
| DMIC2 / DMIC3, DMIC3 / DMIC2 | exact 0 | exact 0 |

- **DMIC1 is white noise.** Random PDM bits decimate to about -5 dBFS of white noise. No mic drives the falling-edge slot of gpio7.
- **DMIC0 is acoustic.**
  - Test: a 5.7 s espeak-ng speech clip through **Speakers (protected) at 0.30**, while recording.
  - DMIC0's 300-3400 Hz band rose from about -70 dBFS to -52 … -60 dBFS for exactly the clip's duration, then fell back.
  - Its spectrum looks like a room: most energy below 300 Hz, falling about 20 dB toward 8 kHz.
- **Running state while capturing:**
  - DAPM: `VA DMIC0/1` On, `VA_MCLK` On, WCD `MIC BIAS1` and `VA MIC BIAS1` On, `MIC BIAS3` Off.
  - The VA `vdd-micb` supply widget is **Off**, because 2513 has no route to it. So `vreg_l1b_1p8` has 0 APPS users.
  - `/sys/kernel/debug/gpio` lpass: gpio6 out (clock), gpio7 in, gpio8/9 in with pull-down (not muxed).
  - The running DT has `pinctrl-0 = <&dmic01_default>` only, and `qcom,dmic-sample-rate = 4800000`.

## Which DMICs are real

| Line | Verdict |
|---|---|
| DMIC0 | real mic **[V]** |
| DMIC1 | no mic **[V]** |
| DMIC2, DMIC3 | untestable without the DT change; most likely the lid pair **[I]** |

Reasoning for DMIC2/3:
- Windows captures 4 DMIC lanes and uses lanes 1, 3 and 0 as mic0, mic1 and mic2; lane 2 is unused.
- One lane is empty, and Linux has exactly one empty DMIC (DMIC1). So the three mics are DMIC0, DMIC2 and DMIC3.
- That fits an interleaved decimator order: lane0 = DMIC0, lane1 = DMIC2, lane2 = DMIC1 (empty), lane3 = DMIC3.
- That makes:
  - mic2, the far deck/palm-rest mic, = **DMIC0**
  - the 66 mm lid pair mic0 (y = -33 mm) / mic1 (y = +33 mm) = **DMIC2 / DMIC3**.
- The two lid mics then share one data line (L/R select), which is the usual design.

Mic power is unknown **[I]**:
- DMIC0 works with only WCD MIC BIAS1 enabled (L1B has no APPS vote).
- Windows votes LDO1_B (= `vreg_l1b_1p8`, the VA `vdd-micb`).
- The Acer Swift 14 DT powers DMIC0/1 from MIC BIAS3 and DMIC2/3 from MIC BIAS1.
- So the DT powers DMIC2/3 from MIC BIAS1 + MIC BIAS3, and all DMICs from vdd-micb.
  These are 1.8 V mic rails that DAPM switches on only while the mics are in use.

## The fix (branch `fix/mics`)

- `dts/aspire14-dmic.dtsi`, appended to the A14 DTS in `flake.nix`'s `aspire-dtb` postPatch:
  - `&lpass_vamacro { pinctrl-0 = <&dmic01_default>, <&dmic23_default>; }`
  - `sound { audio-routing }` is the 2513 list plus these routes:
    - `VA DMIC2/3` → `MIC BIAS1` / `VA MIC BIAS1` / `MIC BIAS3` / `VA MIC BIAS3`
    - `VA DMIC0-3` → `vdd-micb`.
  - It's DTB-only, so the kernel doesn't rebuild (same `linux-…-7.3.3` Image as gen 8/10).
- `aspire14.nix` `ucmConf`: the DMI regex now points to Acer-specific files. They're generated from the T14s ones by sed with `grep -q` guards, so the build fails if upstream changes them.
  - `Qualcomm/x1e80100/Acer-Aspire-AI.conf`: LENOVO-T14s.conf with the HiFi file swapped.
  - `Acer-Aspire-AI-HiFi.conf`:
    - Mic device uses `Acer-Aspire-AI-MicEnableSeq.conf`: `VA DMIC MUX0 = DMIC2`, `MUX1 = DMIC3`, DEC0/1 Volume 100.
    - Speaker device uses `Acer-Aspire-AI-SpeakerSeq.conf`, with PA Volume 6.
    - The Speaker device has no `PlaybackMixer`/`PlaybackMixerElem`.
  - Checked on the laptop with a /tmp copy: `alsaucm list _verbs` → HiFi, `list _devices/HiFi` → Speaker, Headphones, Headset, Mic, HDMI0-2. Speaker has no mixer elem. No sequences ran.
- The A16 (`Venue_SX1`) also matches the regex. Its mic wiring is unverified; it probably shares the board design. **[I]**

### Third mic / 4 channels (note only)
Romulus topology's MultiMedia4 caps capture at 1-2 ch. Getting DMIC0 (the deck mic) as well needs a topology with 3-4 VA channels:
- 3 mics: DEC0-2 = DMIC2, DMIC3, DMIC0
- 4 ch: plus DEC3.

A 2-mic in-plane pair already gives a usable stereo/mono mic. The third mic only matters for Fluence-style front/back rejection, which Linux doesn't have.

## Speaker defaults (same branch)

The chain under "Speakers (protected)":

```
protected sink volume (the only user control)
  -> 150 Hz 4th-order HP
  -> limiter -3 dBFS (was -6)
  -> raw sink (software volume locked at 1.0, hidden)
  -> WSA RX0/1 digital 81 (-3 dB, kernel cap)
  -> SpkrLeft/Right PA 6 (0 dB, kernel cap)
```

- **PA Volume 6** in the UCM SpeakerSeq (was 12).
  - 12 (+9 dB) is above the kernel cap, so the cset can't apply as written.
  - The PA then ended up wherever PipeWire's hardware-volume mapping put it: 1 (-7.5 dB) at sink 0.40.
  - 6 = 0 dB is the highest level the kernel allows "until we have active speaker protection" (x1e80100.c).
  - It's what the user listened to and asked to keep, with the -3 dBFS limiter and the 150 Hz HP in front.
  - Don't go higher without real speaker protection.
- **No hardware volume on the speaker port**: no `PlaybackMixerElem`. PA stays at the UCM's 6, and the raw sink's volume is software.
- WirePlumber fragment `52-aspire-speaker-protect` (speaker-protect.nix):
  - **The filter-chain moved into WirePlumber's `node.software-dsp`**: `create-filter` with `filter-graph` = the old module args, and `hide-parent = true`.
    - It's loaded when the raw speaker sink appears and freed with it.
    - Every non-WirePlumber client (pipewire-pulse, Plasma, pavucontrol, **also wpctl**) gets permission `-` on the raw sink, so users only see "Speakers (protected)".
    - `node.software-dsp` is enabled in the `main` profile (it's off by default).
    - WirePlumber loads `module-rt`, so the filter's data thread is still realtime. LADSPA_PATH reaches WirePlumber via `extraLadspaPackages` (NixOS sets it for both daemons).
    - Why not hide-parent alone: the script only clears its hidden-id list when it also loaded a filter. A filterless hide would leave stale (reusable) global ids hidden after the sink is re-created.
  - Raw sink rule: `channelmix.lock-volumes = true`, so volume and mute changes are ignored and it stays at 1.0. Also `priority.session = 100` and description "Speakers (raw, fixed gain)".
  - Protected sink initial volume 0.85 (`node.param.Props channelVolumes = 0.614` = 0.85³). This only applies when WirePlumber has no stored volume. Today's stored value (`stream-properties`, keyed by media.name "Speakers (protected)") wins.

A/B measured live 2026-12-02. The level is the digital signal at the raw sink (post limiter, pre WSA): speech clip, source peak -1.9 dBFS, PA 6, raw 1.0, monitor recording.

| protected vol / limit | peak | loudest 100 ms |
|---|---|---|
| 0.75 / -6 dBFS | -9.0 dBFS | -21.4 dBFS |
| 1.00 / -6 dBFS | -6.0 (limiting) | -14.9 |
| 1.00 / -3 dBFS | -3.0 (limiting) | -13.5 |

## Test steps for the user (after deploying fix/mics)

0. Check the speaker state.
   - `wpctl status` (as the desktop user) should list **only** "Speakers (protected)" (plus HDMI) under Sinks.
   - `amixer -c0 cget name='SpkrLeft PA Volume'` → 6.
   - Play something; the volume slider should work as before.
1. Check the mic route.
   - `amixer -c0 cget name='VA DMIC MUX0'` → DMIC2 and `MUX1` → DMIC3 while something records.
   - `journalctl -k | grep -i -E 'va_macro|dmic|pinctrl'` should show no errors.
2. Noise floor: record 5 s in a quiet room.
   ```
   pw-record --target alsa_input.platform-sound.HiFi__Mic__source --channels 2 /tmp/quiet.wav
   ```
   Expect each channel around -70 … -50 dBFS. Both channels should be similar but **not identical**: no zeros, no -5 dBFS hiss.
3. **Tap test** (which mic is where):
   - Start a 20 s recording.
   - Tap the lid bezel gently with a fingernail, 3 times each, a few seconds apart:
     1. left of the webcam
     2. right of the webcam
     3. the palm rest, left
     4. the palm rest, right
   - In Audacity (or any waveform view), the loudest spike per tap shows the channel.
   - Expected **[I]**: left of the webcam → ch0 (DMIC2), right → ch1 (DMIC3). Palm rest → both weak.
   - If L/R are swapped, swap MUX0/MUX1 in `Acer-Aspire-AI-MicEnableSeq.conf`.
4. **If DMIC2/3 are silent** (exact zeros or hiss after the DT change), fall back live.
   - Run while recording:
     ```
     amixer -c0 cset name='VA DMIC MUX0' DMIC0
     amixer -c0 cset name='VA DMIC MUX1' DMIC2
     ```
   - Check each DMIC alone with ch1 = ZERO.
   - Report which give real noise. A DMIC2/3 that reads -5 dBFS hiss is unpowered or absent; exact zeros mean no clock (pinctrl).
   - In both cases, `cat /sys/kernel/debug/gpio | sed -n '/6e80000/,+12p'` should show gpio8 as `out`.
5. Voice: record a sentence at normal distance and listen back. If it's quiet, raise the source volume in the UI. `VA_DEC Volume 100` = +16 dB, the same as Windows' codec gain; Windows adds +8 dB in DSP.
