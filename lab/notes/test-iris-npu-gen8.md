# Test: Iris video decode + NPU (CDSP/fastrpc), generation 8

_2026-12-02, botsnap, NixOS gen 8 (`dr8636dm…-nixos-system-botsnap`), kernel 7.3.3, booted one-shot.
Run over ssh with other agents testing at the same time. No reboots, no module reloads, no config changes._

## Summary

| Test | Result | Notes |
|---|---|---|
| Iris probe | **PASS** | `/dev/video0` = `qcom-iris-decoder`, `/dev/video1` = `qcom-iris-encoder` (`plat:aa00000.video-codec`). No iris lines in dmesg at all (no errors; firmware loads silently on first open). |
| Decoder formats (OUTPUT) | H264, HEVC, VP90, AV01 | CAPTURE: NV12, Q08C, P010, Q10C. Encoder: NV12/Q08C → H264/HEVC. |
| H.264 1080p30, ffmpeg `h264_v4l2m2m` | **PASS, bit-exact** | 300/300 frames, md5 = SW `h264` decoder |
| HEVC 1080p30, ffmpeg `hevc_v4l2m2m` | **PASS, bit-exact** | 300/300 frames, md5 = SW |
| VP9 1080p30, ffmpeg `vp9_v4l2m2m` | **PARTIAL** | 300 good frames + 5 extra buffers flagged `V4L2_BUF_FLAG_ERROR` ("capture: driver decode error", pts 0). Stream md5 (cfr) = SW. ffmpeg-wrapper issue, see below |
| VP9, GStreamer `v4l2vp9dec` | **PASS** | 300/300 frames, no errors |
| H.264 / HEVC, GStreamer `v4l2h264dec` / `v4l2h265dec` | **PASS** | 300/300 frames each, DMABuf `DMA_DRM`/NV12 1920x1080 caps |
| AV1 1080p30, GStreamer `v4l2av1dec` | **PASS (minor)** | 299/300 frames (reproducible; last frame likely lost at EOS drain). ffmpeg has no `av1_v4l2m2m` |
| SMMU faults during decode | **none** | whole-boot journal has no context faults |
| fastrpc permissions | **PASS** | botmain in `fastrpc` (985); `fastrpc-cdsp`/`-adsp` root:fastrpc 0660, `-cdsp-secure` root:root 0600 |
| `fastrpc-healthcheck` | **FAIL (tool config)** | CDSP Online, but "SignedPD No / UnsignedPD No / Missing shell build ID". Healthcheck only finds shells via YAML `conf.d`, see below. Not a real failure |
| `fastrpc_test -d 3 -U 1 -a v68` (unsigned PD, botmain) | **PASS 2/3** | `[PASS] libcalculator.so` (sum 499500, max 999), `[PASS] libmultithreading.so`, `[FAIL] libhap_example.so (0x4e)` |
| `sudo fastrpc_test -d 3 -U 0 -a v68` (signed PD) | **PASS 2/3** (unexpected) | Same 2/3 via `/dev/fastrpc-cdsp-secure` + `fastrpc_shell_3`; no auth failure |
| `fastrpc_test -a v75` (planned negative control) | 2/3 as well | v75 skels also run, so it's not a negative control |
| CDSP stability | **PASS** | `remoteproc1` stays `running`, no crash/SSR, no SMMU fault. Only `compute-cb@2: unmmap pt 0x2ff…000 ERROR` once per session teardown |

## Iris details

Clips generated on the dev host (`testsrc2`, 1920x1080, 30 fps, 10 s, yuv420p 8-bit) and copied to
`botsnap:~/iris-test/` (`h264.mp4` libx264 veryfast crf23 5.7 Mb/s, `hevc.mp4` libx265 veryfast,
`vp9.webm` libvpx-vp9 realtime 4 Mb/s, `av1.mp4` SVT-AV1 preset 10). Helper scripts `run.sh`
(ffmpeg HW vs SW + md5), `gst2.sh` (GStreamer HW), `temps.sh` are in the same dir. ffmpeg 9.0.1 and
GStreamer 1.28.6 from nixpkgs. `testsrc2` is easy content, so the SW numbers flatter software.

Timing (`/usr/bin/time`, 300 frames):

| Codec | HW wall | HW CPU (user+sys) | HW fps | SW wall | SW CPU (user+sys) | SW fps |
|---|---|---|---|---|---|---|
| H.264 (ffmpeg) | 1.27 s | 0.20 s (16 %) | 249 | 0.26 s | 1.30 s (498 %) | ~1150 |
| HEVC (ffmpeg) | 1.14 s | 0.22 s (19 %) | 282 | 0.67 s | 2.26 s (334 %) | ~450 |
| VP9 (ffmpeg) | 1.09 s | 0.20 s (18 %) | 296 | 0.42 s | 1.21 s (288 %) | ~710 |
| AV1 (gst HW / ffmpeg dav1d SW) | 1.33 s | 0.37 s (28 %) | ~225 | 0.68 s | 1.49 s (217 %) | ~440 |
| H.264 / HEVC / VP9 (gst) | 1.23 / 1.11 / 1.05 s | 0.29 / 0.31 / 0.32 s | | | | |

- HW decode runs at ~8-9.5x realtime for 1080p30 with 6-10x less CPU time than SW. On the big
  Oryon cores, SW is faster in wall time on this synthetic clip; HW's advantage is CPU/power, and
  likely real content/higher resolutions.
- Iris runtime PM works: `aa00000.video-codec/power/runtime_status` goes `active` during decode
  and back to `suspended` within ~3 s.
- **GStreamer raw dump gotcha**: `v4l2h264dec ! videoconvert ! fdsink` writes 1920x**1088**
  frames (300 × 3133440 B), although caps say 1080 (DMABuf/DMA_DRM, padded buffer). So a
  byte-level md5 through GStreamer doesn't match; the ffmpeg md5s prove the decode is bit-exact.
- **VP9 via ffmpeg**: 300 packets → "305 frames decoded"; 5 capture buffers come back with the
  error flag and pts 0 (ffmpeg warns "corrupt decoded frame", non-monotonic DTS). With
  `-fps_mode passthrough -f rawvideo` the timestamp mess makes ffmpeg drop to 28 frames. GStreamer
  (`vp9parse ! v4l2vp9dec`) is clean: 300 frames, no warnings. So it's the ffmpeg v4l2m2m wrapper
  vs. Iris VP9 (probably no `vp9_superframe_split`/EOS handling), not the hardware.
- **Side finding (camss, not Iris)**: every GStreamer plugin scan or `v4l2` device probe that
  opens the camss VFE subdevs fires `WARNING camss-vfe.c:418 vfe_src_pad_code: Unsupported HW
  version: 11` (also at boot from `CameraManager`). It's harmless for Iris but floods dmesg (the
  ring buffer wrapped). For the webcam notes.

## NPU details

- `/etc/qcom/dsp/cdsp` has all 18 DSP-side files incl. `fastrpc_shell_3` and
  `fastrpc_shell_unsigned_3`; `ADSP_LIBRARY_PATH=/etc/qcom/dsp/cdsp`; `cdsprpcd` inactive (not
  needed for these tests, not started).
- The lib opened the shell from `/etc/qcom/dsp/cdsp/fastrpc_shell_unsigned_3` (the patched default
  search path works). Unsigned PD created: "spawn time 24461 us, load time 6354 us".
- `hap_example` fails at `HAP_mem` `hap_example_mem_dmahandle` with **0x4e = `AEE_EBADPERMS`**
  ("Bad FILE/MAP/MEM permissions"), same on unsigned PD, signed PD and v75. The other `hap_example`
  parts (FARF, HAP_perf) pass. Likely the DMA-handle mapping path: there's no `/dev/dma_heap`, so
  rpcmem uses `FASTRPC_IOCTL_ALLOC_DMA_BUFF` and the DSP refuses the map permissions. Doesn't block
  plain compute offload (calculator, multithreading).
- Harmless noise: `get_non_preload_lib_names Failed (No such file or directory)`,
  `remote_munmap64 failed 0x8000040d` + kernel `unmmap pt … ERROR` at session teardown, missing
  `fastrpc_test.farf`.
- **Signed PD works** (`sudo`, `/dev/fastrpc-cdsp-secure`, `fastrpc_shell_3`): calculator and
  multithreading pass. So the auth error that was expected didn't happen: either the fastrpc_test
  skels pass the signed-PD check here or this firmware doesn't enforce it for these skels. Not
  investigated further.
- **v75 skels also run** (2/3, same 0x4e), so `-a v75` is not a negative control on this NSP.

### fastrpc-healthcheck: why "Missing shell build ID"

From `test/fastrpc_healthcheck.c` (v1.0.10): `find_shell_build_id()` and
`scan_yaml_shell_availability()` only look in `<CONFIG_BASE_DIR>/<DSP_LIBRARY_PATH from YAML>/cdsp`.
The YAML is found in `<CONFIG_BASE_DIR>/conf.d/*.yaml` (= `/etc/qcom/conf.d/`), matching a
`machines:` entry exactly against `/sys/firmware/devicetree/base/model`
(`Acer Aspire 14 AI (A14-11M)`). `--lib-path`/`DSP_LIBRARY_PATH` only feed the generic
"modules present" check. `/etc/qcom` currently has only `dsp/` and `firmware/`, so SignedPD and
UnsignedPD show "No". The firmware side is fine: the uncompressed
`/etc/qcom/firmware/qcom/x1p42100/ACER/A14-11M/qccdsp8380.mbn` and both shells contain
`CRMBuilds/CDSP.HT.2.9.c1-00046-HAMOA-1_20250122…`.
**Fix for `npu.nix` (not applied):** add `environment.etc."qcom/conf.d/aspire14.yaml"` with roughly
`machines: ["Acer Aspire 14 AI (A14-11M)"]` + `DSP_LIBRARY_PATH: dsp/` (the path is joined to
`/etc/qcom/`). Check the exact schema against the upstream `conf.d` examples and the lib's
`fastrpc_config_parser` before adding it, because the main lib reads the same dir.

## Metrics for a btop NPU / video panel

All verified on the laptop:

| Metric | Source | Access | Notes |
|---|---|---|---|
| CDSP state | `/sys/class/remoteproc/remoteproc1/{name,state}` (`cdsp`, `running`) | world-readable | find by `name == cdsp`, don't hardcode the index; also `recovery`, `firmware` |
| CDSP busy % | `/sys/kernel/debug/qcom_stats/cdsp`: `Count`, `Last Entered At`, `Last Exited At`, `Accumulated Duration` | **root** (debugfs) | ticks are 19.2 MHz (measured 19203 ticks/ms). Accumulated includes the in-progress sleep, so `busy% = 100·(1 − Δaccum/(19.2e6·Δt))`. Idle: ~0 % busy; 3× fastrpc_test: Δsleep 0.16 s over 3.8 s → ~96 % awake, Count +61. It's "awake", not HVX/HMX load |
| NSP temperature | thermal zones `nsp0-thermal` … `nsp3-thermal` (zones 25-28) | world-readable | |
| Video (Iris) temperature | `video-thermal` (zone 12) | world-readable | |
| Iris busy | `/sys/bus/platform/devices/aa00000.video-codec/power/runtime_active_time` (ms) + `runtime_status` | world-readable | Δactive/Δt ≈ busy, inflated by the ~2-3 s autosuspend delay |
| NPU clients | count `/proc/*/fd` links to `/dev/fastrpc-cdsp*` (like nvtop's process list) | own processes only unless root | |
| Other subsystems | `qcom_stats/{adsp,apss,…}`, `ddr_stats` | root | same format; `ddr_stats` has per-frequency residency |

Not available: per-PD/per-session fastrpc counters (no debugfs/sysfs in the upstream driver), CDSP
clock/DCVS (DSP-internal; would need sysmon via `libsysmon*_skel` + `cdsprpcd`), HVX/HMX
utilization. `/sys/kernel/debug/remoteproc/remoteproc1/` has `crash`/`recovery`/`coredump`
(control files, don't touch from a monitor). The CDSP device has no runtime PM
(`runtime_status=unsupported`). `/sys/class/devfreq` has only `3d00000.gpu`.

## Thermal log

Max cpu/gpu zone stayed 45-58 °C during all of my tests (each run ≤ 2 s of load). One exception,
not caused by me: from ~22:53 to 22:57 another agent's `stress-ng` (root, 8 workers) held the SoC at
**94-95 °C** for ~3-4 min. That's above the 90 °C passive trip, so the trip throttles but doesn't
keep it below 90 under full load. I paused until it ended and the SoC was < 60 °C (22:58:44).

## Other agents' events seen in the log (not caused by these tests)

- 217.78 s: **kernel Oops** `Unable to handle kernel paging request` in `msm_get_group_name+0x30`
  ← `pinmux_pins_show` (root `cat` of debugfs pinctrl `pinmux-pins`). Kernel is tainted `D`
  since then. TLMM debugfs bug worth recording in the regression notes.
- camss `vfe_src_pad_code` WARN storm (see above).

## Recheck on gen 35 (2026-12-03)

- **Decode:** still fine — `ffmpeg -c:v h264_v4l2m2m -i /tmp/t.mp4 -f null -` succeeds on a 1280×720
  H.264 file (`DECODE_OK`).
- **Encode: broken above 480p.** `h264_v4l2m2m` encoder:
  - 640×480 → rc=0
  - 1280×720 → **rc=139 (SIGSEGV)**
  - 1920×1080 → **rc=139 (SIGSEGV)**
  Reproduced with raw NV12 input (`-f rawvideo -pix_fmt nv12`) so it is not an ffmpeg filter
  conversion path. Node: `/dev/video1` `qcom-iris-encoder`; formats out: `NV12`, `Q08C`.
  The earlier "H.264/HEVC encode works" claim in `test-iris-npu-gen8.md` was measured with a
  smaller frame or a different tool; treat encode as **partial** until the crash is fixed.
