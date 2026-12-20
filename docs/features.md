# Features

Per subsystem, with what was verified on the Acer Aspire 14 AI.

## Display

- Panel: 1920×1200, 120 Hz native, 30–120 Hz range reported in the EDID.
- The DPU has an `VRR_ENABLED` CRTC property; the driver updates the
  interface vertical total at the next commit when it is set, with no modeset.
- The connector advertises `vrr_capable` from the EDID range, so userspace can
  discover it.
- Measured with a KMS flip client: `VRR_ENABLED=1` → 48 fps,
  `VRR_ENABLED=0` → 120 fps at the same mode.
- Brightness goes through the panel backlight; DPMS works.
- MDP core clock: the 1920-wide mode runs on two layer mixers, and patch 2630 charges
  the clock per mixer, so the MDP runs at 172 MHz instead of 325 MHz (no underruns at
  120 Hz, across DPMS cycles or a fullscreen GL soak). `msm.dpu_lm_split_clk=0` turns it
  off.
- HDMI (DP2 → DP-to-HDMI bridge): EDID works, no picture yet. See the README and
  `lab/notes/hdmi-no-signal.md`; `nixos/hdmi-lanes.nix` adds a test boot entry with the
  other PHY lane order.

## Audio

- WSA884x speaker amplifiers, WCD9385 codec, headset jack detection.
- DMIC capture (deck array and the lid pair).
- A high-pass/limiter sink protects the speakers, and an echo-cancel + noise
  suppression virtual source is offered for calls.
- After hibernation, speakers and mic both work. Tested by playing a 1 kHz tone through the
  speakers and recording it with the internal mic, before and after a restore.
- The speaker-protection helper's boot-time warm-up can collide with WirePlumber opening the
  speaker ("Device or resource busy"). The speaker sink was then missing until WirePlumber
  restarted, so the helper now checks for it after the warm-up and restarts WirePlumber if
  needed.
- DSP speaker protection with V/I feedback (`nixos/speaker-vi.nix`: in the normal system
  with `aspire.speakerVi.asDefault`, else the `spk-protect` boot entry), ported from
  [x1e-speakers](https://github.com/justririll/x1e-speakers) by Kirill Mitrofanov
  (patches 2661-2667, the V/I service and DT overlay; credits in
  `nixos/speaker-vi/CREDITS`). SP and SP_VI run with the Acer calibration, the WSA884x
  amplifiers feed back voltage/current, and the DSP's coil temperature estimate reacts
  (verified with test thermal targets). The Acer calibration needs two fixes for Linux: the
  V/I sense constants rescaled to the wsa884x sense gains, and a per-unit cold R0
  (`lab/notes/dsp-speaker-protection.md`). The topology carries vendor calibration, so it
  comes from the optional vendor firmware tree; without it the entry is not built.

## Camera

- OV05C10 sensor through CAMSS/CCI, libcamera SoftISP with a tuning file in
  `camera/`.
- Both sensors have HFLIP/VFLIP controls. The default (no flip) is the upright picture
  on this laptop; the drivers were written for modules mounted the other way round. The
  OV05C10's Bayer order follows the flips, and its DT `rotation` is 0.
- IR camera, HM1092 (CCI0 `0x24`). It streams 560×360 Y10P at ~23.8 fps
  (CSIPHY0 → CSID0 → VFE0 RDI0; `lab/tools/laptop/irshot.sh`). Exposure, gain and test
  pattern work.
- IR illuminator: a TI LM3644 at CCI0 `0x63` (`pkgs/leds-lm3644`, LED `ir:torch`). Both
  outputs light the same emitter, as a torch capped at 50 mA each in the DT. The sensor
  driver lights it while streaming; `hm1092.ir_led=0` turns that off. The chip is on the
  IR module rails and only powered while it is lit.
  - Measured in a dark room, maximum exposure and gain: mean frame level 32 without the LED,
    about 160 with it.
- IR camera for V4L2 apps: run `ir-camera-setup`, then open `/dev/video-ir`. It routes the
  sensor through CSID1/VFE1, where the CSID unpacks the 10-bit data into 16-bit `Y10`
  pixels (patch 2563). No CPU conversion happens, and OpenCV's
  `VideoCapture("/dev/video-ir")` works as is. The webcam can run at the same time.
  libcamera disables the route when it enumerates cameras (PipeWire does at login), so
  run the setup right before use.
- HM1092 analogue gain is linear in 1/16 steps (16 = 1x … 1984 ≈ 124x). The register is
  `2^coarse × (1 + fine/16)`.
- libcamera/PipeWire: libcamera is patched with a mono path in the SoftISP
  (`pkgs/libcamera/softisp-mono-10bit-packed.patch`, CPU and GPU shader), so the IR camera
  is a normal processed camera, "Built-in IR Camera" in PipeWire. It is shown on the GPU at
  24 fps.
  - The patched library is swapped into the closure (`system.replaceDependencies`) instead
    of rebuilding PipeWire and everything that depends on it.
- V4L2 devices "Webcam" (1280×720) and "IR Camera" (552×360), YUY2: v4l2loopback fed by
  v4l2-relayd from libcamera (`nixos/v4l2-cameras.nix`). The camera only runs while an app
  has the device open.
  - Any V4L2 application works with them, including Firefox's default camera backend,
    Chromium and OpenCV.
  - WirePlumber hides the loopback devices, so PipeWire apps see each camera once, as the
    libcamera node.

## GPU

- Adreno via Mesa: Vulkan and OpenCL (rusticl) work.
- Iris (video decode/encode) with the Purwa firmware. Encode works at 480p, 720p,
  1080p and 1366×768 (H.264 and HEVC, 58–70 dB PSNR) with the patched `ffmpeg` from
  `nixos/iris.nix`; stock ffmpeg crashes above 480p because Iris pads the input height
  to 32 lines (`lab/notes/test-iris-encode.md`). MP4 output works; MKV output stalls
  because the encoder has no extradata at header time.
- `nixos/gpu.nix` adds the OpenCL ICD and the usual diagnostics.

## NPU / CDSP

- Qualcomm FastRPC user space, with the DSP-side shells matching the deployed
  CDSP firmware.
- A small healthcheck and a utilisation publisher feed `/run/npu-load`
  (consumed by btop).
- Requires the optional vendor firmware; without it the module is skipped.

## Suspend

- s2idle is the default (`mem_sleep_default=s2idle`).
- The lid switch is demoted from wake source (it chatters). Wake sources: the power
  button, the network (WoWLAN), and a timed alarm on rtc1 (`rtc-cntp`), which also drives
  suspend-then-hibernate.
- Deep states are reached in s2idle: in a 94 s suspend, CX collapse 68 %, DDR low power
  73 %, cluster CL5 and the system power domain counted (`lab/notes/drips-residency.md`).
  USB devices that keep signalling (e.g. a busy USB-A gadget) end the suspend early.
- ramoops/console-pstore is configured for crash capture.

## Idle power

- `rcu_nocbs=all` offloads RCU callbacks, so the built-in lazy RCU takes effect. Idle with
  the screen off: timer IRQs 1481 → 319/s, context switches 1576 → 524/s. s2idle still
  reaches DRIPS.
- The internal card reader's USB controller (`a200000`) uses runtime PM `auto` (udev). Idle,
  its GDSC and clocks go off after 5 s, and a card access wakes it. The external USB-A and
  USB-C controllers stay `on`: suspended, they missed a plug-in.
- `npu-load` runs `npu-profile -q`, which keeps one journal line per second out of the log.
- The QMP combo PHYs use runtime PM `auto`. Patch 2656 lets the aux bridge child suspend,
  so an unused PHY's GDSC (`gcc_usb_2_phy_gdsc`) powers off. The USB-C PHYs stay on while
  their controllers hold them.
- The speaker-protection helper waits for PipeWire events while the speakers are idle,
  instead of polling every 0.2 s: about 0.1 % CPU instead of 5.7 %, and no idle wakeups.
- `pd_ignore_unused` / `clk_ignore_unused` (set by the upstream module) were tested off:
  everything works, including s2idle with DRIPS. No clock or domain is kept on by them, so
  they stay.
- RTC: the clock works. `rtc-pm8xxx` has no alarm: the DT says `qcom,no-alarm`, and without it
  the SPMI arbiter refuses the alarm interrupt (-EPERM). The alarm belongs to the ADSP.
  - Timed wake from s2idle: `rtc-cntp` (`pkgs/rtc-cntp`, loaded at boot) registers rtc1 with an
    alarm on the CPU's EL1 physical timer (CNTP), which wakes s2idle. At EL2 it uses the EL2
    virtual timer (CNTHV) instead (`docs/el2.md`). `rtcwake -d rtc1 -m freeze`,
    alarmtimer and systemd's suspend-then-hibernate use it. Without it, logind reports
    suspend-then-hibernate as unsupported (no `CLOCK_BOOTTIME_ALARM`).
  - Power-on from poweroff/hibernate at a set time: `rtc-tad` (`pkgs/rtc-tad`, loaded at boot)
    registers rtc2 on the ADSP's ACPI time-and-alarm timers over pmic_glink. It arms both timers
    (AC for the charger, DC for battery); their state lives in PMIC SDAM, the PMIC alarm switches
    the laptop on. It cannot wake s2idle (the firmware ignores an expired timer while an OS runs),
    so it registers after rtc-cntp and alarmtimer keeps rtc-cntp.
    - Power off and back on: `sudo rtcwake -d rtc2 -m off -s SECONDS`.
    - Hibernate and back on: `echo +SECONDS | sudo tee /sys/class/rtc/rtc2/wakealarm`, then
      `systemctl hibernate`. Not `rtcwake -m disk`: it writes `/sys/power/state` directly and
      skips the hibernate hooks.
    - `cat /sys/class/rtc/rtc2/device/timers` shows both timers (seconds left or `idle`) and their
      ACPI wake status (bit 0 expired, bit 1 woke the system).
    - Verified 2026-12-08: poweroff and hibernate, on the charger and on battery, at EL1 and EL2;
      every hibernate resumed into the same session.

  Details: `docs/troubleshooting.md`.

## Power off

- Plain `systemctl poweroff` stays off. The PMIC logs reset type SHUTDOWN 0x04.
- Until 73f6041 it rebooted instead: Linux switched off `vreg_l3j_0p8`, which also feeds the QREF
  reference clocks, during `device_shutdown()`, and the SoC reset. The same bug made a spurious
  power-key press look like a reboot. `dts/aspire14-qref-supply.dtso` keeps the rail on. Story and
  method: `docs/troubleshooting.md`.

## Hibernate

- Opt-in (`snapdragon.hibernate.enable`), with swap and the resume location
  set by the host. Details and every fix: `docs/hibernate.md`.
- Verified after a restore: display (120 Hz), sound card and microphone, NPU,
  battery readings, Wi-Fi, Bluetooth/BLE, camera, video decode, GPU,
  watchdog.
- s2idle in the restored session works too (power-button wake).
- The final power-off really powers off (since 73f6041), so the laptop stays off until woken.
- Suspend-then-hibernate works: s2idle, a timed wake after `HibernateDelaySec` (rtc-cntp), the
  hibernate hooks, the image, power-off, resume. A scheduled power-on from hibernate (ADSP
  time-and-alarm timer, lab module) worked on the charger.

## Battery and charging

- `qcom_battmgr` reports AC/battery state and capacity; upower exposes a charge
  limit (`CHARGE_LIMIT`), optionally applied at boot.
- The USB-C charger shows up as `qcom-battmgr-usb` (online 1). `qcom-battmgr-ac` stays 0 with
  it. `power_now` reads 0 while a charger is connected.
- The charge limit works: with `charge_control_end_threshold` = 80, charging from 42 % stopped at
  80 % after 28 min (peak about 39 W in) and held there for 20 min on the charger, "Not charging".
- Measured drain on battery (2026-12-06, 61 Wh full, screen at 55 %, no sound, sleep inhibited;
  averages of `power_now`):

  | Load | Draw | Battery life implied |
  |---|---|---|
  | idle, desktop, screen on | 3.6 W | about 17 h |
  | 1080p30 H.264 in mpv (software decode) | 4.6 W | about 13 h |
  | all 8 cores busy (`stress-ng` matrixprod, max 72 °C) | 26.7 W | about 2.3 h |
  | s2idle, 20 min | about 1.8 W (coarse: energy is reported in 0.6 Wh steps) | about 34 h |

  s2idle draws far more than idle should; see `lab/notes/drips-residency.md`. This is why
  suspend-then-hibernate is worth using here.

## Embedded controller

- Acer EC driver: fan curve, mic-mute key and the mic/airplane LEDs.
- **Keyboard backlight is handled by the EC itself.**
  - F11 (Media mode) cycles off / half / full.
  - The light switches off after 30 s idle and comes back on typing.
  - At probe the driver sets EC RAM `0xA3` bit 6, as ACPI `ECKB._PS0` does on Windows,
    then sends one modern-standby edge pair. Without that the EC keeps the light fully on
    and ignores the key.
  - It can be disabled with `acer_aspire_ai_ec.kbd_ready=0`.
  - F10 (touchpad) is still toggled by the EC itself. When the EC instead reports the
    toggle to the host (`04 78 ff` / `04 79 ff` on the 2-0071 HID interface),
    `hid-acer-aspire-kbd` turns it into `KEY_TOUCHPAD_OFF` / `KEY_TOUCHPAD_ON` on an
    "Acer EC hotkeys" input device.
  - `acer_aspire_ai_ec.kbd_timeout=<1-255>` sets the idle-off delay in seconds (EC RAM
    `0x06`) at probe and on resume. Unset, the EC's own 30 s applies.
- `nixos/ec-fan.nix` is an optional user-space feeder; the kernel driver is the
  normal path.

## Thermal

- CPU thermal zones throttle passively at 84 °C and hot at 100 °C.
- Power profiles via TuneD/tuned-ppd.

## Watchdog

- SBSA watchdog through systemd with panic/lockup restart policy.
