# EL1 regression battery — gen 21 (trim kernel), 2026-12-03

Full regression on the **default** boot, no reboot performed, default boot entry untouched.

| | |
|---|---|
| Boot | generation 21, `nixos-66003e66…-…`, `Aspire14-trim` |
| Toplevel | `/nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-nixos-system-botsnap-26.11.20260920.44a9189` |
| Kernel | `7.3.3 #1-NixOS SMP PREEMPT` (from the trim kernel) |
| Uptime at start / end | 0:07 / 0:14 |
| Boot cmdline | `… cma=128MB mem_sleep_default=s2idle panic=10 root=fstab loglevel=4 lsm=landlock,yama,bpf` |
| `bootctl list` | `Generation 21 … (default) (selected)` — unchanged |
| Run window | 2026-12-03 03:17–03:26 CET, laptop owned exclusively for this run |

EL1 vs EL2: not probed here (EL2 entry *presence* checked in row 10; no EL2 boot). The
Gunyah/EL1 nature of the default boot is the premise from the plan (§8).

Verdict: **PASS — 10/10 groups pass, no functional regression.** Two cosmetic/known
log items and one test-harness quirk are listed under [Regressions / notes](#regressions--notes).

## Results

| # | Check | Command | Result | Verdict |
|---|---|---|---|---|
| 1a | Failed units | `systemctl --failed --no-legend` | no output (0 units), rc 0 | **PASS** |
| 1b | Boot time | `systemd-analyze` | 9.787 s fw + 5.653 s loader + 0.543 s kernel + 2.164 s initrd + 3.851 s userspace = **22.000 s**; graphical.target at 3.848 s | **PASS** |
| 1c | Watchdog | `cat /sys/class/watchdog/watchdog0/state`, `…/timeout` | `active`, timeout `30` s | **PASS** |
| 1d | pstore backend | `sudo ls -la /sys/fs/pstore/` | dir exists, empty (`total 0`); dmesg: `pstore: Registered ramoops as persistent store backend`, `ramoops: using 0x100000@0x900000000, ecc: 16` | **PASS** |
| 1e | Oops / taint | `sudo dmesg \| grep -iE "oops\|taint\|camss\|panel-edp"` | no `Oops`, no `BUG:`, no `Unable to handle`; `Tainted: G O` (WARN trace at probe); `/proc/sys/kernel/tainted` = `4608` (0x1200 = WARN + OOT_MODULE); **no DIE/BAD_PAGE bit** | **PASS** |
| 1f | CAMSS (1b) | `sudo dmesg \| grep -c vfe_src_pad_code` | **0** (was ~90 on gen 8); only 3 × `Entity type for entity msm_tpg{0,1,2} was not initialized` | **PASS** |
| 2a | Wi-Fi link | `iw dev wlP4p1s0 link` | connected to `boostiest booster`, 2462 MHz ch 11, −50 dBm, RX/TX HE-MCS 7/11 NSS 2 | **PASS** |
| 2b | Wi-Fi ping | `ping -c 4 -W 2 1.1.1.1` | 4/4 received, 0 % loss, 14.8/17.1/20.8 ms (min/avg/max) | **PASS** |
| 2c | Bluetooth | `bluetoothctl show` | `9C:C7:D3:E9:71:2F` public, `Powered: yes`, `PowerState: on`, name `botsnap`, central+peripheral | **PASS** |
| 2d | BT scan (6 s) | `bluetoothctl --timeout 6 scan on` | discovery started; 3 devices incl. `B0:A6:04:07:82:7E` (`BOTSnap-BLE-test`) at −54 dBm | **PASS** |
| 2e | Ethernet | `ip -br a show enu2` | `enu2 UP 192.168.50.84/24` (+ IPv6) | **PASS** |
| 3a | ALSA card | `cat /proc/asound/cards` | card 0 `X1E80100-ACERAsp` (`SX1-AspireA14_11M-6.0-Tiguan_SX1`), 314 controls | **PASS** |
| 3b | Protected sink | as sddm: `wpctl status` | `* 103. speaker_protect_in` present **and default**; default source `* 45. aspire_mic_ns_source`; filter chain `filter-chain-1245-31` loaded | **PASS** |
| 3c | Playback 10 s | as sddm: `pw-play --target speaker_protect_in --volume 0.3 /tmp/say.wav` | rc 0, wall 6.6 s for the 6.35 s clip (`say.wav`: mono 22.05 kHz 16 bit, 6.35 s). PA volume was `6/6` before and after (limit is 6, not raised) | **PASS** |
| 3d | NS mic capture | as sddm: `pw-record --target aspire_mic_ns_source --format s16 --rate 48000 --channels 2 /tmp/ns-t4.wav` (7 s) | 1 333 292 B ≈ 6.9 s, live; −64.6 dBFS, 2 % zeros (quiet room, nobody speaking); L=R bit-identical (DeepFilterNet is mono by design) | **PASS** |
| 3e | Raw two-mic check | `sudo /tmp/cap.sh 1 4 t4raw` then `tools/mics2/ana.py` | mux0=1, mux1=4; ch0 **−49.9** dBFS HF-clean (4–16 k = −65.1), ch1 **−45.3** dBFS with HF hump (4–16 k = −48.6); 1–4 k correlation 0.002, 300–1 k −0.13 → two distinct mics (deck + lid) | **PASS** |
| 4a | Camera enumeration | `cam -l` | `1: Internal front camera (/base/soc@0/cci@ac16000/i2c-bus@1/camera@10)`, libcamera 0.7.2, `ov05c10` | **PASS** |
| 4b | 5 s camera capture | `cam -c1 --capture=120 --file=/tmp/t4s-#.ppm` | 120/120 frames, **24.1 fps ≈ 4.98 s**, 2880×1808 ABGR8888 (20.8 MB/frame); files removed after | **PASS** |
| 5a | Iris nodes | `cat /sys/class/video4linux/video*/name` | `video0 = qcom-iris-decoder`, `video1 = qcom-iris-encoder`; video2–12 are `msm_vfe*` CAMSS nodes | **PASS** |
| 5b | H.264 decode | `ffmpeg -c:v h264_v4l2m2m -i ~/iris-test/h264.mp4 -pix_fmt nv12 -f md5 -` | full file rc 0; md5 `562a7c5412255badab04bf4f87bde728` == software `h264` decode (bit-exact, 1080p) | **PASS** |
| 6a | Vulkan | `vkmark --winsys headless -b cube:duration=2 --present-mode fifo` | Adreno X1-45, `[cube] FPS: 26842`, vkmark Score 26842 | **PASS** |
| 6b | GL (freedreno) | `eglinfo -B -p surfaceless` | `freedreno` / `Adreno X1-45` / OpenGL 4.6 Core+Compat, GLES 3.2, Mesa 26.2.3 | **PASS** (see note) |
| 6c | DRM | `drm_info \| head -20` | `/dev/dri/card1`, driver `msm 1.13.0`, atomic/universal-planes/writeback caps | **PASS** |
| 7a | NPU health | `fastrpc-healthcheck` | CDSP **Online**, SignedPD Yes, UnsignedPD Yes, FastRPC Yes; firmware `CDSP.HT.2.9.c1-00046-HAMOA-1_20250122_010216`; system heap available | **PASS** |
| 7b | NPU test | `fastrpc_test -d 3 -U 1 -a v68` | **2/3 passed**, 1 failed: `libhap_example.so` error `0x4e` on `hap_example_mem_dmahandle` (known EL1 HAP_mmap failure); `libmultithreading.so` PASS | **PASS (expected 2/3)** |
| 8a | EC sensors | `hwmon40` (`acer_aspire_ec`) | idle temp1–4 = 42.0/42.0/…, `fan1=4800`, `fan2=4500` (labels `Fan 1`/`Fan 2`); after load 47.0/46.0/44.6/44.6 °C, fan1 4900→5400 | **PASS** |
| 8b | Fan under load | `stress-ng --cpu 8 --timeout 60` (0.22.00), 2 s sampling | stress-ng 8/8 passed, `successful run completed in 1 min`; fan1 4800 → 4900 (4 s) → **5400 (6 s)** → 6200 (14 s); fan2 4500 → 5500 (14 s). **fan1 > 5000 within 15 s: yes (6 s)**; max temp over all hwmon = 67.4 °C, no throttle/abort messages | **PASS** |
| 9a | Battery | `upower -d` | COSMX KT0030B003 / AP22ABN, 58.08 Wh (design 55.7), **100 %**, 13.261 V, 30.4 °C, 21 cycles, state `fully-charged`, energy-rate 0 W | **PASS** |
| 9b | Charge threshold | `charge-threshold-supported` | **yes**; upower reports start/end 75 %/80 % (that is the `CHARGE_LIMIT="75,80"` udev metadata in `battery.nix`) | **PASS** |
| 9c | Charger / power | `sysfs qcom-battmgr-*` | `bat/power_now = 0` W, status `Not charging` (full); `usb/online = 1` (USB-C PD), `ac/online = 0`. Actual charge limit is **off** (`charge_control_end_threshold = 100`, start 0) — `aspire.battery.chargeLimit` defaults to `null` | **PASS** (see note) |
| 10 | EL2 entries present | `sudo bootctl list \| grep -i el2` | **4** entries: `NixOS (el2)` gens **20, 21, 22, 23** (gen 21 default = non-EL2). Not booted, nothing armed | **PASS** |

## Evidence excerpts

```
$ systemd-analyze
Startup finished in 9.787s (firmware) + 5.653s (loader) + 543ms (kernel) + 2.164s (initrd) + 3.851s (userspace) = 22.000s

$ sudo dmesg | grep -iE "oops|taint|camss|panel-edp"
[    3.580490] pstore: Registered ramoops as persistent store backend
[    4.458745] qcom-camss acb7000.isp: Entity type for entity msm_tpg0 was not initialized!
[    4.458748] qcom-camss acb7000.isp: Entity type for entity msm_tpg1 was not initialized!
[    4.458751] qcom-camss acb7000.isp: Entity type for entity msm_tpg2 was not initialized!
[    4.584684] WARNING: drivers/gpu/drm/panel/panel-edp.c:829 at panel_edp_probe+0x388/0x570 [panel_edp], CPU#4: kworker/u34:4/108
[    4.584800] CPU: 4 UID: 0 PID: 108 Comm: kworker/u34:4 Tainted: G           O        7.3.3 #1-NixOS PREEMPTLAZY
[    4.584803] Tainted: [O]=OOT_MODULE
# vfe_src_pad_code count: 0

$ sudo /tmp/cap.sh 1 4 t4raw
t4raw   : values=1   : values=4
$ python3 tools/mics2/ana.py t4raw.wav ns-t4.wav
t4raw.wav  | full -49.9/-45.3 zero% 0/0 | 100-300: -53.9/-50.8 r=0.689 | 300-1000: -59.2/-57.6 r=-0.132 | 1000-4000: -59.3/-59.6 r=0.002 | 4000-16000: -65.1/-48.6 r=0.089 | phat lag 1 smp peak 0.25
ns-t4.wav  | full -64.6/-64.6 zero% 2/2 | ... all bands r=1.000 | phat lag 0 smp peak 0.66

$ vkmark --winsys headless -b cube:duration=2 --present-mode fifo
    Device Name:    Adreno X1-45
[cube] duration=2: FPS: 26842 FrameTime: 0.037 ms
                                   vkmark Score: 26842

$ fastrpc_test -d 3 -U 1 -a v68
[FAIL] libhap_example.so (error code: 0x4e)
Test PASSED
[PASS] libmultithreading.so
  Total tests run: 3  Passed: 2  Failed: 1

$ stress-ng --cpu 8 --timeout 60
stress-ng: info: passed: 8: cpu (8) | failed: 0 | successful run completed in 1 min
fan1: 4800 (idle) 4900@4s 5400@6s 6200@14s ... 6200@60s
```

## Regressions / notes

- **No functional regressions found.** Nothing failed, no unit failed, no Oops, no reboot,
  default entry still gen 21.
- **Fixed vs gen 8:** the ~90 × `WARNING: camss-vfe.c:418 vfe_src_pad_code … Unsupported HW version: 11`
  are gone (count 0). Only the 3 cosmetic `msm_tpg{0,1,2}` "Entity type … not initialized" lines remain.
  Matches plan item 1b: patch 2561 covers `CAMSS_X1P42100`; the TPG lines are unrelated to it.
- **Known-open, unchanged (not regressions):**
  - `panel-edp.c:829` WARN still fires once per probe (4 lines at boot). Expected — the panel has no
    table entry; this is the VRR/task-2 upstream patch work, harmless.
  - `ramoops: uncorrectable error in header` × 7 at 3.58 s. Cosmetic: the backend registers and
    `/sys/fs/pstore` is empty, so no crash record is lost (plan item 1c).
  - Taint `0x1200` = `TAINT_WARN` (bit 9, from the panel-edp WARN) + `TAINT_OOT_MODULE` (bit 12,
    `hid_acer_aspire_kbd`, `acer_aspire_ai_ec`, `qcom_battmgr`). **No DIE (bit 7) / BAD_PAGE (bit 5)**,
    i.e. no oops taint. The WARN trace itself prints `Tainted: G O`.
- **Test-harness quirks (not regressions):**
  - `glxinfo -B` cannot run: there is no X server (SDDM greeter is `kwin_wayland`, `/tmp/.X11-unix`
    empty). `eglinfo -B -p surfaceless` (freedreno, Adreno X1-45, Mesa 26.2.3) is the equivalent
    evidence and matches gen 8. `glxinfo` itself is **N/A**, not FAIL.
  - `vkmark --winsys headless` with the default present mode (`mailbox`) hung past 120 s; with
    `--present-mode fifo` it ran normally. Headless has no display vblank, so mailbox blocks — always
    pass `--present-mode fifo` (or `immediate`, which the device rejects) for headless runs.
  - `botmain` is not in group `audio`, so raw ALSA (`amixer`, `arecord -D hw:0,3`) as `botmain`
    fails with `Invalid card number '0'` / `ENOENT`; the card is owned by the seat (ACL `+` for
    sddm). All raw-sound checks were run as `sddm`/`sudo` per §3.8/`HANDOFF-mics`. Pre-existing
    environment property, not a gen-21 change.
  - Wi-Fi associated on 2.4 GHz ch 11 (−50 dBm) instead of 5 GHz — same as the gen-8 run; NM's
    choice, not investigated here. Throughput (HE-MCS 11, 286.7 Mbit/s tx) and ping are fine.
  - Battery is at **100 %** and the charge limit is **off** (`sysfs 0/100`). upower's reported
    "start 75 / end 80" is the udev `CHARGE_LIMIT` metadata from `battery.nix`, not the live
    firmware state; `aspire.battery.chargeLimit` is `null` by default, so charging to 100 % is the
    configured behaviour. The real limit must be enabled deliberately (KDE battery setting or the
    option); `charge-threshold-supported: yes` confirms the hardware path is present.
- **Not run (out of scope for T4):** suspend/s2idle (needs explicit owner approval; §8), mic-mute
  key (needs a person), `clinfo`/`clpeak` (not installed; vkmark covers the GPU).
- Laptop released after the run; no reboot, no `set-default`, no one-shot armed.
