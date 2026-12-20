# Gen 9 test (botsnap, one-shot boot)

_2026-12-02, 23:23–23:35 CET. System `zr3ccrjs…-nixos-system-botsnap-26.11.20260920.44a9189`, kernel 7.3.3 (booted = current). Tested over SSH as botmain. There was no reboot, no config change and no audio playback. The only module touched was `ov05c10` (unbind/unload/reload). The permanent `ec-temp-feeder` is dead (known bug) and `ec-temp-feeder-tmp` is active. The hottest zone stayed between 35.7 and 37.4 °C the whole time._

## Summary

| # | Test | Result |
|---|---|---|
| 1a | Webcam kernel side: chip id, no `Unsupported HW version` WARN | **PASS** |
| 1b | `/dev/dma_heap/system` + video ACL | **PASS** |
| 1c | `media-ctl -p`, `cam -l` | **PASS** |
| 1d | `cam -c1 --capture` as botmain (no root needed) | **PASS** (24 fps, 2880x1808 ABGR8888) |
| 1e | Image | **Usable, upside down** (needs `rotation = <180>`). Dim, slight green cast, visible noise (uncalibrated SoftISP) |
| 1f | Late probe (`ov05c10` reload) | **PASS** (chip id read, no "stuck off"), capture works afterwards |
| 1g | WirePlumber: camss hidden / libcamera camera listed | **FAIL**: camss is hidden, but the hide rule **stalls WirePlumber's event queue** (see below). No libcamera camera node. |
| 2 | Speaker limiter sink | **PARTIAL**: filter graph loads with no LADSPA errors and targets the right sink. But no ALSA sink exists (profile stuck at "off", same root cause as 1g), so it isn't linked, and the default sink is unset. It also unloads itself when the target is missing. |
| 3 | btop / nvtop | **PASS** |
| 4 | NPU `fastrpc_test` | **2/3** (unchanged; `hap_example` still 0x4e) |
| 5 | Locale | **PASS** (as configured) |
| 6 | Health | **PASS** (known items only) |

## 1. Webcam

- dmesg: `ov05c10 5-0010: OV05C10 chip id 0x43055610` at 4.55 s. **No** `vfe_src_pad_code` / "Unsupported HW version" WARN. The only camss noise is the old `Entity type for entity msm_tpg0..2 was not initialized!`.
  - The one WARN this boot is `panel-edp.c:829 panel_edp_probe` (deferred probe). It was also in the previous boot, so it isn't from gen 9.
- `system_heap` is loaded. The node is `crw-rw----+ root fastrpc /dev/dma_heap/system`, and `getfacl` shows `group:video:rw-`. botmain is in `video` and `fastrpc`.
- `media-ctl -p`: the sensor pad is `SGRBG10_1X10/2888x1808`, linked csiphy4 -> csid0 -> vfe0_rdi0. Before libcamera configures them, the other pads still show the UYVY default.
- `cam -l`: `1: Internal front camera (/base/soc@0/cci@ac16000/i2c-bus@1/camera@10)`. libcamera 0.7.2 prints the warnings you'd expect:
  - no static sensor properties
  - no rotation control (defaults to 0)
  - no `ov05c10.yaml` (uses `uncalibrated.yaml`)
  - no sensor helper
- Capture as botmain: 10 frames, then 125 frames (about 5 s), at a steady **24.1 fps**. Stream `2880x1808-ABGR8888`, input `2888x1808-GRBG-10-CSI2P` stride 3616, SoftISP on the GPU (EGL, Adreno X1-45). There were no kernel messages during capture. Root wasn't needed, so no root comparison was made.
- Frames are in `/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/webcam-gen9/`, as PPM plus 1/4-scale PNG, with `…000124-rot180-x3.png` rotated and brightened. The room was dimly lit at night.

  | frame | mean R/G/B | clipped | adj. pixel diff (G) |
  |---|---|---|---|
  | 0 | 18/18/18 | 0 % | 0.8 |
  | 12 (0.5 s) | 45/48/45 | 0 % | 3.5 |
  | 30 | 47/50/47 | 0 % | 4.2 |
  | 60 | 42/44/42 | 0 % | 2.1 |
  | 124 (5 s) | 42.5/44/42.5 | 0 % | 2.3 |

  - **AE** converges in about 0.5 s, overshoots slightly and settles by about 2.5 s. The image stays dark (mean about 43/255) in a dim room. Gain is probably near its limit (gain 128–1984, exposure 4–1827 lines).
  - **AWB**: neutral apart from a small green bias (G about 4 % high). Colours look desaturated and grey-green.
  - **Noise**: chroma/luma noise is visible when brightened. That's expected for a dim scene, uncalibrated black level and no denoise.
  - **Orientation: upside down.** Rotated 180°, the scene is correct (fan upright on the desk, bed, posters on the wall). Add `rotation = <180>;` to `camera@10`, and libcamera will then rotate/flag it. A plain V-flip can't be ruled out from this scene (no readable text). Check with text in front of the camera.
- Late-probe test:
  1. `modprobe -r ov05c10` first failed ("in use"). sddm's WirePlumber (libcamera) held `/dev/media0` and the `v4l-subdev*` fds. With that stopped, camss still holds a module ref through the bound subdev.
  2. So I stopped sddm's wireplumber, ran `echo 5-0010 > /sys/bus/i2c/drivers/ov05c10/unbind`, then `modprobe -r ov05c10 && modprobe ov05c10`.
  3. Result: `OV05C10 chip id 0x43055610` at 480.5 s, **no "mclk4 stuck off"**. The sensor rebound to camss, and a 24-frame capture afterwards ran at 24 fps.
  4. Separately, `echo on > /sys/bus/i2c/devices/5-0010/power/control` with camss suspended resumed cleanly (`active`) with nothing in dmesg.
  5. sddm's pipewire/wireplumber were restarted afterwards, which put them back in their boot state.

### WirePlumber: the camss hide rule stalls the event dispatcher (FAIL, gen-9 regression)

- `sddm` session (`wpctl status`, pid 1299) and botmain's session (started by hand for the test, then stopped again):
  - Video: only Iris Decoder/Encoder are listed. The 11 camss devices are hidden, but **there is no libcamera camera**.
  - Audio: `Built-in Audio` exists, but **no sinks or sources**, and the active profile is **`off`**. No default devices.
- Cause: in WirePlumber 0.5.17, `scripts/monitors/v4l2/create-device.lua` is an `AsyncEventHook`. Its `device.disabled` branch logs and then does `return` **without `transition:advance()`**:

  ```lua
  if cutils.parseBool (properties ["device.disabled"]) then
    log:notice ("V4L2 device " .. properties["device.name"] .. " disabled")
    return
  end
  ```

  The libcamera and node variants (`create-node.lua`, `libcamera/create-device.lua`) do call `transition:advance()`.
- Effect: the first disabled camss device leaves its event unfinished forever, and every later event in the dispatcher queue stays waiting. With `WIREPLUMBER_DEBUG=D` you see:
  - `pushing event 'create-libcamera-device'` / `pushed event`, but `name-device`/`create-device` never run;
  - `device-added` events (`device/select-profile`, `device/select-route`) are pushed and never run;
  - only **one** "V4L2 device … disabled" notice per WirePlumber start, not 11.
- That's why there is no libcamera node, the ALSA profile stays `off`, there's no speaker sink and no default sink.
- In gen 8 the rule never matched, so this didn't happen. **Gen 9 is probably silent in a desktop session too** (not checked in a real Plasma login).
- Fix options (pick one):
  1. Hide at **node** level instead. `create-node.lua` advances correctly. Example: `monitor.v4l2.rules = [{ matches = [{ "api.v4l2.cap.driver" = "qcom-camss" }] (or "device.product.name"); actions.update-props."node.disabled" = true }]`. Check which props the node sees. Note that libcamera/v4l2 dedup (`register_cam_node`) happens before node creation, so check that libcamera still wins.
  2. Override the script: put a patched copy of `monitors/v4l2/create-device.lua` with `transition:advance()` added in `/etc/xdg/wireplumber/scripts/monitors/v4l2/`, or patch the `wireplumber` package (a small overlay patch). This is the actual upstream bug and is worth reporting or checking upstream.
  3. Drop the rule (back to gen-8 behaviour: 11 raw camss devices shown, but everything works).

## 2. Speaker limiter (no playback)

- `/etc/pipewire/pipewire.conf.d/60-speaker-protect.conf` is loaded by both sddm's and botmain's pipewire.
- PIPEWIRE_DEBUG=3: all 4 `bq_highpass` load. `fast_lookahead_limiter_1913.so` opens from `pipewire-ladspa-plugins/lib/ladspa` (`LADSPA_PATH` is set on the unit), and the graph links as designed. **No LADSPA errors.**
- In sddm's pipewire, `speaker_protect_in` ("Speakers (protected)", Audio/Sink, priority.session/driver 2000) and `speaker_protect_out` (`target.object = alsa_output.platform-sound.HiFi__Speaker__sink`, `node.passive`, `node.dont-reconnect`) exist.
- **Not linked and not default.** The target sink doesn't exist, because the ALSA profile is `off` due to the WirePlumber stall above. "Default Configured Devices" is empty.
- **Fragile:** when the target is missing and something processes the link, the stream fails with `mod.filter-chain: error: target not found` and the **module unloads itself** until pipewire restarts.
  - This happened in botmain's SSH session, which has no seat ACL on `/dev/snd`, so there was no ALSA device at all.
  - It also happened in sddm's session after restarting wireplumber alone. I restarted sddm's pipewire afterwards, which brought the filter back.
  - Consider removing `node.dont-reconnect = true`, so the stream waits/re-links instead of erroring. The risk of falling back to another sink is low: with `node.passive`, a fallback would only be HDMI/headphones. Or make the WirePlumber linking rule explicit.
- Retest after the WirePlumber fix:
  - the speaker sink exists
  - `speaker_protect_out` links to it
  - `@DEFAULT_AUDIO_SINK@` = `speaker_protect_in`

## 3. btop / nvtop

- `btop` -> `/nix/store/mmq4qzca…-btop-1.4.7`, the same path as the tested build in `btop-gpu.md`. `btop --version`: 1.4.7, `-DBTOP_GPU=ON`. The binary contains `Adreno X1-45`, `qualcomm`, `drm-engine-gpu`.
- `script` pty run (120x40, 5 s, throwaway config `shown_boxes = "gpu0 cpu"`, legacy `shown_gpus` default): renders the GPU box `Adreno X1-45`, clock 0/710/806 MHz, `VRAM usage:` line. The user's `~/.config/btop/btop.conf` still has the legacy `shown_gpus = "nvidia amd intel apple"`; the migration handles that.
- `nvtop --version`: 3.3.2. A 3 s pty run shows nvtop's MSM notice dialog ("does not yet support reporting all data for MSM GPUs…"), so the MSM GPU is detected.

## 4. NPU

`fastrpc_test -d 3 -U 1 -t linux -a v68` (botmain):
- `[PASS] libcalculator.so`, `[PASS] libmultithreading.so`
- `[FAIL] libhap_example.so (0x4e)`: still `hap_example_mem_dmahandle` `AEE_EBADPERMS`
- Kernel: `fastrpc-cb … compute-cb@1: unmmap pt 0x1ff400000 ERROR`

So `/dev/dma_heap/system` (now present, botmain in `fastrpc`) did **not** fix it. The 0x4e comes from the DSP side (`HAP_mem` mapping permissions), not from heap access. Same 2/3 as gen 8.

## 5. Locale (botmain, `bash -l`)

LANG=en_US.UTF-8, LC_NUMERIC=C.UTF-8, LC_TIME/MONETARY/PAPER/MEASUREMENT/NAME/ADDRESS/TELEPHONE=en_DK.UTF-8:
- `date` -> `2026-12-02T23:29:10 CET`
- `printf "%'.2f" 1234.5` -> `1234.50` (no grouping, "." decimal)

This matches `aspire14.nix`. `fish` is not installed on the laptop; the login shell is bash.

## 6. Health

- `systemctl --failed` and `--user --failed` are empty. `ec-temp-feeder` is inactive (Result: exit-code, the known bug) and isn't listed as failed. `ec-temp-feeder-tmp` is active.
- `journalctl -b -p err` has only known items:
  - pmic-glink device-link errors
  - `qcom-apm … CMD timeout for [1001021]`
  - `linux,cma-default` skipped (cma= param)
  - dbus-broker duplicate-name notices
  - fastrpc_test's userspace errors from test 4
- Also present: `panel-edp.c:829` WARN (also in the previous boot) and an ntfs3 mount at 173 s ("recommended to use chkdsk", not from this test).
- RTKit isn't running (`org.freedesktop.DBus.Error.ServiceUnknown` in pipewire/wireplumber), so audio threads get nice 0 / rt prio 1. Consider `security.rtkit.enable = true`.

## What to fix for gen 10

1. **WirePlumber camss hide rule (blocker for audio + camera in PipeWire):** switch it to a node-level `node.disabled` rule, or ship a fixed `create-device.lua`, or drop the rule.
2. `rotation = <180>;` on `camera@10` (confirm upside down vs V-flip with text first).
3. speaker-protect: consider dropping `node.dont-reconnect`. Then verify link and default sink in a real session.
4. Optional: `security.rtkit.enable = true`. An `ov05c10.yaml` tuning file / sensor helper would help colour and black level.
