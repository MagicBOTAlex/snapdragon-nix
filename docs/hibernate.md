# Hibernation (S4)

Opt-in: `snapdragon.hibernate.enable = true;` plus, in the host config, a swap
area and the resume location (`swapDevices`, `boot.resumeDevice`, and
`resume_offset=` for a swapfile).

## What works

Verified on 2026-12-04: 5 consecutive hibernate/restore cycles in one
session on the installed system, Plasma running.

- Image write, power-off, resume through the initrd, restored session,
  repeatedly in the same session.
- The graphical session and the GPU, NVMe, USB, display, input.
- Wi-Fi and Bluetooth (incl. BLE scanning) come back.
- The hardware watchdog keeps running.

## What doesn't (until the next reboot)

- Audio, battery/charger readings, the NPU. The ADSP/CDSP are reset by the
  cold boot in between and restarting them after a restore times out, so their
  users are detached before hibernating.
- Power-off at the end of the image write is a reset (PSCI SYSTEM_OFF): the
  laptop boots again right away and resumes. EFI one-shot boot variables don't
  survive it.

## Why it needs extra parts

Between writing the image and restoring it the machine cold-boots; the boot
kernel (initrd) loads the image and jumps into it. Hardware and firmware state
the restored kernel relies on is gone or different:

| Problem | Fix |
|---|---|
| The image signature stays in the NVMe write cache and the reset at power-off loses it: next boot says "Image not found" | patch 2639 flushes the disk after writing the signature |
| The watchdog keeps running (or is armed differently by the boot kernel) and nobody pings it as expected: reset during the image write or ~30 s after the restore | patch 2640 stops it while frozen and reprograms/stops it on restore |
| GICv3 LPI property/pending tables are allocated at a different address each boot; firmware locks PROPBASER/PENDBASER to the boot kernel's tables, so MSIs (NVMe, PCIe) are lost after restore at random | fixed reserved region `linux,gic-lpi-tables` at 0x8fff00000 (`dts/aspire14-gic-lpi.dtsi`, patch 2638) |
| ITS mappings (device/collection/event tables) are gone | patch 2636 replays MAPC/MAPD/MAPTI on restore; 2637 pre-allocates msi-map device-table pages |
| GPU: zap shader and GMU RSC/PDC setup are done once and lost ("GMU firmware initialization timed out") | patch 2641 redoes them after a restore |
| Adreno freeze times out (-EBUSY) with the compositor rendering | pre-hook switches to VT 2, post-hook switches back |
| TLMM pin configuration lost for pins the boot kernel didn't use | patch 2633 saves/restores TLMM |
| GENI UART (Bluetooth) firmware/FIFO setup lost | patch 2634 redoes the port setup |
| q6dsp clock NULL drvdata oops | patch 2631 |
| Wi-Fi PCIe host unclocked if the boot kernel didn't probe it → NoC stall | initrd loads `pwrseq_qcom_wcn` + `pci_pwrctrl_pwrseq` and waits (≤5 s) for 1c08000.pcie before resuming |
| Clock-controller PLL setup happens at probe only | videocc/camcc are loaded in the initrd so the boot kernel redoes it |
| Wi-Fi/BT firmware gone | pre-hook unloads ath12k/hci_uart, post-hook reloads |
| Video codec (iris) "failed to resume" | pre-hook unbinds it, post-hook rebinds |
| LPASS registers inaccessible with the ADSP dead → SoC reset | pre-hook unbinds the audio stack |
| PMIC temp-alarm interrupt storm | pre-hook unbinds spmi-temp-alarm, post-hook rebinds |
| DSP users block for 10–20 s per request | pre-hook stops npu-load, unbinds FastRPC and battmgr |
| coresight runtime PM floods clock warnings during the hibernate | `coresight` cannot load (`install coresight false`; a blacklist alone is bypassed by dependencies) |

The hooks are `hibernate-pre.service` / `hibernate-post.service` (the journal
shows what each step did). Audio codec drivers without an unbind attribute are
skipped; their parents (SoundWire masters, sound card) are unbound instead. The pre-hook takes about 25 s, most of it waiting
for the audio stack to let go.

## Checking a cycle

A cycle only counts if the session survived: compare
`/proc/sys/kernel/random/boot_id` before and after. A machine that is simply
up again may have cold-booted (that is what a lost image looks like).

`journalctl -b -u hibernate-pre -u hibernate-post -u systemd-hibernate`.
"PM: Image restored successfully" is a debug message (`pm_debug_messages`).
Signs of trouble: `PM: Image not found` in the boot after a hibernate,
`nvme … completion polled` (LPIs lost), `Timeout waiting for GPU to suspend`
(freeze aborted, nothing written), `GMU firmware initialization timed out`.

For kernel messages across the whole cycle use netconsole on the USB Ethernet
adapter, with the interface set to unmanaged in NetworkManager (it takes
managed interfaces down when sleep starts).
