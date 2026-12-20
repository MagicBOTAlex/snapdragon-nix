# Kernel config trim (conservative)

_2026-12-03, branch `feat/kernel-trim`. Built only: not deployed, not booted._

The default kernel (`crossKernel`, Tokor0's x1p42100 config on jglathe 7.3.3) builds ~5,780 modules, and
~200 are loaded. This branch adds a **separate** trimmed kernel and system. The default is unchanged
(`nixosConfigurations.aspire14` evaluates to the same derivation as on `integration`):

| Output | What |
|---|---|
| `kernel-trim.nix` | the trim: generated attrset of symbols set to `n` |
| `crossKernelTrim` / `packages.x86_64-linux.cross-kernel-trim` | `crossKernel` + `kernel-trim.nix` |
| `nixosConfigurations.aspire14-trim` | the `aspire14` system (incl. the EL2 entry and both out-of-tree modules) with `crossKernelTrim` |
| `tools/kernel-trim/select.py`, `mknix.py` | regenerate `kernel-trim.nix` from a `.config` + the kernel source |
| `tools/kernel-trim/check-modules.py`, `must-have.txt` | the module check (below) |

## Results

| | Default (`aspire14`) | Trimmed (`aspire14-trim`) |
|---|---|---|
| `=m` symbols in `.config` | 5,765 | 4,518 |
| `.ko` files in the system's `kernel-modules` (incl. 2 out-of-tree) | 5,778 | 4,527 (**−1,253, −21.7 %**) |
| Built-in objects (`modules.builtin`) | 683 | 681 (`kfifo_buf`, `industrialio-triggered-buffer` became `=m`: nothing built in selects them now) |
| Compiled module objects (`CC [M]` lines in the build log) | 15,779 | 12,869 (**−18.4 %**) |
| Cold-ccache kernel build, as measured (shared host, see below) | 716 s (11 min 56 s) | 1,029 s (17 min 9 s) |
| Whole build, wall | 748 s (kernel only) | 1,071 s (`toplevel`) |

Build-time notes (**the wall-clock numbers are not comparable**):
- Both are the kernel derivation with a cold ccache (any config change misses the whole cache, autoconf.h is
  force-included), from the Nix build-log birth/modify times. The reference is the unchanged default kernel with
  only `DEFAULT_HOSTNAME="coldref"` changed to force the same full miss (not committed).
- The trimmed build ran while other agents loaded the 16-core host (load average up to ~19); the reference ran
  later on a quieter host. So the trimmed build *looks* slower. The reliable measure is the amount of work:
  **18.4 % fewer compiled module objects**, so expect roughly 10–18 % less cold build time on an idle host
  (the shared parts, DRM/msm, net, sound, fs, the `vmlinux` link, modpost and xz compression, are unchanged).
- To measure properly: on an idle host, build both kernels with one more harmless config change each
  (e.g. `DEFAULT_HOSTNAME`) back to back.
- A warm-ccache rebuild (patch-only change) stays at ~5 min for either kernel; the trim only helps full misses.

## Module check (`tools/kernel-trim/check-modules.py`)

`python3 tools/kernel-trim/check-modules.py BASE TRIM lsmod.txt tools/kernel-trim/must-have.txt dt-compat*.txt`,
with BASE/TRIM = each system's `kernel-modules/lib/modules/7.3.3` (so the out-of-tree EC and HID modules count).
Result for this build: **OK, nothing missing**.

1. **Every module loaded on botsnap now** (`lsmod`, generation 17 = exactly the default system built here,
   206 modules incl. `acer_aspire_ai_ec`, `hid_acer_aspire_kbd`): **0 missing**.
2. **Must-have list** (`must-have.txt`, 85 names: things not loaded right now but used or likely to be plugged
   in: `qcom_wdt` (EL2 entry), KVM/vhost/vfio, fastrpc, iris, camss/ov05c10, ath12k, btqca/btusb, i2c-dev,
   usb-storage/uas/ums-realtek/rtsx_usb, r8152/cdc_ether/ax88179/asix, cdc_acm/ftdi/cp210x/ch341/pl2303/option,
   ath9k_htc/mt76 usb/rtw88/rtw89/rtl8xxxu, snd-usb-audio, uvcvideo, hid-generic/usbhid/xpad/hid-sony/
   hid-nintendo/hid-playstation/hid-logitech-dj/hid-apple, filesystems, veth/bridge/vxlan/wireguard/tun/macvlan/
   nf_nat/br_netfilter): **0 missing**. (`r8169` is not in the default kernel either: Tokor0 sets `ETHERNET=n`.)
3. **Every module the default kernel binds to our device trees** (216 `compatible` strings from the live
   `/proc/device-tree` + the EL2 DTB; 64 modules): **0 missing**.
4. `depmod -e -F System.map` on the trimmed tree: no unresolved symbols.
5. Removed modules that have `usb:`/`hid:`/`pci:` aliases: 42, all in the requested families, see below.
   **USB devices that no longer work** (by request: CAN and NFC are trimmed entirely): USB-CAN adapters
   (`gs_usb` incl. candleLight, `peak_usb`, `kvaser_usb`, `ems_usb`, `esd_usb`, `etas_es58x`, `f81604`,
   `mcba_usb`, `ucan`, `usb_8dev`) and USB NFC readers (`pn533_usb`, `port100`, `nfcmrvl_usb`). Everything else
   removed is PCI/PCMCIA/ISA hardware this laptop has no slot for.

Removed by directory (top): hwmon 182, drm/panel 125, iio/adc 118, input/touchscreen 85, hwmon/pmbus 82,
iio/accel 68, iio/light 68, iio/dac 56, iio/pressure 37, input/joystick 30, iio/magnetometer 26, iio/chemical 25,
net/can (all) ~50, nfc ~25, iio (other) ~120, net/wan 13, arcnet 7, filesystems 27, pcmcia + its card drivers ~20.

## What is removed

All per-driver entries are `option no` (several become unreachable once a shared core such as
`IIO_ST_SENSORS_CORE` is off, and plain `no` would then fail the config check). Kconfig dependencies were
checked with the real config step: no trimmed symbol is selected back on, and nothing outside these families
was lost except the PCMCIA card drivers of other subsystems (sl811_cs, 8250_cs, sdricoh_cs, snd-pdaudiocf/
vxpocket, gpib PCMCIA), the parport LCD `ks0108`, and `snd-soc-framer`/`pinctrl-pef2256` (E1 framer, WAN).

| Family | Symbols | Kept (examples) |
|---|---|---|
| CAN | `CAN=n` (core, all controllers, USB adapters) | |
| NFC | `NFC=n` | |
| Legacy WAN/ATM/FDDI/ARCnet | `WAN=n` (`lib.mkForce`: common-config sets `y`), `ATM_DRIVERS=n`, `FDDI=n`, `ARCNET=n` | ATM core + USB ADSL modems (`USB_ATM`) |
| PCMCIA/CardBus | `PCCARD=n` | |
| Gameport | `GAMEPORT=n` | |
| PC parallel port hw | `PARPORT_PC=n` | parport core (USB `uss720`) |
| PMBus | `PMBUS=n` | |
| Unusual filesystems | `ADFS AFFS AFS BEFS BFS CEPH CODA CRAMFS GFS2 HFS HPFS JFS MINIX NILFS2 OCFS2 OMFS ORANGEFS QNX4 QNX6 ROMFS UFS VBOXSF ZONEFS` | ext2/4, btrfs, xfs, vfat/msdos, exfat, ntfs3 + ntfs, f2fs, isofs, udf, squashfs, erofs, overlay, fuse/virtiofs, nfs/nfsd, cifs/ksmbd, 9p, hfsplus, ecryptfs, all NLS |
| IIO chips (490) | accel adc addac amplifiers cdc chemical dac frequency gyro health humidity imu light magnetometer orientation position potentiometer potentiostat pressure proximity resolver temperature, common/{st,cros_ec,ms,ssp,inv} | IIO core, buffers/triggers, afe, multiplexer; all `QCOM_*` (spmi-adc5(-gen3), vadc, iadc, rradc); all `HID_SENSOR_*` (USB sensor hubs); `IIO_SCMI`; `VIPERBOARD_ADC` (USB); `AXP20X_ADC DA9150_GPADC MP2629_ADC RN5T618_ADC` (other drivers depend on them) |
| HWMON chips (181) + OCC/PECI | all `SENSORS_*` chips | hwmon core, `SENSORS_IIO_HWMON`, `PWM_FAN`, `DRIVETEMP`, ACPI, SCMI; USB/HID ones: aquacomputer, arctic, asus-rog-ryujin, corsair-cpro/psu, gigabyte-waterforce, nzxt-*, powerz, prom21; `AMC6821`, `LTC4283` (deps of kept i2c-mux/gpio drivers) |
| Touchscreens (83) | all `TOUCHSCREEN_*` | `TOUCHSCREEN_USB_COMPOSITE`, `TOUCHSCREEN_SUR40` (USB); HID multitouch/i2c-hid untouched |
| Joysticks (30) | serial/gameport/parport/board joysticks, `PSXPAD_SPI` | `XPAD`, `IFORCE` (+USB, +232), `PXRC`; all HID gamepad drivers untouched |
| DRM panels (124) | only panels whose Kconfig depends on `DRM_MIPI_DSI` or `SPI` (phone/SBC panels) | `PANEL_EDP`, `PANEL_SIMPLE`, `PANEL_LVDS`, `SAMSUNG_ATNA33XC20` (eDP OLED), and the few non-DSI/SPI ones; **all bridges kept** (simple-bridge, parade, analogix, ...); ps883x/ptn3222 live outside drm and are untouched |
| drm/tiny (10) | SPI TFT/e-paper panels | `GM12U320` (USB), bochs, cirrus, arcpgu |

The full list with each driver's title is `kernel-trim.nix`. `common-config` options under removed parents are
unset with `lib.mkForce unset` (`CEPH_FSCACHE`, `CEPH_FS_POSIX_ACL`, `JOYSTICK_PSXPAD_SPI_FF`).

Not touched (all as before): everything USB (all classes, serial, storage, net, audio, UVC/gspca/em28xx, USB
Wi-Fi), Bluetooth, Wi-Fi, netfilter/nftables, containers, KVM/vhost/vfio, sound core and all ASoC, all
Qualcomm/msm, media/i2c sensors, regulators/MFD/RTC/power-supply.

## Bigger future candidates (not done: outside the agreed families)

`sound/soc/codecs` (320 modules, ~3 used), `media/i2c` (170), `regulator` (138), `mfd` (109), `rtc` (88),
`power/supply` (88), comedi PCI (≈70; laptop has no PCI slot), `net/dsa` + `net/phy` (≈90), `fpga`, GPU drivers
for other SoCs (panfrost/lima/etnaviv/panthor/...). Each would be another full ccache miss, so batch them.

## Re-enabling something

Delete its line from `kernel-trim.nix` (or set it back, e.g. `CAN = module;` in `crossKernelTrim`'s
`structuredExtraConfig`). Regenerating: `tools/kernel-trim/select.py <linux-src> <.config>` writes `fams.json`,
`tools/kernel-trim/mknix.py` writes `kernel-trim.nix` (keep rules are in the two scripts).

## Switching the default later

After a test boot of `aspire14-trim` (one-shot, as usual: `switch-to-configuration boot` + `bootctl
set-oneshot`, keep the last good default) and a normal regression pass (audio, webcam, Iris, NPU, Wi-Fi/BT,
battery, EC fan, EL2 entry with `qcom_wdt`):

```nix
# flake.nix: make the trim part of crossKernel itself
structuredExtraConfig = old.structuredExtraConfig // {
  VIDEO_OV05C10 = nixpkgs.lib.kernel.module;
} // kernelTrim;
```

then drop `crossKernelTrim`/`aspire14-trim` (or keep the name as an alias). `crossKernelGpuExp` inherits it
automatically. The first build after the switch is the same full ccache miss (~17 min); afterwards both
default and experimental kernels share the trimmed cache.
