# btop GPU box for the Adreno X1-45 (msm)

btop 1.4.7 (nixpkgs) only has NVML, ROCm SMI and Intel (i915 PMU) GPU backends,
so on BOTSnap it showed no GPU. `btop.nix` overlays btop with a local patch
(`patches/btop/0001-linux-add-Qualcomm-Adreno-msm-GPU-support.patch`) that adds
a `qualcomm` backend, and installs `nvtopPackages.msm` as a fallback viewer.

## Data sources (checked on the laptop, kernel jglathe 7.3.3)

| Field | Source | Permissions |
|---|---|---|
| Device | `/sys/class/devfreq/3d00000.gpu`, `device/of_node/compatible` = `qcom,adreno-43030c00 qcom,adreno`, driver `adreno` | world-readable |
| Name | chip id 0x43030c00 -> "Adreno X1-45" (same table as Mesa `freedreno_devices.py`; kernel catalog has no marketing names) | - |
| Clock | devfreq `cur_freq` (Hz). OPPs 280..1107 MHz, governor simple_ondemand. No `load` file on msm. `device/power/runtime_status` = `suspended` when idle: btop shows 0 MHz then (cur_freq keeps the last OPP) | world-readable |
| Temperature | GPU's cooling device `devfreq-3d00000.gpu` (cooling_device2) is bound as `cdev0` of `gpuss-0..3-thermal` (zones 29-32, trips 95/115 C). Backend takes the max over zones bound to that cdev; falls back to zones with "gpu" in their type | world-readable |
| Busy % | DRM fdinfo `drm-engine-gpu: N ns` (msm_gpu.c `msm_gpu_show_fdinfo`), delta summed over all msm clients, deduplicated by `drm-client-id`, divided by wall time | own processes only (root sees all) |
| Memory | fdinfo `drm-resident-memory` (falls back to `drm-total-memory`), units "", KiB, MiB (drm_file.c `drm_fdinfo_print_size`). Unified memory: no VRAM total, so btop shows a single "VRAM usage" line | own processes only |
| Power | none exposed (no hwmon / energy counter for the GPU rail) | - |

Other fdinfo keys present: `drm-cycles-gpu`, `drm-maxfreq-gpu` (1107000000 Hz),
`drm-shared-memory`. There is no `drm-pdev` for platform devices; the msm KMS
(DPU, card1) and the GPU (renderD128) are one DRM device here, so filtering on
`drm-driver: msm` is enough.

Sample fdinfo of an idle client opened from a shell:

```
drm-driver:	msm
drm-client-id:	24
drm-engine-gpu:	0 ns
drm-cycles-gpu:	0
drm-maxfreq-gpu:	1107000000 Hz
drm-total-memory:	0
drm-shared-memory:	0
```

## Patch summary (src/linux/btop_collect.cpp, btop_config.cpp, btop_menu.cpp)

- New `Gpu::Msm` namespace next to `Nvml`/`Rsmi`/`Intel`, same
  `init()` / `collect<is_init>()` / `shutdown()` shape and slot offset
  (`Nvml + Rsmi + Intel device_count`).
- Supported functions: utilization, GPU clock, temperature (if a zone was
  found), memory used. Everything else off, so the box degrades to the lines
  it has.
- `shown_gpus` gets a new vendor key `qualcomm` (added to the default, the
  config comment and the options menu). Configs saved before the key existed
  contain exactly the old default `"nvidia amd intel apple"`; that value also
  enables the backend so existing users (including BOTSnap's
  `~/.config/btop/btop.conf`) don't have to edit anything.
- No new dependencies, no root, no ioctl on the render node (opening it would
  make btop itself show up as a GPU client).
- Upstream status (2026-12-02): no PR/issue for msm/Adreno/Qualcomm GPUs in
  aristocratos/btop. Related: #1795 (AMD busy % via fdinfo), #1457/#1946 (Intel
  xe), #968 (per-process GPU usage). Nothing to backport; the patch is written to
  be upstreamable but is kept local only.

## Enabling the GPU box

btop has no system-wide config (only `$XDG_CONFIG_HOME/btop/btop.conf`), so
NixOS can't turn the box on for everyone. The CPU box shows a GPU line
automatically (`show_gpu_info = "Auto"`). For the full box press `5` (toggles
`gpu0`), or set `shown_boxes = "cpu mem net proc gpu0"` in
`~/.config/btop/btop.conf`. If `shown_gpus` was customised, add `qualcomm`.

## Test (without deploying)

System build (native aarch64, emulated on the dev host; the kernel and modules
came from cache, only btop, system-path, initrd and units were built):
`/nix/store/7armwmkiwmc1fhc2fw7gjznafp97v499-nixos-system-botsnap-26.11.20260920.44a9189`,
btop `/nix/store/mmq4qzca1azyas3rd0cbbmn39zh6gj2q-btop-1.4.7`. Also compiled for x86_64 without warnings. The tested
binary was `/nix/store/0gyk832gk3h84ldbfkiaca0k8z0p3npg-btop-1.4.7`, built from
the same diff before it got its `git format-patch` header.

The btop store path was copied to the laptop (`nix copy --no-check-sigs`) and
run from the store with a throwaway config under `/tmp` (`-c`, `XDG_CONFIG_HOME`,
`save_config_on_exit = false`, `shown_boxes = "gpu0 cpu"`,
`shown_gpus = "nvidia amd intel apple"`, which is the legacy default and so
also tests the migration path). It ran inside `script` in a 110x30 pty, and the
frames were rendered with pyte. Nothing was installed. The laptop had just
rebooted into the NPU generation (22:49).

Idle (GPU runtime-suspended, one idle client holding renderD128 open):

```
╭─┐Adreno X1-45┌───────────────────────────────┐0 MHz┌╮
│GPU ■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■    0% ⣀⣀⢀⣀⣀⣀  46°C│
│VRAM usage:                                   0 Byte │
```

With `EGL_PLATFORM=surfaceless peglgears` running for 7 s (about 115k FPS):

```
╭─┐Adreno X1-45┌────────────────────────────┐1107 MHz┌╮
│GPU ■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■   92% ⣀⣀⣀⣀⣀⣀  49°C│
│VRAM usage:                                  692 MiB │
```

After it exited: 0 %, 0 Byte, then 0 MHz once the GPU suspended again. The
692 MiB is the kernel's `drm-resident-memory` for that client (Mesa's BO cache
included), not an estimate.

Note: `timeout -s INT` makes btop abort with "terminate called without an active
exception". That also happens with the backend disabled
(`shown_gpus = "nvidia"`), so it's btop's own SIGINT path, not the patch.
SIGTERM exits cleanly.

## NPU / CDSP metrics on Linux (for a possible NPU box later)

The Hexagon NPU lives in the CDSP (`remoteproc1`, `32300000.remoteproc`,
firmware `qccdsp8380.mbn`), reached through FastRPC (`/dev/fastrpc-cdsp`,
root 0600 on the running generation; npu.nix gives the non-secure nodes to
the `fastrpc` group).

- `drivers/misc/fastrpc.c`: ioctls are only INVOKE, INIT_CREATE(_STATIC),
  MMAP/MUNMAP, MEM_MAP/UNMAP, ALLOC/FREE_DMA_BUFF, SET_OPTION, GET_DSP_INFO
  (capabilities). No fdinfo, no sysfs, no debugfs, no busy/utilization or
  memory accounting.
- remoteproc sysfs: `state` (running/offline/crashed), `name`, `firmware`,
  `recovery`. Liveness only.
- Thermal: `nsp0..3-thermal` (zones 25-28) are world-readable. Usable.
- `qcom_stats` debugfs (`/sys/kernel/debug/qcom_stats/cdsp`, SMEM item 607/5,
  node `qcom,rpmh-stats` in hamoa.dtsi): Count / Last Entered / Last Exited /
  Accumulated sleep duration. 1 - delta(sleep)/delta(t) gives an "awake %"
  (not compute load), but it is debugfs, mode 0400, root only.
- No devfreq for the CDSP (its clocks are voted by the DSP firmware via RPMh),
  so no clock.
- Per-process attribution is possible by scanning `/proc/*/fd` for
  `/dev/fastrpc-*` (who has a session open), not how busy it is.
- `qcom_sysmon` only does shutdown/SSR notifications. No `drivers/accel` driver
  for the Qualcomm NPU on this kernel (only qaic for the Cloud AI 100 PCIe cards).

Feasibility: an NPU box could show state + NSP temperature + client processes
without root, and an "awake %" from qcom_stats only as root. Real load numbers
only exist on the DSP side: Qualcomm's sysMon (`libsysmon*_skel.so`, part of
the CDSP firmware set) is queried over FastRPC from a
userspace client (sysMonApp). That's a userspace FastRPC session, not a kernel
interface, so btop would need its own Hexagon skel call or a helper daemon. Not
worth a btop backend until the NPU userspace works and sysMonApp's output has
been checked on this firmware.

## Status 2026-12-03 — NPU line: real utilization via /run/npu-load

Patch `patches/btop/0002-linux-show-the-Qualcomm-Hexagon-NPU-CDSP-next-to-the-GPUs.patch`
implements the pseudo-GPU ("npu" value in `shown_gpus`, in the default list):
CDSP state, number of processes holding `/dev/fastrpc-cdsp*`, max `nsp0..3` zone
temperature, and **real Q6 utilization** read from `/run/npu-load` (written by
the `npu-profile` helper). The file is `ts=/q6=/clock_khz=/hvx=/hmx=` and is
ignored when older than 5 s. It is excluded from the GPU average.

The kernel still has no counter (no accel/DRM driver, no devfreq for CDSP, no
fdinfo in `fastrpc.ko`). The number comes from the DSP-side sysmon service over
FastRPC — the same data Qualcomm Profiler uses — so it needs a helper process
(`pkgs/npu-profile`). Measured on Gemma 3 270M: 0.1–0.2 % / 442 MHz idle vs
87 % / 1402 MHz loaded (HVX 61 %). ABI, evidence and the idle/loaded numbers are
.

Without `/run/npu-load` btop falls back to the old behaviour: "awake %" from
`/sys/kernel/debug/qcom_stats/cdsp` **when btop runs as root** (unreadable
otherwise), replaced by state + client count. To publish the file without a
deploy: `sudo npu-profile -i 1000 -l -w /run/npu-load &`; `npu-load.nix` is the
opt-in systemd unit.

Note: the box must be enabled explicitly if an old `btop.conf` exists
(`shown_boxes += "gpu0"`, or set `shown_gpus` to include `npu`).
