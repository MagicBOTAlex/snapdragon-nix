# Hibernation (S4)

Opt-in: `snapdragon.hibernate.enable = true;` plus, in the host config, a swap
area and the resume location (`swapDevices`, `boot.resumeDevice`, and
`resume_offset=` for a swapfile).

## What works

Verified 2026-12-05 on `nixos-botsnap` gen 79-82, each item checked after a
real restore (same `boot_id`, camera on the screen):

- Image write, power-off, resume through the initrd, restored session,
  repeatedly in one session.
- Display: the desktop at 120 Hz (the interface's frame counter, not only the
  clock framework's view), no underruns.
- Sound card and speakers' amplifiers back; the microphone records.
- NPU (CDSP/FastRPC), battery/charger readings (ADSP).
- Wi-Fi and Bluetooth (BLE scan), camera (picture taken), hardware video
  decode (bit-exact against software).
- GPU, NVMe, USB, input, the hardware watchdog.
- Suspend (s2idle) afterwards in the same session, woken by the power button,
  with the same devices checked again.
- Waking from hibernation at a set time (since 2026-12-08): `echo +SECONDS | sudo tee
  /sys/class/rtc/rtc2/wakealarm`, then `systemctl hibernate` (`rtc-tad`, `docs/features.md`).

## What doesn't

- Fixed 2026-12-06: the power-off at the end of the image write used to be a
  reset, so the laptop booted again right away and resumed. The cause was Linux
  switching off `vreg_l3j_0p8` (a QREF supply) at shutdown. Since 73f6041 it
  stays off (PMIC: SHUTDOWN 0x04) until the power button or a wake alarm turns it on.
  See `docs/troubleshooting.md`.
- Suspend-then-hibernate works (2026-12-06, stock configuration, two cycles in a row): s2idle,
  a timed wake after `HibernateDelaySec`, image, power-off, resume with the same `boot_id` and
  every device back. It needs two pieces:
  - an alarm-capable RTC for `CLOCK_BOOTTIME_ALARM` (`rtc-cntp`; without it logind calls the verb
    unsupported);
  - the device hooks around the hibernate step. Suspend-then-hibernate is one systemd-sleep run, so
    `hibernate.target` never fires. A system-sleep hook starts `hibernate-pre`/`-post` when
    `SYSTEMD_SLEEP_ACTION=hibernate`. User sessions are not frozen for it, because unbinding the
    sound card waits for PipeWire to close its PCMs.

  Without the hooks the restored kernel kept the running ADSP's glink channels and the
  firmware-started ADSP opened them again: "Unable to insert channel into rcid list", duplicate
  rpmsg devices, battmgr -110, hung tasks.
- Any early s2idle wake ends suspend-then-hibernate (systemd treats it as a manual wake). The SD card
  reader's USB controller was such a wake source; its wakeup is disabled on driver bind
  (`nixos/suspend.nix`). If it stays awake, check `/sys/power/pm_wakeup_irq`.
- After a hibernate power-on the PMIC log shows two firmware hard-reset cycles
  instead of the usual one. It is harmless so far, and unexplained.
- Rebooting from a restored session can hang in shutdown.

## At EL2

See `docs/el2.md` for the EL1/EL2 choice. Verified 2026-12-07 at EL2 (ADSP
attach-only, CDSP disabled): plain hibernate (three real cycles, two in one
session), suspend-then-hibernate (four cycles: s2idle, timed wake on the EL2
virtual timer, image, power-off, restore), s2idle in a restored session. After a
restore: NVMe/ext4 without errors, KVM, display, Wi-Fi, Bluetooth controller,
speakers and microphone, battery, video decode bit-exact.

At EL2 Linux owns hardware that Gunyah owns at EL1, so it needs more:

| Problem | Fix |
|---|---|
| The PCIe SMMU (`15400000`, enabled by `x1-el2.dtso`) has no PM callbacks; after a restore it still uses the boot kernel's stream table and command queue: every NVMe command times out, ext4 aborts its journal | 2670 reprograms it in `restore_early`. Not earlier: it runs on the PCIe controllers' clock votes and reads as zeros before their noirq resume |
| A broken restore came back on every power cycle: the boot kernel's signature reset stayed in the NVMe cache | 2671 writes it with FUA (useful at EL1 too) |
| The APSS watchdog (`qcom_wdt`, 32 s maximum) is restarted at thaw and bit while the image was written and read back | `hibernate-pre` stops systemd's runtime watchdog, `hibernate-post` re-arms it |
| Video firmware reload after a restore: -EEXIST on the old IOMMU mapping (no TZ at EL2) | 2672 |
| Both entries of a generation share the kernel, so an EL2 image could be restored by the EL1 entry or the other way round | 2673 records the exception level in the image and refuses a mismatch; that boot starts fresh |
| Suspend-then-hibernate reported unsupported (`CanSuspendThenHibernate` = `na`): no alarm RTC, the EL1 timers belong to KVM | `rtc-cntp` uses the EL2 virtual timer at EL2 |
| The ADSP comes back `attached`, not `running`; `hibernate-post` waited 20 s for the disabled CDSP | `hibernate-post` accepts `attached` and waits only for the DSPs that existed before |

The resume has to go through the entry that wrote the image: same generation (the arm64 code
refuses another kernel build) and same exception level (2673). With `aspire.el2.default` the
main entry of the newest generation is the default, so a normal power-on does that.

## Why it needs extra parts

Between writing the image and restoring it the machine cold-boots; the boot
kernel (initrd) loads the image and jumps into it. Every piece of hardware or
firmware state the restored kernel set up once and still believes in is gone
or different. The pattern of almost every fix below: something is written only
at probe, or skipped because the value "did not change".

| Problem | Fix |
|---|---|
| The image signature stays in the NVMe write cache and the reset at power-off loses it: "Image not found" | 2639 flushes the disk after the signature |
| Watchdog keeps counting / boot kernel's state: reset ~30 s after a restore | 2640 |
| GICv3 LPI tables at a different address every boot; MSIs (NVMe, PCIe) lost | fixed region `linux,gic-lpi-tables` (`dts/aspire14-gic-lpi.dtso`, 2638); 2636/2637 replay the ITS state |
| GIC distributor SPI enables/config are the firmware's | 2642 saves and restores them |
| GPU: zap shader and GMU RSC/PDC setup are one-time | 2641 |
| Display black: firmware leaves the eDP pixel clock at 319.49 MHz (1 pixel/clock); the restored kernel wants 159.745 MHz and `clk_set_rate()` skips the write because the cached rate matches; the interface runs at 240 Hz and underruns | 2649 reprograms the DP clock generators on the next prepare after a restore |
| TLMM pins lost | 2633 |
| PMIC GPIO pads lost (first USB-C retimer unpowered: "failed to set orientation: -6") | 2652 |
| PMIC interrupt types lost; the SPMI arbiter no longer forwards wakeup interrupts (power key), so a later s2idle can't be woken | 2653 programs the types again and re-enables the arbiter for unmasked interrupts |
| PDC (wake-up interrupt routing) lost | 2654 |
| IPCC/CPUCP mailbox signals off | 2635 |
| GENI UART (Bluetooth) setup lost | 2634 |
| DSPs: SMEM/SMP2P are rebuilt by the firmware, so a DSP's "ready" never arrives | pre-hook unbinds smp2p-adsp/cdsp (the remoteprocs go with them), post-hook binds them again; the remoteprocs re-probe and boot |
| LPASS registers need the ADSP's clocks: stopping the ADSP with audio loaded resets the SoC | pre-hook unloads the whole audio stack first, post-hook reloads it |
| PipeWire after the card comes back: WirePlumber saves "off" as the card's profile (no sinks, also after reboots), or PipeWire stops answering ("Protocol error"); seen with suspend-then-hibernate, where user sessions keep running | `hibernate-post` drops a saved "off" profile and restarts each logged-in user's PipeWire, pipewire-pulse and WirePlumber |
| Audio stack not reloadable: IRQ domain leak, stale IRQ mapping, runtime PM left on, speaker reset line not rebindable, 5 s unmap timeouts | 2643, 2644, 2646, 2651, 2648 |
| Video codec firmware gone ("failed to resume") | 2650 reloads it on the next open |
| Wi-Fi/BT firmware gone | pre-hook unloads ath12k/hci_uart, post-hook reloads |
| Wi-Fi PCIe host unclocked if the boot kernel didn't probe it (NoC stall) | initrd loads `pwrseq_qcom_wcn` + `pci_pwrctrl_pwrseq` and waits (≤5 s) for 1c08000.pcie |
| Clock-controller PLL setup happens at probe only | videocc/camcc are force-loaded in the initrd |
| Adreno freeze times out (-EBUSY) with the compositor rendering | pre-hook switches to VT 2, post-hook back |
| PMIC temp-alarm interrupt storm | pre-hook unbinds spmi-temp-alarm, post-hook rebinds |
| coresight runtime PM floods clock warnings | `install coresight false` |

The hooks are `hibernate-pre.service` / `hibernate-post.service` (the journal
shows what each step did). The pre-hook takes about 5 s.

## Checking a cycle

A cycle only counts if the session survived: compare
`/proc/sys/kernel/random/boot_id` before and after. A machine that is simply
up again may have cold-booted (that is what a lost image looks like).

Two ways to split a problem:

- `echo test_resume > /sys/power/disk` restores the image without a cold boot.
  If that works and a real cycle doesn't, the cause is state the cold boot
  changed, not the restore path.
- Trust hardware counters over framework caches: `clk_summary` prints cached
  rates; the display bug only showed in the interface's frame counter
  (`lab/tools/laptop/intffps.py`).

The bench tooling (`lab/tools/bench`: `bench hib`, `bench sleep`, `bench check`)
runs a cycle with netconsole, camera frames and a device check. For kernel
messages across a cycle use netconsole on the USB Ethernet adapter with the
interface unmanaged in NetworkManager.
