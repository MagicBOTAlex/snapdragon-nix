# MDP core clock per layer mixer: 325 MHz -> 172 MHz (2026-12-05, gen 90)

Supersedes the "dead end" verdict in the old `test-t5-display-pm.md`.

## Why the old analysis stopped at 325 MHz
`_dpu_core_perf_calc_clk()` charges `hdisplay * vtotal * fps` (x1.04) per CRTC. The panel
has one horizontal rate (~153.6 kHz), so 60 and 120 Hz both ask for 306.7 MHz -> 325 MHz
OPP. That part was right for the stock driver.

## What it missed
The 1920x1200 eDP mode already runs on **two layer mixers** (3D merge), each 960 wide
(`crtc-3/status`: `mixer:4 width:960`, `mixer:5 width:960`). Each mixer only processes
960 pixels per line, but the full-screen plane was fed by one 1920-wide pipe (`sspp_8`,
multirect mode 0).

## Proof on the stock kernel (gen 89, debugfs only)
`echo 172000000 > /sys/kernel/debug/dri/1/debug/core_perf/max_core_clk_rate` + DPMS cycle:
the plane split into two parallel multirect rects on sspp_8, `disp_cc_mdss_mdp_clk_src`
went to 172 MHz, 119-120 fps, 0 underruns in 30 s. Not usable as is: the knob is a global
clamp (an external display would underrun), and it clamps before the plane split takes
effect (4 underruns were counted during a ~20 min soak, probably those transition frames).

## Fix: patch 2630 (`msm.dpu_lm_split_clk`, default on, writable at runtime)
- `dpu_core_perf_lm_mode_clk()`: the mode term is divided by the number of layer mixers.
- `dpu_plane_split()`: pipes faster than one mixer's share are split (the existing 2:2:1
  wide-plane path).
- A plane that is not split keeps its full-width `plane_clk`, which still dominates the
  CRTC clock, so the request can never drop below what a pipe needs. Clocks of other CRTCs
  (external displays) are computed from their own state as before.

## Verification (gen 90)
| | dpu_lm_split_clk=1 | =0 (runtime) |
|---|---|---|
| plane | sspp_8 rect 1 + rect 2 (multirect parallel) | sspp_8 single |
| core_clk_rate request | 153,354,240 | 306,708,480 |
| MDP clock | **172 MHz** | 325 MHz |
| underruns, 60 s steady | 0 | 0 |
| underruns, 5 DPMS cycles | 0 | 0 |

5 min fullscreen `es2gears_wayland` (KWin adaptive sync on, 76-105 fps): 0 underruns,
MDP stayed at 172 MHz.

## Not measured
Power. The laptop was on USB-C with charging paused (battery power_now 0, no
force-discharge in battmgr). The MMCX rail stays at SVS anyway (the eDP HBR2 link votes
it), so the gain is MDP clock power at a fixed voltage. Measure on battery: same
brightness, `dpu_lm_split_clk` 1 vs 0.
