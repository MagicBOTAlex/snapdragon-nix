# Audio test: generation 8 on botsnap (2026-12-02)

Read-only inspection of the `feat/audio` deployment. Booted gen 8 via the systemd-boot one-shot.
- Current entry: gen 8 (`dr8636dm…-nixos-system-botsnap`, kernel 7.3.3).
- Loader default is still gen 7, so a reboot returns to gen 7.

Nothing was played. No `amixer cset`/`sset`, no `alsactl`, no sysfs writes, and no module changes.

Two side effects happened during the test (see "Deviations").

## Summary

| # | Check | Result |
|---|-------|--------|
| 1 | Kernel log: q6apm / topology / wsa884x / wcd938x / soundwire / machine / va_macro | **PASS** |
| 2 | SoundWire slaves, ALSA card, PCMs | **PASS** |
| 3 | UCM (`ALSA_CONFIG_UCM2`, HiFi verb, devices) | **PASS** |
| 4 | Speaker volume caps and VISENSE | **PASS**: cap active |
| 5 | PipeWire / WirePlumber | **PASS** (sddm greeter session); botmain SSH session has no audio devices (expected, no seat) |
| 6 | wsa884x hwmon | **PARTIAL**: two hwmon devices exist, but `temp1_input` returns `EAGAIN` |

## 1. Kernel log

Read with `journalctl -k -b`, because the dmesg ring buffer had wrapped on camss WARN spam.

ADSP:
- `qcadsp8380.mbn` boots: `remote processor adsp is now up` at 4.69 s.
- GPR services 2:1 and 2:2 are added.

`qcom-apm gprsvc:service:2:1: CMD timeout for [1001021] opcode` at 10.21 s:
- It also appears in the gen 7 boot (`-b -1`), so it predates audio enablement.
- It breaks nothing visible:
  - the q6apm DAIs probe right after it (`…gpr:service@1:dais: Adding to iommu group 32`)
  - the card registers 0.25 s later
  - every PCM is present.
- Whether stream start is affected can only be confirmed by a playback test.

SoundWire:
- 10.29–10.41 s: all four peripherals enumerate.
- The `no matching ACPI device found, ignoring peripheral` lines are the usual harmless DT-boot noise.
- `wcd938x_codec audio-codec: bound sdw:2:…:4` and `bound sdw:3:…:3`.

Machine driver:
- `snd-x1e80100 sound: ASoC: Parent card not yet available, widget card binding deferred` is informational, then resolves.
- 10.45 s: input devices for `X1E80100-ACER-Aspire-14-AI` DP0/DP1/DP2 Jack and Headset Jack.

va_macro: the `qcom,dmic-sample-rate dt entry missing` warning is gone in gen 8. In gen 7 it was present at 21:18:51.

No other audio errors:
- no wsa884x messages at all (no OCP, clip or thermal IRQs)
- no topology errors
- no q6apm graph errors
- no probe failures or deferral loops.

Only cosmetic: `ALSA: Control name 'stream0.vol_ctrl0 MultiMedia1 Playback Volume' truncated` (×2).

Non-audio WARNs in the same boot are not audio-related:
- 80× `camss-vfe.c:418 vfe_src_pad_code` ("Unsupported HW version: 11")
- 1× `panel-edp.c:829`.

## 2. Devices

`/sys/bus/soundwire/devices` (all `status=Attached`):

| Device | Bus / master | Driver | Role |
|--------|--------------|--------|------|
| `sdw:1:0:0217:0204:00:0` | 6b10000 (WSA) | wsa884x-codec | SpkrLeft |
| `sdw:1:0:0217:0204:00:1` | 6b10000 (WSA) | wsa884x-codec | SpkrRight |
| `sdw:2:0:0217:010d:00:4` | 6ad0000 (RX) | wcd9380-codec | WCD RX |
| `sdw:3:0:0217:010d:00:3` | 6d30000 (TX) | wcd9380-codec | WCD TX |

What the IDs tell us:
- Manufacturer 0x0217 is Qualcomm.
- Part 0x0204 is WSA884x. The 8840 and 8845 report the same part ID, so this doesn't settle the variant.
- Part 0x010d is WCD938x; the driver bound as `wcd9380`.

`/proc/asound/cards`:
```
 0 [X1E80100ACERAsp]: x1e80100 - X1E80100-ACER-Aspire-14-AI
                      SX1-AspireA14_11M-6.0-Tiguan_SX1
```
The long name matches the expected `SX1-AspireA14_11M-6.0-Tiguan_SX1`.

`aplay -l` and `arecord -l`, as root. As botmain over SSH they report "no soundcards": `/dev/snd/*` is `root:audio 0660` plus a seat ACL, and botmain isn't in `audio` and has no seat.

| Device | Direction | Expected UCM use |
|--------|-----------|------------------|
| 0 MultiMedia1 | Playback | headphones (RX_CODEC_DMA_RX_0) |
| 1 MultiMedia2 | Playback | speakers (WSA_CODEC_DMA_RX_0) |
| 2 MultiMedia3 | Capture | headset mic (TX_CODEC_DMA_TX_3) |
| 3 MultiMedia4 | Capture | DMIC (VA_CODEC_DMA_TX_0) |

## 3. UCM

`ALSA_CONFIG_UCM2=/nix/store/fpwc90al5lyzjj95c315hz3m131kl60k-alsa-ucm-conf-acer-aspire-ai/share/alsa/ucm2`:
- set in a bash login shell, in the SSH env, and in `/etc/set-environment`
- the conf includes the `If.AcerAspireAI` block.

DMI_info is `SX1-Aspire 14 AI-Tiguan_SX1` and matches the regex, which leads to `LENOVO-T14s.conf` / `T14s-HiFi.conf`.

- `alsaucm -c0 list _verbs` → `HiFi`
- devices: `Speaker`, `Headphones`, `Headset`, `Mic`, `HDMI0`, `HDMI1`, `HDMI2`.

## 4. Speaker caps (read-only `amixer -c0 cget`)

The control names match, so `snd_soc_limit_volume` is in effect.

| Control | min / max | Current value |
|---------|-----------|---------------|
| SpkrLeft PA Volume | 0 / **6** (-9 dB … 0 dB, 1.5 dB steps) | 1 (-7.5 dB) |
| SpkrRight PA Volume | 0 / **6** | 1 |
| WSA WSA_RX0 Digital Volume | 0 / **81** (-84 dB base, 1 dB steps; 81 = -3 dB) | 81 |
| WSA WSA_RX1 Digital Volume | 0 / **81** | 81 |
| Spkr{Left,Right} VISENSE Switch | | **off** |
| WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1/2 | | off |
| Spkr{Left,Right} WSA MODE | | 0 = Speaker |
| Spkr{Left,Right} COMP / BOOST / DAC / PBR Switch | | on |
| Spkr{Left,Right} CPS Switch | | off |
| WSA EAR SPKR PA Gain | | 0 |
| WSA WSA_RX0/1 Digital Mute | | off |
| Routing | | `WSA RX0/1 MUX` = AIF1_PB, `WSA_RX0 INP0` = RX0, `WSA_RX1 INP0` = RX1, `WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2` = on |

Notes:
- **Uncapped secondary path:** `WSA WSA_RX0_MIX` / `RX1_MIX Digital Volume` is not capped.
  - max is 124 (+40 dB); the current value is 84 (0 dB).
  - `WSA_RX0 MIX INP` is 0 (ZERO), so the mix path carries no signal.
  - Only a manual routing change could use it. The PA cap still applies downstream.
- **Headphones:** `HPHL Volume` and `HPHR Volume` are **24/24 = +6 dB** (max).
  - UCM BootSequence asks for 20 (0 dB), so something, likely WirePlumber's HP mixer at 100 %, pushed it to max.
  - `HPHL/HPHR Switch` is off and nothing is plugged in.
  - Check this before the headphone test and set the PipeWire volume low first.
- No `cset` error mentioning `PA Volume 12` appears in the journal.
  - WirePlumber doesn't log UCM cset failures at the default log level, so this is not proof either way.
  - `PBR Switch` = on, which only the Speaker device sequence sets. So that sequence ran at least up to the left PA cset.
  - The current PA value 1 is consistent with the "Speakers" sink volume 0.40 mapped onto the remapped `Speakers Volume` control.

## 5. PipeWire / WirePlumber

botmain: no graphical login, only SSH/linger sessions.
- `XDG_RUNTIME_DIR=/run/user/1000 wpctl status` shows **no audio devices**: botmain has no seat ACL and isn't in `audio`. This is expected.
- My `wpctl` call socket-activated botmain's pipewire and wireplumber (pid 4040). That wireplumber probes libcamera and logs `DmaBufAllocator … Could not open any dma-buf provider`. This is harmless, but the webcam tester should know.

The sddm greeter's PipeWire 1.6.8 (uid 175, owns seat0), via `sudo -u sddm wpctl status`:
```
Devices: 66. Built-in Audio [alsa]
Sinks:   67. Built-in Audio HDMI playback     [vol: 1.00]
       * 68. Built-in Audio Speaker playback  [vol: 0.40]
Sources: * 69. Built-in Audio Internal microphones [vol: 1.00]
           70. Built-in Audio Headset microphone   [vol: 1.00]
```
- No Headphones sink appears; jack unplugged is the expected reason.
- The journal has no ALSA/UCM errors from wireplumber or pipewire, only RTKit unavailable and libcamera noise.

## 6. hwmon

- `hwmon50` (`sdw:1:…:00:0`, SpkrLeft) and `hwmon51` (`…:00:1`, SpkrRight) have `name=wsa884x`.
- Reading `temp1_input` fails on both with `Resource temporarily unavailable` (EAGAIN). The SoundWire devices are runtime-active and the PA is idle.
- So the temperature monitor  step 5 doesn't work as written. Look at `wsa884x_get_temp` to see why it returns EAGAIN (retry/range check).
- `sensors` (lm_sensors) is not installed.

## Deviations (side effects)

1. To list devices I ran `sudo alsaucm -c0 set _verb HiFi list _devices`, which executes the HiFi verb `EnableSequence`.
   - Routing: DP mixers 0, RX/WSA/TX/VA mixers 1.
   - wsa884x DefaultEnableSeq: COMP/BOOST/DAC on, **VISENSE off, WSA MODE Speaker**.
   - It sets no volume. It matches the state the sddm WirePlumber had already applied, and no PCM was opened, so no sound was produced.
   - Use `alsaucm -c0 list _devices/HiFi` next time.
2. `wpctl` socket-activated botmain's user PipeWire and WirePlumber (see §5).

## Verdict for the quiet speaker test (once the limiter is in)

The pre-conditions  hold:
- caps are applied (PA max 6, digital max 81)
- VISENSE is off and WSA MODE is Speaker
- there's no wsa884x IRQ spam
- the card and Speaker sink exist.

A quiet test (sink ≤ 25 %, normal music, ≤ 2 min) would be **safe once the limiter/filter-chain is deployed**, with two caveats:
- temperature can't be read through hwmon (EAGAIN). Rely on listening and dmesg, or fix this first.
- the `CMD timeout [1001021]` at boot is pre-existing. It may or may not affect graph start, which only playback will show.

Before the headphone test, lower the PipeWire volume first: HPH analog gain sits at +6 dB (max).
