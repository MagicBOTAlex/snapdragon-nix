# OV05C10 webcam colour tuning (libcamera 0.7.2 SoftISP)

_2026-12-02. Branch `feat/camtune`. Tested on botsnap with temporary files only (`cam` + env vars). Nothing deployed._

## What ships

- `camera/ov05c10.yaml` → `/etc/libcamera/ipa/simple/ov05c10.yaml` (`camtune.nix`).
- `LIBCAMERA_IPA_CONFIG_PATH=/etc/libcamera/ipa` is set in `environment.sessionVariables`
  (pam_env: login shells, `cam`, `qcam`) and on the `pipewire` / `wireplumber` user units
  (these host the libcamera SPA plugin used by browsers and Plasma).
- libcamera is not rebuilt. Kernel unchanged. The toplevel rebuilt only etc, user units and activation.

## How SoftISP finds a tuning file (0.7.2 source, verified)

`IPAProxy::configurationFile("ov05c10.yaml", "uncalibrated.yaml")` → `ipaConfigurationFile()` in `src/libcamera/ipa_proxy.cpp` searches:

1. **`LIBCAMERA_SIMPLE_TUNING_FILE`**. The variable is `LIBCAMERA_<IPA name>_TUNING_FILE`, so `LIBCAMERA_IPA_TUNING_FILE` does **not**
   exist. Whatever file it names is used for *every* simple-pipeline camera.
2. Each directory in the `ipa.config_paths` global option, which **`LIBCAMERA_IPA_CONFIG_PATH`** (colon-separated) overrides.
   The file is looked up as `<dir>/simple/ov05c10.yaml`.
3. `IPA_CONFIG_DIR` = `<prefix>/etc/libcamera/ipa:<prefix>/share/libcamera/ipa`. In nixpkgs, `<prefix>` is the **store path**
   (`/nix/store/p659…-libcamera-0.7.2/etc/libcamera/ipa`, confirmed by grepping `libcamera.so` on the laptop), so `/etc/libcamera` is never searched by default.
4. The search then repeats for `uncalibrated.yaml`.

The global `configuration.yaml` is also read from `$XDG_CONFIG_HOME/libcamera/` or the store sysconf dir only, so it isn't usable system-wide either.
Option 2 keeps the lookup per-sensor (the IR HM1092 or any other sensor still falls back to `uncalibrated.yaml`). That's why option 2 is used.

## Algorithms and keys in 0.7.2 (`src/ipa/simple/algorithms/`)

| Algorithm | Tuning keys | Notes |
|---|---|---|
| `BlackLevel` | `blackLevel` (int16, 16-bit scale) | Uses `>> 8` → an integer 8-bit level, one level for all channels and gains. Without the key, it guesses from the 2 % tail of the Y histogram |
| `Awb` | none | Grey-world on the stats. CCT from the generic `estimateCCT()` (sRGB matrix, not sensor-calibrated) |
| `Ccm` | `ccms: [{ct, ccm[9]}]` | Row-major RGB→RGB, applied after AWB gains (`rgb = ccm * rgb` in the shader; uploaded with `GL_TRUE` transpose). Interpolated by CCT, updated when CT moves ≥100 K |
| `Adjust` | none | Gamma 2.2, contrast, saturation (saturation only when Ccm is enabled). This replaces the old `Lut` algorithm. **The draft  used `Lut:`, which 0.7.2 doesn't have**, so loading would have failed |
| `Agc` | none | |

There is no LSC, no denoise and no per-channel or gain-dependent black level, so the decoded lens-shading tables can't be used yet.

## Values and sources

- **Black level 3584 (→ 14/255).** The reference black level gives 1008/16383 at 1× (8-bit 15.75) and ~910 at ≥16× (8-bit 14.2).
  SoftISP's integer level can only be 15 or 16 for the low-gain value. Tests at 15 (4032) crushed and green-shifted the dark, max-gain frames. 14 is right at high gain
  and leaves ~1.7/255 of pedestal at low gain. Auto mode picked 12 in the test room, which gave a grey haze.
- **CCM:** the reference indoor CCM band (lux index 270–350), **blended 50 % toward identity**. The full-strength matrices (diagonal 2.0–2.4)
  roughly double the chroma noise, and SoftISP has no NR (see the test). The order (row-major, R,G,B) was checked: the reference rows sum to 1 (columns don't), which matches
  `ccm * rgb` with a white-preserving matrix. Coloured objects (pink shoes, green bag, purple poster) come out with plausible hues.
- **CT keys remapped.** `estimateCCT()` on this module's golden grey points (`sensorCalV1`) reports **6205 K for 5000 K** and
  **3661 K for 3000 K**. The reference band centres were mapped linearly in mired: 2450→2980, 3000→3660, 4000→4920,
  5500→6850, 7250→9170. Without this, SoftISP would pick a warmer CCM than intended under daylight.
- The full-strength, low-light-band and other variants are reproducible:  has the matrices, and the blend is `m' = 0.5·m + 0.5·I`.

## Test (botsnap, night, room nearly dark)

AGC was pinned at max exposure (1827 lines) and max gain (code 1984, ≈15.5×) in every run (`exposureMSV ≈ 1`), which is the worst case.
All runs held 24 fps (GPU SoftISP, the CCM costs nothing there). I captured 36 frames per variant and compared the last one (2880×1808).

| Variant | BL | CCM | mean R/G/B (8-bit) | Look |
|---|---|---|---|---|
| base (uncalibrated.yaml) | auto → 12 | none | 45.9 / 47.1 / 46.0 | Grey haze, washed-out, slightly magenta, almost no colour |
| A | 15 | indoor, full | 20.6 / 25.9 / 21.2 | Too dark, clearly green, strong chroma noise |
| B | 15 | low-light band, full | 21.2 / 24.4 / 21.7 | Same as A |
| E | 14 | none | 36.2 / 37.8 / 36.2 | Neutral, much better blacks than base, but no colour |
| D | 14 | indoor, full | 33.1 / 37.7 / 31.9 | Colour visible, green cast, noisy |
| **H (shipped)** | **14** | **indoor, 50 %** | **34.9 / 37.8 / 34.3** | Better contrast than base, real hues, mild green tint, moderate noise |

Observations:

- **The remaining green tint in dark scenes is mostly AWB, not the CCM.** The grey-world gains came out with R = B (0.74/0.74 at BL 14, 0.67 at BL 15,
  0.85 with auto BL 12), i.e. stats G sits a constant fraction of an LSB below R and B. The likely cause is SoftISP's stats for 10-bit CSI-2 packed data: they use
  only the 8 MSBs and `g = (g + g2) / 2` truncates, so G is about 0.25 LSB low. That is negligible in a lit scene, but large when the signal is 1–3 LSB above black.
  The CCM then amplifies the residual. `Awb` takes no tuning keys in 0.7.2, so the yaml can't fix this. Possible upstream fix: round
  (`(g + g2 + 1) / 2`) or sum both greens.
- `estimateCCT()` returned 0 K for these gains (R = B > G is off the Planckian locus), so the lowest-CT CCM was used. That is harmless with the blend.
- Noise: the full CCM visibly doubles the colour noise at 15× gain. The 50 % blend is a compromise. Revisit with a daylight / lit-room test.
- `cam` output is still upside down in the files (`Property: Rotation = 180` is reported, and `cam` doesn't transform). Apps via PipeWire get the property.

**Still to do (needs light):** a daylight and warm-lamp test with a grey card / skin. If noise is low, try 75 % or full strength. Check that the CT reported in
`LIBCAMERA_LOG_LEVELS=IPASoftAwb:0` lands near the remapped keys.

## Sensor helper / properties (not added)

libcamera 0.7.2 has **no `CameraSensorHelper` for ov05c10** and **no `camera_sensor_properties` entry**. That's the source of the startup warnings
"no sensor helper" and "no static properties". Without a helper:
- AGC works in raw gain codes (128–1984), with `againMinStep = 1`. It converges fine in tests.
- The black level comes from the yaml, which takes precedence over a helper value anyway.

A helper would be about 10 lines (`blackLevel_ = 4096` or 4032; `gain_ = AnalogueGainLinear{1, 0, 0, 128}`, assuming the driver's 0x80 = 1× like ov08x40).
It needs a libcamera rebuild, which cascades to PipeWire, WirePlumber and so on under qemu. That isn't cheap, so it's deferred. Send it upstream instead.

Test frames (not in the repo): `/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/camtune/`
(`grid1.png`: base/A/B/C, `grid2.png`: E/D/F/G, `grid3.png`: base/E/H/D, `crop.png`: noise crops of base/E/H/D, all ×2.5 brightened and rotated).
