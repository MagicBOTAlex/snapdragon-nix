# CL5 / system state / DRIPS during s2idle: working (2026-12-05, gen 89/90)

The FEATURES row "blocked by the suspend hang" is out of date: the hang was the lid switch
and battmgr wake sources (`test-sleep-hang.md`), and the deep states are reached.

Tool: `/var/tmp/s2cycle.sh` (one instrumented cycle: qcom_stats, genpd idle states,
wakeup sources, interrupts before/after, dmesg with pm_debug_messages/pm_print_times),
`~/s2ana.sh` (deltas). Wake from the desktop with a magic packet; the desktop hosts the
laptop's Wi-Fi hotspot (10.42.0.1), so send to 10.42.0.255 / 10.42.0.104.

## Results

| Run | wake sources armed | suspended | cxsd | aosd | ddr | woke by |
|---|---|---|---|---|---|---|
| A | USB (all), WoWLAN | 11.65 s | +1, 0.067 s | +1, 0.065 s | +1, 0.068 s | IRQ 255/258 `dp_hs_phy_irq`/`dp_hs_phy_1` |
| B | USB (all), WoWLAN off | 0.057 s | +1, 0.047 s | +1, 0.046 s | +1, 0.048 s | IRQ 255/258 |
| C | WoWLAN only (a400000/a200000 USB wake disabled) | **93.65 s** | +5815, **63.5 s** | +785, **62.2 s** | +5817, **68.5 s** | IRQ 166 `0004:00:00.0:wakeup` (magic packet) |

Run C: APSS 83.3 s (89 %), CX collapse 68 %, DDR LPM 73 % of the suspend.
`power-domain-cpu-cluster0/1` S1 (CL5) and `power-domain-system` S0 count up only in the
S2idle column; runtime CL5 stays 0 (DC-ZVA rule holds).

## What limits residency here
The multiport USB-A controller (a400000) carries lab gear: the ESP32-S3 bridge (usb6) and
the RTL8157 USB Ethernet (usb7, the 192.168.50.84 link). With its wakeup enabled the HS PHY
line interrupt (dp_hs_phy) ends the suspend within 50 ms - 13 s. Without those devices
(or with `a400000.usb/power/wakeup` disabled) the SoC stays in DRIPS most of the time.
In run A (WoWLAN armed) the SoC also did not re-enter DRIPS after its first exit; in run C
it re-entered thousands of times, so that was the USB activity, not WoWLAN.

## Open
- Per-unit power in s2idle (needs battery, unplugged).
- Whether a USB keyboard/mouse on USB-A causes the same early wakes (the ESP32-S3 is a
  TinyUSB device; ordinary HID devices usually stay quiet in suspend).
