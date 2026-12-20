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

## Audio

- WSA884x speaker amplifiers, WCD9385 codec, headset jack detection.
- DMIC capture (deck array and the lid pair).
- A high-pass/limiter sink protects the speakers, and an echo-cancel + noise
  suppression virtual source is offered for calls.

## Camera

- OV05C10 sensor through CAMSS/CCI, libcamera SoftISP with a tuning file in
  `camera/`.

## GPU

- Adreno via Mesa: Vulkan and OpenCL (rusticl) work.
- Iris (video decode/encode) with the Purwa firmware.
- `nixos/gpu.nix` adds the OpenCL ICD and the usual diagnostics.

## NPU / CDSP

- Qualcomm FastRPC user space, with the DSP-side shells matching the deployed
  CDSP firmware.
- A small healthcheck and a utilisation publisher feed `/run/npu-load`
  (consumed by btop).
- Requires the optional vendor firmware; without it the module is skipped.

## Suspend

- s2idle is the default (`mem_sleep_default=s2idle`).
- The lid switch is demoted from wake source (it chatters); wake is expected
  from the network.
- ramoops/console-pstore is configured for crash capture.

## Hibernate

- Opt-in (`snapdragon.hibernate.enable`), with swap and the resume location
  set by the host. Details and every fix: `docs/hibernate.md`.
- Verified: 5 consecutive restores in one session with Plasma running;
  Wi-Fi reconnects, Bluetooth/BLE, GPU and the watchdog keep working.
- After a resume, audio, battery readings and the NPU stay off until the next
  reboot (the DSPs can't be restarted after a restore yet).

## Battery and charging

- `qcom_battmgr` reports AC/battery state and capacity; upower exposes a charge
  limit (`CHARGE_LIMIT`), optionally applied at boot.

## Embedded controller

- Acer EC driver: fan curve, mic-mute key and the mic/airplane LEDs.
- `nixos/ec-fan.nix` is an optional user-space feeder; the kernel driver is the
  normal path.

## Thermal

- CPU thermal zones throttle passively at 84 °C and hot at 100 °C.
- Power profiles via TuneD/tuned-ppd.

## Watchdog

- SBSA watchdog through systemd with panic/lockup restart policy.
