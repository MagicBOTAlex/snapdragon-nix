# Power-button servo: calibration + spontaneous power-on (2026-12-03)

Device: ESP32-C6 Super Mini `aspire-power` (192.168.50.91), firmware v3 (`firmware/power-servo`).

## Calibration (recalibrated 2026-12-03)

Old values were wrong and caused the arm to hold the button down ("pushed itself off"):

| | old | new |
|---|---|---|
| `rest` | 80.0° (1389 µs) | **80.0° (1389 µs)** — unchanged, confirmed releases |
| `push` | 46.0° (1011 µs) | **42.0° (967 µs)** — first contact |

Method (deterministic, no guesswork): with the laptop **on**, step down in 4°/2° increments,
hold 1.2 s at each angle, return to `rest`, and detect contact by SSH dropping
(Gunyah/EL1 build treats a power-key press as **power off**, not suspend — confirmed in
`journalctl -b -1`: "Reached target System Power Off").

- 48°, 46°, 44° → no contact
- **42° → contact** (clean power-off)
- 40° and below = overdrive; do not use
- 80° → button fully released (laptop stayed up for minutes at rest)

Verification: `press 400` from on → off; `press 400/600` from off → boots (default gen 21).
`aspire-power status` → `rest=1389us/80.0deg push=967us/42.0deg`.

Operational note: after a clean power-off, wait **≥30 s** before pressing to power on,
otherwise the press can be ignored (same rule as after a forced power-off).

## Firmware defects found while calibrating (fixed in v4, 2026-12-03)

1. **`doPress()` used to detach the servo** (`servoOff()` → `ledcDetach` + `pinMode(INPUT)`) after
   every press, so the arm went limp between requests and drooped. The next press only allowed
   `delay(300)` to travel back to `rest` before driving `push`. With a heavy/loaded arm that
   travel may not settle, so the push landed short — while a direct `angle 42` (no droop, no
   fixed settle) landed correctly.

   v4: settle time is proportional to travel (`250 ms + 10 ms/degree`, so 80°→42° = 630 ms),
   the arm is **parked on `rest`** after a press, and it is released (`servoOff`) only after
   `RELEASE_AFTER_MS = 15000` of inactivity — known position for the next press, no permanent
   holding torque. `off` still releases immediately.
2. `presses` counter is now persisted in NVS (`prefs.putUInt("presses")`, loaded in `setup()`),
   so it survives reboots/OTA.
3. `press`/`hold` reply now includes the settle time it used, for easier debugging.

Build: `esp32:esp32:makergo_c6_supermini:CDCOnBoot=cdc,PartitionScheme=default`, 1,153,819 B
(88 % of the 1.25 MiB OTA slot). OTA: `espota.py -i 192.168.50.91 -p 3232 -a <OTA_PASS> -f
firmware/power-servo/build/power-servo.ino.bin`. Verify with `aspire-power status` → `v4`.

## Spontaneous power-on (open issue, unrelated to the servo)

**Resolved 2026-12-06:** it was not a wake. Every poweroff was a crash and reset at
`device_shutdown()`: `vreg_l3j_0p8`, a QREF supply, was switched off. Fixed by 73f6041, see
`docs/troubleshooting.md`. The candidates below are kept for history.

After a clean `systemctl poweroff` at 02:59:25 the unit **cold-booted by itself ~70 s later**
(03:00:36) with no user or servo action.

Test 2026-12-03 03:34 (S3 bridge unplugged, charger connected, servo parked at 80° and released):
`tools/aspire-s5-test 300` → down at +5 s, **SELF-WAKE after 24 s**. So:

- **Ruled out:** the ESP32-S3 bridge / USB enumeration from it (it was physically unplugged).
- **Ruled out:** the servo (parked, released, `press` not used).
- **Still candidates:** USB-C PD / charger renegotiation after power-off; another
  standby-powered USB device (the RTL8157 Ethernet adapter is still plugged in); firmware
  "Wake on USB while lid closed"; a firmware wake timer.

Next tests (each needs one physical action or the HA token):
1. HA `switch.grillplats_plug` off → poweroff → watch 300 s (needs `HASS_TOKEN`, see plan §4.5).
2. If still wakes: unplug the USB Ethernet adapter as well, repeat.
3. Then BIOS → disable "Wake on USB while lid closed" (needs the built-in keyboard).

