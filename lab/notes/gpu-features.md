# GPU features: Adreno X1-45 (botsnap), what works and what's missing

Date 2026-12-02. Kernel jglathe 7.3.3 (gen 10), Mesa 26.2.3 (nixpkgs), KDE/SDDM.
Tests were read-only or short (≤60 s) loads over ssh; max thermal zone stayed ≤44 °C.
 (Windows comparison), `btop-gpu.md`.

## Results

| Area | Status | Details |
|---|---|---|
| Vulkan (turnip) | ✅ | `Adreno X1-45`, `DRIVER_ID_MESA_TURNIP`, **API 1.4.354**, conformance 1.4.0.0, 186 device extensions. 1 heap, 23 GiB, device-local (unified memory). Has `VK_KHR_ray_query` + acceleration structures, fragment shading rate, descriptor_buffer, graphics_pipeline_library, maintenance5–9, present_wait/present_wait2, `VK_EXT_hdr_metadata`, DMA-BUF/DRM modifiers, BC + ASTC LDR, shaderFloat16/Int8/Int64, sparse binding/residency. **Not available:** mesh shaders, ray-tracing pipelines, cooperative matrix, Vulkan Video, shaderFloat64 |
| Vulkan smoke test | ✅ | `vkmark --winsys headless` 1280×800 (5 s per scene): vertex 5699, texture 5626, phong 5245, cube 15237 FPS, score 7951. No dmesg errors |
| OpenGL / GLES (freedreno) | ✅ | GL 4.6 core + compat, GLES 3.2 (`eglinfo -p surfaceless`) |
| Zink (GL on turnip) | ✅ | `MESA_LOADER_DRIVER_OVERRIDE=zink`: GL 4.6 core/compat, GLES 3.2, renderer `zink Vulkan 1.4(Adreno X1-45 (MESA_TURNIP))`. Not needed (freedreno is native) but usable as a fallback |
| OpenCL (rusticl) | ⚠️ → fixed in `gpu.nix` | nixpkgs builds rusticl with freedreno **enabled by default** (`gallium-rusticl-enable-drivers=auto`; no `RUSTICL_ENABLE` needed). The ICD is in mesa's separate `opencl` output, which the system didn't install (`/run/opengl-driver/etc/OpenCL/vendors` missing). With `mesa.opencl`: OpenCL 3.1, OpenCL C 1.2, 3 CUs @ 1107 MHz, fp16, int dot product, subgroups, 15.4 GiB global / 2 GiB max alloc. No fp64 |
| OpenCL smoke test | ✅ | `clpeak`: FP32 ~1.15 TFLOPS (float2/4), FP16 ~2.0 TFLOPS (half2), int8 dot ~3.2 TOPS, global memory ~57 GB/s |
| GPU LLCC (system cache) | ✅ | Verified with a temporary kprobe on `llcc_slice_activate` (removed afterwards): on every GMU resume msm activates slice 9 (`LLCC_GPU`, 4608 KiB) and slice 11 (`LLCC_GPUHTW`, 512 KiB), both return 0. `qcom,x1e80100-llcc` config, bound. Matches Windows `EnableSystemCache 1`, `EnableSysCacheForGpuhtw 1`. No llcc debugfs on this kernel |
| devfreq / idle | ✅ (with caveat) | `simple_ondemand`, 50 ms polling, OPPs 280–1107 MHz. At the SDDM greeter over 30 s: **runtime-suspended 81 %** (24.4 s), active 5.6 s. The GPU wakes every ~500 ms (the greeter's blinking cursor) and runtime-suspends after 66 ms autosuspend. While active it spends ~60 % at **666 MHz**, not 280: that's msm's wake boost (`msm_devfreq_active`: idle > 50 ms → boost ×2 of 280 MHz → next OPP 666 MHz for one polling period). Normal msm behaviour |
| IFPC (inter-frame power collapse) | ❌ upstream → 🧪 patch | Not in the X1-45 catalog entry. Experimental patch 2620 (below). Not booted |
| eDP colour depth | ❌ **bug found** → 🧪 patch | `debugfs dri/1/eDP-1/dp_debug` shows **`bpp = 18`** (6 bpc) on the internal panel at 1920×1200@120 Hz, although 24 bpp (7.67 Gb/s) fits the 2-lane HBR2 link (8.64 Gb/s). Cause below. Patch 2621. Not booted |
| 10-bit / HDR output | ➖ | Base EDID: 8 bpc. DisplayID 2.0 block: native 10 bpc, 351 nits, SDR only (no HDR static metadata), Adaptive-Sync 30–120 Hz. 30 bpp at 120 Hz needs 9.58 Gb/s > 8.64 Gb/s and there's no DSC, so 10 bpc is impossible at 120 Hz anyway (possible at 60 Hz in theory). msm DP connector exposes **no `max bpc`, `Colorspace`, `HDR_OUTPUT_METADATA` or `vrr_capable`** properties. KWin already scans out ARGB2101010 (UBWC) on the primary plane; the link is what limits it |
| VRR | ❌ | CRTC has the generic `VRR_ENABLED` property, but no connector `vrr_capable`; debugfs `vrr_range` reads 30–120 (parsed from EDID only). No msm VRR support  |
| KMS planes | ✅ | 10 planes (DPU SSPPs), formats incl. P010/NV12 (video overlays), alpha, blend modes, zpos, rotate-180/reflect. `DRM_CAP_ASYNC_PAGE_FLIP = 0` (no tearing flips) |
| Hang detection | ✅ | `hangcheck_period_ms = 250`, `rbbm-status 0` |

## What changed (branch `feat/gpu`)

1. **`gpu.nix`** (imported by `aspire14.nix`, in the default config, no kernel change):
   `hardware.graphics.extraPackages = [ mesa.opencl ]` (rusticl ICD into
   `/run/opengl-driver/etc/OpenCL/vendors`), plus `vulkan-tools`, `clinfo`, `drm_info` in the system path.
   `RUSTICL_ENABLE` isn't set because it isn't needed for freedreno.
2. **`patches/2620-drm-msm-a6xx-EXPERIMENTAL-enable-IFPC-on-Adreno-X1-45.patch`**: not in the default kernel.
3. **`patches/2621-drm-msm-dp-recompute-the-eDP-bpp-once-the-link-caps-are-known.patch`**: not in the default kernel either (default config must not rebuild the kernel). Low risk. Candidate for the default once tested.
4. **`flake.nix`**: `crossKernelGpuExp` = default cross kernel + 2620 + 2621.
   New outputs `packages.x86_64-linux.cross-kernel-gpu-exp` and
   `nixosConfigurations.aspire14-gpu-exp` (same system, experimental kernel, EC module rebuilt against it).
   `nixosConfigurations.aspire14` is now `mkSystem crossKernel`. Same kernel store path as before (`k2dqwxgn…-linux-…-7.3.3`).

### 2620: IFPC on X1-45

X1-45 (0x43030c00, gen71500) and X1-85 (0x43050c01, gen70500) are both `ADRENO_7XX_GEN2` and share
`a740_hwcg`, `a730_protect` (48 entries) and the a7xx pwrup lists. X1-85 has `ADRENO_QUIRK_IFPC` +
`a750_ifpc_reglist`, X1-45 doesn't. The patch:

- adds `ADRENO_QUIRK_IFPC` and `.ifpc_reglist = &a750_ifpc_reglist` to the X1-45 entry
  (the list's CP_PROTECT(0..47) matches the 48 `a730_protect` slots; register values are read back from
  the hardware at init, so nothing chip-specific is hardcoded);
- adds module parameter **`msm.disable_ifpc=1`** (0400, boot-time) to turn it off without rebuilding;
- keys `a6xx_progress()` on the GMU idle level instead of the catalog quirk, so with `disable_ifpc=1`
  the soft hang detection works the same as today;
- logs `IFPC enabled` from the GMU device at probe.

Mechanism: `a6xx_hfi_enable_ifpc()` sends `HFI_FEATURE_IFPC` with hysteresis 0x1680, and the GMU firmware
power-collapses GX between submits while the GPU stays runtime-active. The submit path already
brackets work with `CP_SET_MARKER` IFPC disable/enable, and `CP_RB_WPTR` writes already go through the AHB fence.

**Risks.** Qualcomm hasn't validated this upstream for gen71500:
- the IFPC save/restore list may need gen71500-specific registers (downstream kgsl list not checked), which would cause
  rendering corruption or a CP hang after the first collapse;
- `gen71500_gmu.bin` v4.6.4 might reject or mishandle `HFI_FEATURE_IFPC` (an HFI error at GPU init),
  which shows up as `GMU fence error`, `timed out waiting for GX`, or `hangcheck detected gpu lockup` followed by recovery;
- with IFPC on, soft hang detection is weaker (`a6xx_progress` always reports progress), so a stuck
  GPU takes longer to be recovered;
- worst case is a recovery loop that leaves the KDE session unusable. The watchdog doesn't help (the kernel is alive). Fix:
  reboot into the default generation, or add `msm.disable_ifpc=1` at the systemd-boot menu (`e`).

**Benefit is limited at true idle.** At the greeter the GPU is already runtime-suspended 81 % of the
time (GMU + GX fully off). IFPC helps when the GPU stays runtime-active but mostly idle:
video playback, 60/120 Hz animations, a cursor blinking while other things draw, browsers. Expect a
small win (tens of mW) there, not a change in the 6.7 W idle figure.

### 2621: eDP stuck at 18 bpp

Since the jglathe tree moved DP mode programming to `.atomic_pre_enable()` (upstream series
"drm/msm/dp: drop deprecated .mode_set() and use .atomic_pre_enable", 2026), `msm_dp_display_set_mode()`
runs **before** `msm_dp_display_prepare_link()`. For eDP, `prepare_link()` is what calls
`msm_dp_hpd_plug_handle()` → `msm_dp_panel_read_link_caps()` the first time. So on the first enable
after boot, `msm_dp_panel_get_supported_bpp()` sees `num_lanes = 0, rate = 0`, every bpp fails the
bandwidth check, and it returns the minimum, 18. That value programs `DP_CONFIGURATION_CTRL` BPC,
MISC0 and the TU calculation. Later modesets (60↔120 Hz switch, maybe DPMS off/on) recompute with
valid link caps and would get 24, so the 6 bpc state lasts until the first full modeset after boot. [code reading;
current live value `bpp = 18` V]

The fix recomputes the bpp in `prepare_link()` right after the eDP plug handler, before link
training (`msm_dp_ctrl_configure_source_params` in `on_link`) and stream setup (`on_stream`). The DPU side doesn't
read the DP bpp (no DP dither), so nothing else depends on the earlier value.
Upstream: not found as of 2026-12-02. Worth sending once tested.

## Build verification (no deploy)

- Default: `nix build --impure --option extra-platforms aarch64-linux --no-link --print-out-paths .#nixosConfigurations.aspire14.config.system.build.toplevel`
  → `/nix/store/8yxs5dvbkdb8vi8anssv0q3qchrmhgbx-nixos-system-botsnap-26.11.20260920.44a9189`
  (kernel unchanged: `k2dqwxgnidpls8h25ycq47s46r3sgsln`; closure contains `mesa-26.2.3-opencl`, `graphics-drivers` with `rusticl.icd`; `vulkaninfo`/`clinfo`/`drm_info` in `sw/bin`).
- Experimental: `nix build … .#nixosConfigurations.aspire14-gpu-exp.config.system.build.toplevel`
  → `/nix/store/7i99a0a9ci08jjg7jvw98271f82yj9l9-nixos-system-botsnap-26.11.20260920.44a9189`
  (cross kernel rebuilt through ccache; both patches applied and the msm adreno/dp objects compiled without warnings; `msm.ko` contains the `disable_ifpc` parameter). Not deployed.

## Test plan for the experimental generation (`aspire14-gpu-exp`)

Deploy as a **one-shot** generation (`bootctl set-oneshot`), so a broken GPU falls back to the default on the next reboot.

1. **Boot checks**
   - `dmesg | grep -iE 'IFPC enabled|gmu|hfi|fence|hang|recover'`: expect `IFPC enabled`, no HFI error.
   - `cat /sys/module/msm/parameters/disable_ifpc` → `N`.
   - `sudo cat /sys/kernel/debug/dri/1/eDP-1/dp_debug | grep bpp` → **`bpp = 24`** (2621).
   - Visual: a grey gradient (e.g. `https://www.lagom.nl/lcd-test/gradient.php` or a GIMP gradient) at 120 Hz.
     Compare banding with gen 10 right after boot (6 bpc shows clear steps).
2. **Is IFPC actually happening?** The a7xx IFPC counter is XOCLK countable 4 (`a6xx_gpu.c` "Turn on the
   IFPC counter"), and it isn't exported. Indirect checks:
   - `/sys/class/devfreq/3d00000.gpu/device/power/runtime_status` stays `active` during video playback.
   - GPU rail power: there's no GPU power sensor, so use battery `power_now` (below).
3. **Idle power before/after** (on battery, AC unplugged, brightness fixed at 50 %, Wi-Fi on, same apps):
   - Scenarios, 5 min each after 2 min settling: (a) KDE desktop idle; (b) 1080p60 H.264 in mpv
     (`--hwdec=v4l2m2m-copy` or as in `test-iris-npu-gen8.md`); (c) a browser tab with a CSS animation at 120 Hz.
   - Log: `while sleep 5; do cat /sys/class/power_supply/qcom-battmgr-bat/power_now; done` (µW), average it.
   - Run on gen 10 (or the gpu-exp generation booted with `msm.disable_ifpc=1`, which is the same kernel
     and so a cleaner A/B), then on gpu-exp with IFPC on.
   - Expect (a) unchanged, (b)/(c) a little lower.
4. **Hang watch / soak** (keep each load ≤60 s, thermal zones < 85 °C):
   - `vkmark --winsys headless` ×5, `clpeak --single-precision-compute`, `glmark2-es2-drm` or `glmark2 --off-screen`,
     a YouTube/mpv video for 10 min, Firefox WebGL Aquarium for 60 s, alt-tab/overview storms in KWin.
   - Alternate load and idle (≥5 s idle between runs, so the GMU collapses and restores many times).
   - Throughout: `sudo dmesg -w | grep -iE 'msm|gmu|hang|fault|fence|recover|a6xx'` in a second ssh.
     **Any** `hangcheck`, `GPU fault`, `GMU`, `fence` or `recover` line = fail. Note the time, then reboot to the default generation.
   - Suspend/resume (s2idle) ×3 if suspend is being tested anyway, then rerun vkmark.
   - Corruption check: rendering artefacts in KDE (wrong colours or garbage tiles after idle), and vkmark
     scores within ±5 % of gen 10 (7951).
5. **Rollback**: `msm.disable_ifpc=1` on the kernel command line (systemd-boot `e`) keeps the bpp fix and
   drops IFPC. If 2621 is fine and 2620 isn't, move 2621 into the default `crossKernel` patch list.

## Other notes / not done

- devfreq tuning (Windows: 85 % busy target vs msm `upthreshold 50`): not changed. msm overrides the
  simple_ondemand data at init and doesn't expose it in sysfs. Low value.
- `gpu_clamp_to_idle` (msm debugfs knob): clamps to 0 Hz on idle; not needed, since runtime PM already
  turns the GPU off at idle.
- VRR, CABL/LTM, BCL: ; they need msm feature work.

## Addendum 2026-12-03 — IFPC gen24 one-shot: functional PASS, pending suspend/power

One-shot gen24 (`aspire14-gpu-exp`, toplevel `dmjg8d8j…`), details in
`notes/test-ifpc-gen24.md`. Boot + `IFPC enabled` in dmesg, GMU v4.6.4,
NO hang/fence/recover lines; eDP `bpp=24` (patch 2621); vkmark headless
Score 10220 (vs gen10 7951 — different run conditions, no perf
regression signal). Visual corruption check ❔ pending — no camera
check ran and nobody was logged in, not checked, do not overclaim.
Suspend ×3 NOT done (deferred). Power A/B NOT done (needs an unplugged
run with the HA plug token — ask the owner).

**Verdict: functional PASS.** Keep the split (`aspire14-gpu-exp`
one-shot) pending suspend + soaks + power A/B.
