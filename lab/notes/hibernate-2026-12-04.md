# Hibernate (S4) on botsnap — session 2026-12-04 (works)

Supersedes the hibernate parts of HANDOVER.md §4. The test systems were built from
`snapdragon-nix` (`aspire14-hibconsole` with diagnostics, `aspire14-hibprod` with the real fixes only)
and booted from a hand-written entry (`/boot/loader/entries/hibtrace.conf`, files in
`/boot/EFI/hibtest/`), never through the system profile. That entry is removed again. The final
check ran on the user's real system, `nixos-botsnap` gen 70 (gen 69 before).

## Result

**Hibernate works on the user's installed system.** `nixos-botsnap` generation 70 (built on
the desktop with the `snapdragon` changes, installed as the boot default): 5 of 5 consecutive
hibernate/restore cycles in one boot session (V1-V5), Plasma running, nothing prepared before
the cycles. Every cycle: same `boot_id` afterwards (a real restore), alive after 45 s idle, Wi-Fi
reconnected by itself (0% loss to the AP), Bluetooth controller present and a BLE scan finding
6-13 devices, no GPU errors, no NVMe polled completions, watchdog running, no failed units, no
hook errors.

Before that, on the same code: 6 restores in one session on the purwa test system
`aspire14-hibprod` (T3, R1-R5) and 5 on a laptop-built `nixos-botsnap` (U1-U5). Wi-Fi in those
two series could not associate because the home AP "boostiest booster" was not broadcasting
(the router still answered on the wire); V1-V5 used a temporary hotspot on the desktop's Wi-Fi
card (`nmcli dev wifi hotspot`, profile deleted afterwards).

Until the next reboot after a resume: no audio, no battery readings, no NPU (DSPs dead, restart
after a restore times out). Starting a hibernate takes ~25 s before the image is written (mostly
the audio unbind waiting for the dead ADSP). Power-off at the end is a reset (fixed 2026-12-06: it was
`vreg_l3j_0p8` going off at shutdown, 73f6041; now it stays off), so the laptop comes
straight back and resumes.

### How a cycle is tested

`scratchpad/rcycle.sh` (session scratchpad; the method, in short): record `boot_id`, run
`systemctl hibernate`, wait for the power cycle (gap in ping), wait for ssh, idle 45 s watching
only ICMP (the watchdog bug showed up only when the machine was left alone), compare `boot_id`,
then check Wi-Fi (association, IP, ping to the AP), BT (`bluetoothctl list`, `scan le` count),
GPU errors in dmesg, `completion polled`, watchdog state, failed units. A machine that is merely
up again proves nothing: lost images look like that.

## Problems found and fixed (in order), with evidence

| # | Problem | Evidence | Fix |
|---|---|---|---|
| 1 | Restored kernel reads DBI of the unclocked **Wi-Fi PCIe host** (1c08000) -> NoC stall -> reset | fb tracer: last `+noirq ... 1c08000.pcie` without `-` | **initrd**: load `pwrseq_qcom_wcn` + `pci_pwrctrl_pwrseq`, wait for 1c08000 to bind (`hibernate-initrd-wifi.nix`) |
| 2 | **LPASS audio** touched while the ADSP is dead -> SoC reset | 2632 runtime-PM log | pre-hook unbinds the audio stack |
| 3 | **TLMM** pin config lost in the power cycle | BT UART dead until re-probe | **patch 2633** |
| 4 | **GENI UART** setup lost, `port->setup` stays true | BT `0xfc00 tx timeout` | **patch 2634** |
| 5 | `hib_skip_restore_pm=1` (diagnostic) breaks NVMe | `nvme state: connecting` | not used |
| 6 | ADSP restart oops `clk_q6dsp_prepare` NULL drvdata | oops trace | **patch 2631** |
| 7 | Wi-Fi/BT drivers believe firmware still runs | WMI / HCI timeouts | pre-hook unloads ath12k + hci_uart, post-hook reloads |
| 8 | **GIC LPI tables at a different address every boot**; EnableLPIs locks PROPBASER/PENDBASER to the boot kernel's tables -> MSIs lost at random (NVMe "completion polled") | table PAs differ between boots | **patch 2638** + `dts/aspire14-gic-lpi.dtsi` (fixed region 0x8fff00000); 2636/2637 replay the ITS state |
| 9 | PMIC temp-alarm IRQ storm | /proc/interrupts | hooks unbind/rebind spmi-temp-alarm |
| 10 | DSP pollers block 10-20 s each | glink timeouts | pre-hook stops npu-load, unbinds FastRPC + battmgr |
| 11 | adreno freeze -EBUSY with KWin rendering | "Timeout waiting for GPU to suspend" | pre-hook `chvt 2`, post-hook back |
| 12 | **coresight** loads despite the blacklist (dependency of coresight_cti/...), floods "qdss already disabled" clock warnings during hibernate | journal of the failed K3 | `install coresight false` in modprobe.d |
| 13 | **Image signature lost**: nothing flushes the NVMe write cache, SYSTEM_OFF resets -> next boot "Image not found (code -22)" although "Image saving done" | netconsole + noresume boot: swapon finds "software suspend data" only with the flush | **patch 2639** (`blkdev_issue_flush` after the signature) |
| 14 | **Watchdog** (sbsa_gwdt): suspend/resume only handle firmware-started watchdogs. Started by systemd it keeps counting while frozen, and after a restore the hardware is in the boot kernel's state -> reset ~20-30 s after the restore (or 10-150 s, whenever PID 1 went quiet) | restored sessions died at random; first survivor with 2640 | **patch 2640** |
| 15 | **GPU after restore**: zap shader "loaded" flag, GMU RSC/PDC setup and GMU status bits are one-time state lost in the power cycle | "GMU firmware initialization timed out", "Unable to power on the GPU RSC", SMMU faults SID 5 | **patch 2641** (.restore callback) |
| 16 | iris video codec "failed to resume" spam; videocc/camcc PLL setup only at probe | netconsole | hooks unbind/rebind iris; videocc/camcc in the initrd |

**Earlier "passes" were not restores.** A machine that is up again after `systemctl hibernate`
may have cold-booted (lost image). Check `boot_id` before/after; `cycle.sh`/`t.sh` do that now.

## Open

1. **DSPs (ADSP/CDSP) after restore**: start times out. Patch 2635 (IPCC/CPUCP re-enable) is
   written, untested.
2. SCMI: one "timed out in resp ... failed to register for limits change notifier for domain 1"
   per cycle while CPUs come back online. cpufreq keeps working; not looked at further.
3. Power-off at the end of hibernate is a reset (PSCI SYSTEM_OFF; fixed 2026-12-06, see
   docs/troubleshooting.md): the laptop boots and resumes
   right away. EFI one-shot variables don't survive it.

## Tooling that worked

- **Framebuffer tracer** (patches 2628/2630/2632): bars + direct GOP text log, readable on the
  camera even with IRQs off and across the jump. Note: 2632 keeps it armed after resume and
  slows the system badly; remove it once done (it is currently removed).
- **Netconsole** across the whole cycle (set `nmcli dev set enu2 managed no` first, NM takes the
  interface down when sleep starts): `modprobe netconsole
  netconsole="6666@192.168.50.84/enu2,6666@192.168.50.58/30:56:0f:13:9f:dc"`, `dmesg -n 8`,
  host `socat -u UDP-RECV:6666 -`. Survives the restore, works while disk I/O is dead.
- On a stalled system, shell builtins still work: `while read l; do echo $l; done < /sys/…`.

## Patches (snapdragon-nix/patches)

Real fixes (`crossKernelHib`, also in `snapdragon/modules/kernel.nix`): 2631, 2633, 2634, 2636,
2637, 2638, 2639, 2640, 2641. Diagnostics only (`crossKernelHibdbg`): 2627, 2628, 2630, 2632;
2629 (PCIe forced power-down) is unused. 2635: written, not in any kernel.

## Side findings

- The user's WireGuard profile `peer1` routed 192.168.50.0/24 into the tunnel (metric 50) and
  hid the laptop from the LAN. Autoconnect was turned off at the user's request
  (`nmcli c up peer1` still works by hand).
- `hibernate-botsnap-compat.nix` declares the `botsnap` account in the test systems, so a test
  boot doesn't delete or reset it.
