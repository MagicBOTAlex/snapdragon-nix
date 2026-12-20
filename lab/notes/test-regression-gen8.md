# Regression and thermal test, NixOS generation 8 (2026-12-02)

Booted gen 8 once (one-shot; the next reboot goes back to gen 7). Store path
`/nix/store/dr8636dm…-nixos-system-botsnap-26.11.20260920.44a9189`, kernel 7.3.3 (webcam rebuild).
Read-only checks, plus one 240 s `stress-ng --cpu 8` run. Other agents ran Iris/NPU/webcam tests at the same time.

## Summary

| Area | Result | Notes |
|---|---|---|
| Boot / units | **PASS** | `systemctl --failed`: 0 units. `systemd-analyze`: 9.7 s fw + 5.6 s loader + 0.5 s kernel + 2.2 s initrd + 2.6 s userspace = 20.8 s |
| cmdline | **PASS** | No `ath12k.debug_mask`; `/sys/module/ath12k/parameters/debug_mask` = 0. `cfg80211 ieee80211_regdom=DK` in modprobe.d |
| Journal `-p err` | **PASS (same as gen 7)** | Only the known pmic-glink device-link lines and `qcom-apm CMD timeout`, plus dbus-broker "Ignoring duplicate name" noise (KDE service files, harmless) |
| Kernel WARNs | **NEW, noisy** | about 90 `WARNING: camss-vfe.c:418 vfe_src_pad_code` backtraces (at probe, from every `v4l_id` udev run, and from `CameraManager`). Plus 3× `Entity type for entity msm_tpg{0,1,2} was not initialized`. Comes from the CAMSS patch, harmless but floods the log. Known panel-edp WARN still there |
| Wi-Fi | **PASS** | wlP4p1s0 connected to "boostiest booster", ch 11 (2462 MHz, 20 MHz), -41 dBm, RX 243.7 / TX 229.4 Mbit/s HE-MCS 10/9 NSS 2. Ping 1.1.1.1 over Wi-Fi: 4/4, avg 22 ms |
| Regulatory | **PARTLY** | `global: country DK` ✔. But `phy#0 (self-managed): country DE`, not DK. The firmware picks DE (same ETSI rules); ath12k is self-managed, so the global hint does not change it. status.md's "chip already self-reports DK" is wrong |
| Bluetooth | **PASS** | hci0 UP RUNNING, public 9C:C7:D3:E9:71:2F, Powered yes, Name `botsnap`. 10 s LE scan: 14 devices. C3 `BOTSnap-BLE-test` (B0:A6:04:07:82:7E, bonded): connected, read the `6e40c001` counter twice (5811 → 5813, 1 Hz), disconnected |
| Display | **PASS** | eDP-1 crtc-3 `1920x1200: 120 319490 …` (120 Hz). Backlight 1256/4095 readable. SDDM greeter on kwin_wayland |
| GPU | **PASS** | `eglinfo -B -p surfaceless`: freedreno, Adreno X1-45, OpenGL 4.6 Core / Compat, Mesa 26.2.3. devfreq `3d00000.gpu` simple_ondemand, 280–1107 MHz (9 OPPs) |
| USB | **PASS** | Same tree as gen 7: bus 5 card reader 0bda:0177 (ums-realtek, card in → /dev/sda), bus 6 ESP32-S3 bridge (12M), bus 7 RTL8157 at 5000M |
| Ethernet | **PASS** | enu2 up, 192.168.50.84, link 1000 Mb/s (the switch, not the adapter), ping 3/3 |
| Hostname | **PASS** | `hostnamectl` static `botsnap`, `/etc/hostname` botsnap, BT name botsnap, avahi "Host name is botsnap.local", `avahi-resolve -n botsnap.local` OK |
| Thermal trips present | **PASS** | See below |
| Throttle via the new trips | **NOT EXERCISED** | cpuss peaked at 88.4 °C, below the 90 °C passive trip. The cooling devices stayed at 0. Firmware (SCMI/LMh) throttling held temps instead |
| Temps bounded under full load | **PASS (by firmware)** | Hottest per-core sensor 95.9 °C, cpuss 88.4 °C. No abort (>98 °C), no hot/critical events |

## Thermal zones (gen 8)

All 21 `cpu*` zones: step_wise, critical 115 °C. New trips only on the four cpuss zones:

| zone | type | trips | cooling map |
|---|---|---|---|
| thermal_zone9 | cpuss0-top | passive 90 °C (hyst 5), hot 100 °C (hyst 2) | cdev0 → cooling_device0 `cpufreq-cpu0` (0/10), trip 1 |
| thermal_zone10 | cpuss0-btm | passive 90 °C (hyst 5) | `cpufreq-cpu0` |
| thermal_zone22 | cpuss1-top | passive 90 °C, hot 100 °C | cooling_device1 `cpufreq-cpu4` (0/11) |
| thermal_zone23 | cpuss1-btm | passive 90 °C | `cpufreq-cpu4` |

Other cooling devices: `devfreq-3d00000.gpu` (0/8, unmapped), `ath12k_thermal` (0/100).
The per-core zones `cpu0-{0..3}-{top,btm}`, `cpu1-{0..3}-{top,btm}` have only the 115 °C critical trip.

## Throttle test

`stress-ng --cpu 8 --timeout 240s` (stress-ng 0.22.00), sampled every 2 s on the laptop. Start: max cpuss 48.9 °C, max zone 49.3 °C. On AC (USB-C PD).
Raw log: `/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/throttle.out` (dev host).

| t (s) | max cpuss °C | max any cpu zone °C | cpuinfo_avg_freq p0 / p4 (GHz) | cooling cur_state | battery power_now (W) |
|---|---|---|---|---|---|
| 0 | 49.7 | 56.6 | 2.61 / 2.95 | 0 / 0 | +12.6 (charging) |
| 10 | 64.7 | 78.1 | 2.95 / 2.95 | 0 / 0 | +12.4 |
| 31 | 76.1 | **91.1** (cpu0-3-btm) | 2.95 / 2.95 | 0 / 0 | +12.1 |
| 40 | 80.1 | 93.1 | 2.87 / 2.95 (first drop) | 0 / 0 | +12.0 |
| 60 | 83.2 | 95.1 | 2.61 / 2.61 | 0 / 0 | +11.9 |
| 100 | 85.6 | 95.1 | 2.38 / 2.38 | 0 / 0 | +11.5 |
| 150 | 86.4 | 95.5 | 2.19 / 2.61 | 0 / 0 | +2.6 |
| 200 | 87.2 | 94.3 | 2.38 / 2.38 | 0 / 0 | -1.4 |
| 240 | 87.6 | 94.7 | 2.19 / 2.39 | 0 / 0 | -2.6 |
| 242 (stop) | 80.5 | 81.3 | — | 0 / 0 | +3.2 |
| 312 | 61.9 | 62.7 | idle | 0 / 0 | +10.9 |

- Time to 90 °C: per-core sensor at about 31 s; cpuss never reached 90 °C (peak 88.4 °C at 209 s, still creeping up about 0.5 °C/min at the end).
- Steady state (100–240 s): cores 94–96 °C, cpuss 86–88 °C. `scaling_cur_freq` (the requested freq) stayed at 2956.8 MHz on both policies the whole time. The real frequency (AMU `cpuinfo_avg_freq`) fell to about 2.19 GHz on cluster 0 and 2.38–2.61 GHz on cluster 1. So the throttling came from firmware (SCMI/LMh), not from the Linux cooling devices.
- No thermal/throttle kernel messages; no hot (100 °C) or critical event.
- stress-ng: 607 691 bogo-ops in 240 s (2532/s), 8/8 passed.
- Power: the only sensor is the battery. On AC it went from charging +12.6 W to **discharging −2.6 W** at the end. Under full CPU load the charger budget (about 65 W PD, inferred) minus the system load no longer covered charging. It went back to +10.9 W charging within 70 s after the stop. Battery temp after the test 31.0 °C.
- Cool-down: 88 → 77 °C in 6 s, about 62 °C after 70 s.

### Reading

- The new trips are wired correctly (types, temps, cdev mapping, step_wise), but this test did not trigger them: firmware throttling keeps cpuss at about 88 °C, just below 90 °C.
- The cpuss sensors read about 7–8 °C below the hottest core sensors (cpu0-3-btm, cpu1-1-btm, cpu1-3-btm). If the goal is "software throttle before LMh", the trip should either be on the per-core `*-btm` zones at 90 °C, or at about 82–85 °C on cpuss. As it stands, the 90 °C cpuss trip is a backstop that only fires if firmware throttling fails or ambient is higher.
- The baseline "75 °C peak, no throttling" from gen 7 came from a 2-core, 60 s test. With all 8 cores the system reaches 95 °C per-core within 45 s on Linux (fan off) on both gen 7 and gen 8. This is not a gen-8 regression.

## Other observations

- `ov05c10 5-0010: failed to enable clock -16` and a WARN backtrace at 22:54:04 from a sysfs write: this came from the concurrent webcam test, not from this test.
- Wi-Fi ended up on 2.4 GHz ch 11 this boot (5 GHz is supported by NM). This was not investigated.

## Verdict

No functional regression against gen 7 in boot, Wi-Fi, BT, display/GPU, USB, Ethernet or hostname. New problems:
(1) a camss-vfe WARN flood (cosmetic, fix in the CAMSS patch), (2) phy regdom is self-managed DE, not DK (cosmetic, same ETSI rules).
The thermal trips are present but not exercised; temps stay bounded by firmware.
