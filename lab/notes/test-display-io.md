# Display and I/O test (BOTSnap, A14-11M), 2026-12-02

Kernel 7.3.3 (jglathe), generation 5, BIOS V1.11. Tested over SSH plus photos from the host camera. Only GDM is running: the greeter is session c1 (Wayland, user `gdm-greeter`). There is no GNOME user session, so I ran gdctl as `gdm-greeter` against `/run/user/60578/bus`. Nothing in the config was changed. The refresh rate and brightness are back to their original values (120 Hz, 1256/4095).

Photos: `/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/display/` (`base.jpg`, `60hz.jpg`, `120hz-restored.jpg`, `bl-4095.jpg`, `bl-1229.jpg`, `bl-200.jpg`, `bl-compare.jpg`), plus `edp.edid` and `edid.txt` in the same folder.

## Summary

| Item | Result |
|---|---|
| eDP panel | ✅ works, at the native 1920x1200. ⚠️ WARN at boot because the ID is missing from panel-edp (CSW 0x1458 "MNE007QS3-A"); only the power-sequencing delays are affected |
| 120 Hz | ✅ the default (GDM is already at 120.001 Hz). Switching to 60 and back works through gdctl; each switch is a full modeset (screen blank about 2 s) |
| VRR | ❔ EDID says 30–120 Hz adaptive sync and mutter reports `min-refresh-rate 30`; no VRR property or setting was exercised |
| Backlight | ✅ `/sys/class/backlight/backlight` (pwm_bl, `raw`, max 4095, `non-linear` scale). 100% / 30% / 5% visibly different on camera, actual_brightness follows. mutter sees it (min 40, max 4095) |
| Brightness keys | ❔ untested; need someone at the keyboard (Fn+brightness → watch `/sys/class/backlight/backlight/actual_brightness`) |
| Keyboard backlight | ✅ lit (visible in every photo), but ❔ there is no LED class device (only the `inputN::capslock` etc. LEDs), so the OS can't control it. It's probably EC/firmware-controlled; test the Fn toggle by hand |
| USB-A ports | ✅ both work (multiport controller a400000, buses 5/6): port 1 = ESP32-S3 bridge (FS 12M), port 2 = RTL8157 at **5000M SuperSpeed**. Port 1's SuperSpeed lane not verified (only a USB 2.0 device is in it) |
| USB-C ports | ✅ power works on port0 (UCSI: sink, PD 3.1, charger attached, orientation reverse). USB data and DP alt-mode on C untested (nothing plugged in). USB4/TBT disabled by ps883x ("USB4 disabled until platform USB4 support is complete") |
| HDMI | ❔ connector HDMI-A-1 exists (DP controller → Parade PS185HDM DP-to-HDMI bridge via `simple_bridge`), disconnected; needs a cable |
| USB-C DP | ❔ DP-1/DP-2 connectors exist, DP alt-mode (svid ff01) registered on both typec ports; needs a cable |
| Card reader | ❌ doesn't enumerate. Nothing on any bus (no 0bda:01xx/03xx/5xxx); `rtsx_usb`, `rtsx_usb_sdmmc`, `usb-storage` and `ums-realtek` drivers are all available. Likely suspect: the HS-only controller usb_2 (a200000, bus 7) is enabled but its only port is empty (`connect_type=not used`) |
| GPU | ✅ msm DRM + DPU 0x90020000, Adreno firmware `gen71500_sqe.fw` / `gen71500_gmu.bin` (GMU v4.6.4), devfreq 280–1107 MHz (idle at 280) |
| Iris (video decode) | ❌ `video-codec@aa00000` status=disabled in the DT, no `/dev/video*`, no iris/venus module loaded (as expected) |

## 1. Panel (eDP)

Raw EDID: `/sys/class/drm/card1-eDP-1/edid` (256 bytes, base + DisplayID 2.0 extension).

- Manufacturer **CSW** (CSOT), product code **0x1458** (EDID bytes `0e 77 58 14`), name **MNE007QS3-A**, week 52/2024
- 14.0" 16:10, 302x188 mm, 8 bpc over DP (DisplayID says native depth 10 bpc), 351 nits, minimum 3.5 nits, LCD
- DTD 1: 1920x1200 @ **120.000751 Hz**, pixel clock 319.49 MHz, h 1920/1968/2000/2080, v 1200/1218/1224/1280, +H −V (preferred)
- DTD 2: 1920x1200 @ **60.000376 Hz**: same pixel clock and horizontal timing, vtotal 2560 (stretched vertical back porch, i.e. a VRR-style fixed 60)
- Range limits 30–120 Hz V, 154 kHz H, 320 MHz max pixel clock; DisplayID Adaptive-Sync blocks 30–120 and 30–60 Hz; AMD VSDB FreeSync 30–120
- Link: `stream on rc=0, 2 lanes @ 540000 kHz` (HBR2 x2)

Kernel WARN (`journalctl -b -k`):

```
WARNING: drivers/gpu/drm/panel/panel-edp.c:829 at panel_edp_probe+0x388/0x570 [panel_edp], CPU#4: kworker/u33:5/106
...
panel-simple-dp-aux aux-aea0000.displayport-controller: Unknown panel CSW 0x1458, using conservative timings
```

That is the `WARN_ON(!panel->detected_panel)` in `panel_edp_probe()`. Modes still come from the EDID, so only the power-on/off delays fall back to conservative values (slower panel power-up, no other visible effect).

### Drafted panel-edp entry

Mainline (torvalds master, checked 2026-12-02) has the sibling panels `0x143f MNE007QS3-6`, `0x1448 MNE007QS3-7` and `0x1487 MNE007QS3-F` with `delay_200_500_e50`, and `0x1457 MNE007QS3-8` with `delay_80_500_e80_p2e200`. Without a datasheet, the usual choice is the most common sibling timing. Put it in sorted order between 0x1457 and 0x1462 in `edp_panels[]`:

```c
	EDP_PANEL_ENTRY('C', 'S', 'W', 0x1457, &delay_80_500_e80_p2e200, "MNE007QS3-8"),
+	EDP_PANEL_ENTRY('C', 'S', 'W', 0x1458, &delay_200_500_e50, "MNE007QS3-A"),
	EDP_PANEL_ENTRY('C', 'S', 'W', 0x1462, &delay_200_500_e50, "MNE007QS5-2"),
```

Draft commit message:

```
drm/panel-edp: Add CSW MNE007QS3-A

Add support for the CSW MNE007QS3-A eDP panel found in the
Acer Aspire 14 AI (A14-11M, Snapdragon X X1-26-100).

edid-decode (hex):

00 ff ff ff ff ff ff 00 0e 77 58 14 00 00 00 00
34 22 01 04 a5 1e 13 78 03 2c c5 94 5c 59 95 29
1e 50 54 00 00 00 01 01 01 01 01 01 01 01 01 01
01 01 01 01 01 01 cd 7c 80 a0 70 b0 50 40 30 20
26 04 2e bc 10 00 00 1a cd 7c 80 a0 70 b0 50 45
30 20 26 04 2e bc 10 00 00 1a 00 00 00 fd 00 1e
78 9a 9a 20 01 0a 20 20 20 20 20 20 00 00 00 fc
00 4d 4e 45 30 30 37 51 53 33 2d 41 0a 20 01 b7

Signed-off-by: ...
```

(Upstream patches like this usually paste only the 128-byte base block. The full 256 bytes are in `edid.txt` in the scratch folder.) The delay choice is unconfirmed: if a datasheet turns up, check T3 (HPD), T8/T10 (enable/disable) and the prepare-to-enable timing. `delay_200_500_e50` matches the QS3-6/-7/-F siblings.

## 2. Refresh rate

- `/sys/class/drm/card1-eDP-1/modes`: `1920x1200` twice (120 and 60 Hz). DP-1, DP-2 and HDMI-A-1 are disconnected; Writeback-1 is unknown.
- gdctl (mutter 50.4, `/nix/store/...-mutter-50.4/bin/gdctl`, not on PATH) shows modes `1920x1200@120.001` (current, preferred) and `@60.000`, scale 1.25, `min-refresh-rate 30`, color modes default/sdr-native.
- Kernel CRTC state at the start: `mode: "1920x1200": 120 319490 ... 1280` → really driving 120 Hz.
- `gdctl set -L -p -s 1.25 -M eDP-1 -m 1920x1200@60.000` (temporary, not `--persistent`) → CRTC `60 ... vtotal 2560`, picture fine on camera. Switched back with `@120.001` → CRTC at 120 again. Each switch shows `stream off` / `stream on rc=0` in dmesg, a full modeset (about 2 s blank), not a seamless VRR switch.
- So **120 Hz works and is already the default** in GDM. In a user session, GNOME Settings → Displays should offer 120/60, and possibly "Variable Refresh Rate" if mutter's experimental VRR is turned on (not tested).

## 3. Backlight

- `/sys/class/backlight/backlight` → `/sys/devices/platform/backlight` (pwm_bl, PWM from the PMIC LPG `leds_qcom_lpg`), type raw, scale non-linear, max 4095, original value **1256** (≈31%).
- Wrote 4095 → 1229 → 200 and photographed each one. The screen region's mean grey level was 74.5 / 23.2 / 14.4 (clearly different; at 200 the screen is dim but readable). `actual_brightness` followed each time, bl_power 0.
- Restored to 1256 (`actual_brightness` reads back 1256).
- **Keyboard backlight**: the keys are lit in every photo, but `/sys/class/leds` has only `input4::*` and `input11::*` lock LEDs (built-in keyboard + ESP32 HID), with no `*kbd_backlight`. It's not controllable from Linux right now; the EC probably owns it. Test the Fn key toggle by hand.

## 4. Ports and devices

`lsusb -t` (controller ↔ bus):

| Controller | Buses | Ports | Attached |
|---|---|---|---|
| a600000 (usb_1_ss0, USB-C #1, PS8830 retimer 1-0008) | 1 (HS), 2 (SS 10G) | 1 | nothing (charger on this port's PD only) |
| a800000 (usb_1_ss1, USB-C #2, PS8830 retimer 3-0008) | 3 (HS), 4 (SS 10G) | 1 | nothing |
| a400000 (usb_mp, multiport) | 5 (HS, 2p), 6 (SS, 2p) | 2 | port 1: ESP32-S3 bridge `303a:1001` (12M); port 2: RTL8157 `0bda:8157` at **5000M** |
| a200000 (usb_2, HS only) | 7 | 1 | nothing; `usb7-port1 connect_type=not used` |

- The multiport ports are the **two USB-A ports**, each behind a PTN3222 eUSB2 repeater (0x43/0x47/0x4f on i2c b94000: three repeaters, the third presumably for usb_2). Both work; SuperSpeed confirmed on port 2.
- typec: `port0` sink/device, PD 3.1, `orientation reverse`, partner = charger (no altmodes); `port1` nothing attached. Port altmodes registered on both: `8087` (TBT, inactive because USB4 is disabled) and `ff01` (DisplayPort). Muxes: `1-0008-switch`, `3-0008-switch`, `fd5000/fda000.phy-{mux,switch}`.
- `0-0068` is a second `hid-over-i2c` node named `touchpad` with no driver bound (alternate touchpad source; the real one works). Harmless.

## 5. GPU / video / drm warnings

- `[drm] Initialized msm 1.13.0 for ae01000.display-controller on minor 1`, DPU hw rev 0x90020000, four DP controllers bound (ae90000, ae98000, ae9a000 = HDMI path, aea0000 = eDP). simpledrm handed over to msmdrmfb.
- Adreno: `supply vdd/vddcx not found, using dummy regulator` (normal for X1), SQE/GMU firmware loaded, GMU v4.6.4.
- Iris: `video-codec@aa00000` disabled in the DT. No V4L2 devices.
- Other display messages are harmless: `Fixed dependency cycle(s)` for the DP/typec/HDMI graph, `pmic_glink: Failed to create device link (0x180)` (usual on X1), `HPD low` on the external DP controllers.

## What needs the user to plug something in

1. **HDMI**: plug in a monitor, then on the laptop run `cat /sys/class/drm/card1-HDMI-A-1/status` and `modes`, then `journalctl -k -f | grep -i dp`. Expect `msm-dp-display ae9a000...: stream on`. In GNOME, check that the monitor shows up and runs at its native mode (the PS185HDM handles DP→HDMI 2.1; 4K60 should be tried).
2. **USB-C DP alt-mode**: plug a USB-C→DP/HDMI adapter or a USB-C monitor into each C port, in both orientations. Check `/sys/class/typec/port{0,1}-partner/`, `cat /sys/bus/typec/devices/port*.1/active`, `card1-DP-{1,2}/status`, and the dmesg `stream on` line from ae90000/ae98000. The charger shares port0, so test port1 first, then port0 with the charger in port1.
3. **USB-C data**: a USB stick in each C port (expect bus 1/2 or 3/4, SS at 10 Gbps).
4. **USB-A port 1 at SuperSpeed**: plug a USB 3 stick into the port that currently holds the ESP32 bridge (or swap the bridge and the Ethernet adapter) → it should appear on bus 6 port 1 at 5000M.
5. **Card reader**: insert a microSD card and run `lsusb` / `dmesg`.
6. **At the keyboard**: brightness keys (Fn+F?), keyboard backlight toggle, and in a logged-in session the GNOME Displays refresh-rate list.
