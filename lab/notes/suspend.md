# Suspend (s2idle) and crash-log persistence (botsnap, Acer Aspire 14 AI, X1P-42-100)

Status: branch `feat/suspend`. It is build-verified (the kernel store path is unchanged) but has **not** been deployed
or tested on hardware. [V] = verified (read on the laptop, in source, or in the built DTB). [I] = inferred.

## TL;DR

- **DTB:** `aspire-dtb` now builds the board .dts as `<board>-base.dtb` and runs `fdtoverlay` with `x1p-sleep.dtbo`.
  That's the same composite the kernel Makefile builds for the IdeaPad Slim 5x (Purwa). The result puts CL5
  (`cluster-sleep-1`, 0x01000054) back on `cluster_pd0/1` as a genpd **`system-state`**, so genpd picks it only from
  system suspend. Then TZ grants the system state `domain-sleep-0` (DRIPS: CX collapse, AOSS sleep, DDR
  self-refresh). Before this change, qcom_stats `cxsd`/`aosd`/`ddr` were 0 since boot. Only the
  EL1 overlay is applied: we run under Gunyah, so `x1-el2*.dtbo` don't apply.
- **`mem_sleep_default=s2idle`:** the laptop shows `/sys/power/mem_sleep` = `s2idle [deep]` [V]. Today
  `systemctl suspend` takes **deep**, meaning PSCI SYSTEM_SUSPEND under Gunyah. Nobody has tested that path, and the
  firmware only does modern standby (FADT `LOW_POWER_S0_IDLE`, no S3). Both the overlay and Windows rely
  on s2idle. After this change, the default is `[s2idle] deep`.
- **ramoops:** there's a 1 MiB `ramoops` reserved-memory node at **0x9_0000_0000**, and `CONFIG_PSTORE_RAM=m`
  is already set in the running kernel [V], so the kernel needs no change. A guard unit (`ramoops-load.service`)
  loads the module only if the reservation really took effect (see "KASLR"). `systemd-pstore` (already enabled
  [V]) archives records to **`/var/lib/systemd/pstore/`**. The DT has no wake alarm on the RTC, so
  **`rtcwake` couldn't work** then (since 2026-12-06 `rtc-cntp` provides rtc1 with an alarm, see below). The remote test wakes the laptop with Wi-Fi WoWLAN instead.

## Update 2026-12-07 (EL2, hardware): WoL is not verified

EL2 s2idle itself now works (final EL2 DTB with `x1-el2-sleep.dtbo`; ADSP
attach-only, CDSP disabled): `systemctl suspend` produced a clean
`PM: suspend entry (s2idle)` / `PM: suspend exit` and resumed with the same
boot id.

Wake-on-LAN did **not** wake it:

- Ethernet `enu2` (`00:e0:4c:68:00:6d`): `ethtool -s enu2 wol g` plus a magic
  packet to `192.168.50.255`/`255.255.255.255` UDP 9 the 7 sent from the
  coordinator produced nothing. The laptop was woken by a **400 ms power-button
  press** (servo).
- The bench helper `bench sleep` enables WoL but **does not send the magic
  packet**; its "woken by Wake-on-LAN" comment is wrong.
- **Wi-Fi WoWLAN** (`ath12k`, `iw phy phy0 wowlan enable magic-packet`) was
  **not** exercised. Treat it as unverified until a real test succeeds.

So do not build a remote s2idle test on WoL. Use the power button (servo), a
timed wake (`rtcwake -d rtc1 -m freeze -s N`), or fix the Wi-Fi WoWLAN path first.

Later on 2026-12-07 [V]: the timed wake works at EL2 too. `rtc-cntp` uses the EL2
virtual timer (CNTHV) there, because KVM owns the EL1 timers; `rtcwake -d rtc1
-m freeze -s 40` woke s2idle by itself after 40 s, and suspend-then-hibernate
works at EL2 (four cycles). Hibernation and the EL1/EL2 choice: `docs/hibernate.md`,
`docs/el2.md`.

## What changed

| File | Change |
|---|---|
| `flake.nix` (`aspire-dtb`) | Compiles `x1p-sleep.dtso` → `.dtbo`, builds `$b-base.dtb`, then `fdtoverlay -i $b-base.dtb -o $b.dtb x1p-sleep.dtbo` (A14 and A16; both are x1p42100). Appends `dts/aspire14-ramoops.dtsi` to the A14 .dts. |
| `dts/aspire14-ramoops.dtsi` | `/reserved-memory/ramoops@900000000`: `reg = <0x9 0x0 0x0 0x100000>`, `no-map`, `record-size` 128 KiB, `console-size` 256 KiB, `ftrace-size`/`pmsg-size` 0, `ecc-size` 16. |
| `suspend.nix` (imported from `aspire14.nix`) | `mem_sleep_default=s2idle`; `blacklist ramoops` (no udev autoload); `ramoops-load.service` (before `systemd-pstore`); `/etc/systemd/pstore.conf.d/50-aspire.conf` with `Storage=external`, `Unlink=yes` (the systemd defaults, made explicit). |

Verified in the built DTB (`dtc -I dtb -O dts`) [V]:
- `/cpus/domain-idle-states/cluster-sleep-1` has `system-state`, `arm,psci-suspend-param = 0x01000054`.
- `/psci/power-domain-cpu-cluster0` and `…cluster1`: `domain-idle-states = <&cluster_cl4 &cluster_cl5>` (phandles 0x21, 0x20b).
- `/psci/power-domain-system`: `domain-idle-states = <&domain_ss3>` (DRIPS 0x0200c354, unchanged).
- `/reserved-memory/ramoops@900000000` is present with the properties above.

Toplevel: kernel `k2dqwxgnidpls8h25ycq47s46r3sgsln-linux-…-7.3.3` (identical to gen 10). The cmdline adds `mem_sleep_default=s2idle`.

## ramoops: region choice and risks

- The DT carve-outs (purwa/hamoa + `/proc/device-tree/reserved-memory` on the laptop) all lie in
  0x8000_0000–0xe36a_0000, plus `llcc-lpi` 0xff80_0000 and `smem` 0xffe0_0000 [V]. RAM is 30 GiB. The high bank
  0x8_8000_0000–0xf_ffff_ffff is a single "System RAM" (EFI conventional) range [V]. Inside it: a few reserved 64 KiB
  blocks at 0x8_843x_xxxx–0x8_8495_xxxx, the kernel image at 0xc_f083_0000 (KASLR), and the kernel's top-down
  memblock allocations from 0xf_d8ba_0000 to the end [V]. The UEFI tables (MEMATTR, ESRT, SMBIOS, ACPI, INITRD) are
  all below 4 GiB [V]. 0x9_0000_0000 is well clear of all of these.
- **KASLR collision.** The arm64 EFI stub places the kernel at a random 2 MiB-aligned address in EFI conventional
  memory and ignores DT reserved-memory. Roughly 0.2 % of boots would land the ~50 MB image on top of the ramoops range.
  In that case the `no-map` reservation fails with -EBUSY (`early_init_dt_reserve_memory`), but
  `of_platform_default_populate_init` still creates the ramoops device. If the driver bound, it would zero
  "its" buffer, which is kernel memory. For that reason the module is blacklisted for autoload, and
  `ramoops-load.service` runs `modprobe ramoops` only when no non-"reserved" `/proc/iomem` resource overlaps
  0x9_0000_0000–0x9_000f_ffff. The guard logic was tested on sample iomem files.
- Only dmesg records are written: `PSTORE_CONSOLE`, `PSTORE_FTRACE` and `PSTORE_PMSG` are not set in the kernel [V]. The
  console zone is reserved for a later config change. With the default `max_reason` (oops), oopses and panics are logged.
  Anything that happens before `ramoops-load` runs (early boot) is not captured. That's acceptable.
- **Does RAM survive the reset?** [I] Likely, but unverified. `panic=10` → `emergency_restart()` → PSCI
  SYSTEM_RESET (cold reset type, since `reboot=` is unset). Under Gunyah, the HLOS VM's PSCI goes to Gunyah, which
  hands the SoC reset to TZ/PMIC (PS_HOLD). On Qualcomm SoCs that is normally a PMIC *warm* reset with DDR kept in
  self-refresh: the `xbl-ramdump` carve-out exists precisely because DDR content survives into XBL. The unknowns are
  (a) whether Insyde UEFI scrubs or allocates high DDR on the way back up, (b) TCG MOR: if Windows ever set the
  MemoryOverwriteRequest bit, firmware wipes RAM on reboot, and (c) the Gunyah vWDT bite path. ECC
  (16 bytes) and the ramoops signature detect partial corruption: a bad buffer is just zapped. If the test below
  shows no record, try `reboot=warm` (PSCI SYSTEM_RESET2 warm) as a follow-up.

## RTC wake: not possible

**Update 2026-12-06:** timed wake works another way. For s2idle there is `rtc-cntp` (pkgs/rtc-cntp,
loaded at boot): rtc1 with an alarm on the CPU's physical timer, so `rtcwake -d rtc1 -m freeze` and
suspend-then-hibernate work. For poweroff/hibernate the ADSP time-and-alarm timers work, so far as a
lab module. See
`docs/troubleshooting.md` ("Wake alarm"). The rtc-pm8xxx alarm itself stays unusable as described below.

`/sys/class/rtc/rtc0` (`rtc-pm8xxx`, pmk8550) has **no `wakealarm`** [V], because `hamoa-pmics.dtsi` marks it
`qcom,no-alarm; /* alarm owned by ADSP */` [V]. `rtcwake -m freeze -s 30` fails ("wakealarm not supported").
Removing `qcom,no-alarm` would fight the ADSP over the alarm, so this branch doesn't do it.
Remote-capable wake sources:
- **Wi-Fi WoWLAN magic packet.** ath12k (WCN7850) advertises magic-packet, disconnect and pattern wake [V]
  (`iw phy phy0 info`). It's off right now. Whether ath12k's PCIe interrupt actually wakes s2idle on this platform is [I].
- EC events (lid, power button, AC plug): `wakeup-source` on the EC node. They need a person, or happen by
  accident (AC/battery events).
- `pm_test` (CONFIG_PM_DEBUG=y, `/sys/power/pm_test` exists [V]). For s2idle it supports `freezer`/`devices`/`platform`:
  devices go through suspend_noirq, then auto-resume after 5 s. It doesn't reach the low-power state, but it exercises
  every driver's suspend/resume with no wake source needed.

## Remote test plan (coordinator, no user)

Context: the test generation is booted **one-shot**. Any reset, whether watchdog, panic or forced, returns to the
default generation, which doesn't have this DTB/ramoops. **Agree with the audio agent first**: suspend tears down
the sound card and PipeWire streams.

**0. After boot: sanity checks (read-only)**
```sh
cat /proc/cmdline | tr ' ' '\n' | grep mem_sleep         # mem_sleep_default=s2idle
cat /sys/power/mem_sleep                                 # [s2idle] deep
ls /proc/device-tree/cpus/domain-idle-states/cluster-sleep-1/   # contains system-state
od -An -tx4 --endian=big /proc/device-tree/psci/power-domain-cpu-cluster0/domain-idle-states  # two phandles
sudo cat /sys/kernel/debug/pm_genpd/power-domain-cpu-cluster0/idle_states  # S0 (CL4) + S1 (CL5)
systemctl status ramoops-load systemd-pstore --no-pager
sudo dmesg | grep -iE 'ramoops|pstore|reserved mem.*ramoops'
#   expect: "OF: reserved mem: 0x0000000900000000..0x00000009000fffff (1024 KiB) nomap ... ramoops@900000000"
#           "ramoops: using 0x100000@0x900000000, ecc: 16", "pstore: Registered ramoops as persistent store backend"
cat /sys/module/pstore/parameters/backend                # ramoops
```
**Must hold:** cluster S1 (CL5) usage stays **0 at runtime**. Read `idle_states` twice, a minute apart. If S1
counts up outside suspend, `system-state` isn't being honoured, and CL5 at runtime hits the DC ZVA erratum. In that
case, stop and roll back.

**1. Baseline counters**
```sh
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}    # all 0 so far
sudo cat /sys/kernel/debug/pm_genpd/power-domain-{cpu-cluster0,cpu-cluster1,system}/idle_states
cat /sys/class/power_supply/qcom-battmgr-bat/{status,energy_now,capacity}   # on battery if possible
```

**2. Driver suspend/resume dry run (no wake source needed, auto-resumes after 5 s)**
```sh
echo devices  | sudo tee /sys/power/pm_test && echo freeze | sudo tee /sys/power/state
echo platform | sudo tee /sys/power/pm_test && echo freeze | sudo tee /sys/power/state
echo none     | sudo tee /sys/power/pm_test
sudo dmesg | tail -80     # look for "PM: ... failed", -ETIMEDOUT, remoteproc, ath12k, qcom-battmgr, EC errors
```
Check that the EC driver wrote 0xA6 (dmesg debug if enabled), and that Wi-Fi (`ping`), BT (`bluetoothctl show`),
audio (`wpctl status` shows the speaker sink), and fan/EC feeding (`sensors`, fan RPM non-zero under load) still work.

**3. Real s2idle with a WoWLAN wake** (on battery, so AC events don't wake it)
```sh
MAC=$(cat /sys/class/net/wlP4p1s0/address)
sudo iw phy phy0 wowlan enable magic-packet disconnect
# detach so the ssh session can drop cleanly:
sudo systemd-run --on-active=5 systemctl suspend
# from the coordinator, after ~10 min:
wakeonlan -i 192.168.50.255 "$MAC"     # or: etherwake / python magic packet, UDP 9
```
If it doesn't come back within about 1 min of the packet, it either isn't waking or is hung in resume. That needs a person: lid
or power button (or a 10 s long-press to force power-off).

**4. After resume**
```sh
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}   # count > 0 = CX collapse / AOSS sleep / DDR LPM reached
sudo cat /sys/kernel/debug/pm_genpd/power-domain-{cpu-cluster0,cpu-cluster1,system}/idle_states  # CL5 S1 and system S0 usage up
cat /sys/power/suspend_stats/{success,fail,last_failed_dev,last_failed_step} 2>/dev/null
cat /sys/kernel/debug/suspend_stats 2>/dev/null | head -20
sudo dmesg | grep -iE 'PM:|suspend|resume|error|fail|timeout' | tail -60
cat /sys/class/power_supply/qcom-battmgr-bat/{energy_now,capacity}   # drain over the 10 min
sudo iw phy phy0 wowlan disable
```
Then re-run the Wi-Fi, BT, audio, EC fan and display checks from step 2. Good: `cxsd`/`aosd` counts and accumulated time grow, and
drain is in the hundreds-of-mW range (≈ < 0.1 Wh per 10 min) [I]. Bad: counters still 0. That means something holds CX:
suspects are the `pd_ignore_unused clk_ignore_unused` GDSCs, USB/PCIe links, or remoteprocs not
voting off.

**5. ramoops end-to-end (only with the user's go-ahead: deliberate panic + reboot)**
The record has to be read by a boot that has the ramoops node. Make this generation the default (or `bootctl
set-oneshot` it again) first.
```sh
echo c | sudo tee /proc/sysrq-trigger    # panic → reboot after 10 s
# after reboot:
sudo ls -R /var/lib/systemd/pstore/       # dmesg-ramoops-0 with the "sysrq triggered crash" trace
journalctl -b -u systemd-pstore -u ramoops-load
```
No record means RAM didn't survive this reset path. Try `reboot=warm` next (see above).

## Risks

- **Resume hang.** `sbsa_gwdt` stops the watchdog in its `.suspend` callback and restarts it in `.resume` [V source].
  A hang in the s2idle loop or the noirq/early resume phases is therefore **not** caught by the watchdog: someone has
  to long-press the power button. A hang after device resume (userspace thaw, a driver's work item) is caught: 30 s
  watchdog, then a reboot into the default generation.
- **Doesn't wake on WoWLAN.** Same remedy: it needs a person.
- **CL5 at runtime** (the erratum) if genpd ignored `system-state`. The step 0 check catches this. The jglathe kernel
  has the support (`drivers/pmdomain/core.c`).
- **EC 0xA6 modern-standby bits** are sent from the device suspend/resume callbacks. If resume
  misbehaves around the EC, retest with `acer_aspire_ai_ec.standby_notify=0`.
- **ramoops**: guarded against the KASLR overlap. The remaining unknown is whether firmware preserves the region.

## Results (gen 15, 2026-12-03, remote)

- **Dry runs** (`pm_test devices`, `pm_test platform`): pass; Wi-Fi re-associates within seconds, BT/audio/EC fine.
- **Real s2idle:** works. First attempts woke after ~2 s: wake IRQ 214 = `dp_hs_phy_irq` (PDC 50) of **a200000.usb**
  (usb_2 = SD card reader, card inserted). Fix: udev rule disabling that controller's wakeup (`suspend.nix`).
- **Deep sleep reached:** `qcom_stats` cxsd/aosd/ddr went 0 → 3/2/4 during the short sleeps (CX collapse + DDR
  self-refresh never happened before the x1p-sleep overlay).
- **Wi-Fi wake (WoWLAN magic packet):** works — woke via IRQ 244 (`0004:00:00.0:wakeup`, the WCN7850's PCIe wake).
  With WoWLAN armed the deep-sleep counters did NOT advance during a ~60 s sleep (the Wi-Fi/PCIe stays powered), so
  keep WoWLAN off by default and enable it only when remote wake is wanted (`iw phy phy0 wowlan enable magic-packet`).
- Battery drain in suspend: not measured yet (laptop on the charger at 100 %); needs an unplugged overnight-style run.
- Still to test: lid close → suspend, lid open → resume (needs a person), USB keyboard/ESP32 bridge as a wake source.
