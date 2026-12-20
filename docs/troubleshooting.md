# Troubleshooting: symptom index

Problems that were hard to find, by symptom, so that a similar one can be traced faster.
Each entry says what it looked like, the cause, the fix, and how it was found.

## Power off reboots instead (or "pressing Fn/power reboots")

**Symptom.** `systemctl poweroff` turns the laptop back on about 5–50 s later, on battery as
well as on the charger. The PMIC power-on log shows `Reset by PS_HOLD`, reset type
`Hard Reset (0x07)`. A key glitch that becomes a power-key press "reboots" the laptop for the same
reason.

**Cause.** At `device_shutdown()`, Linux turned off `vreg_l3j_0p8` once its last known
consumer let go. In the Aspire DT those consumers are the eDP PHY (display shutdown) and both USB HS
PHYs (`dwc3_qcom_remove()` for `a600000` and `a800000`). The rail also feeds the TCSR QREF/refgen
reference clocks; upstream `purwa-iot-som.dtsi` and `x1-asus-vivobook-s15.dtsi` list it as a
`vdda-qref*`/`refgen2` supply. With QREF unpowered the SoC hung and reset before PSCI SYSTEM_OFF
ran, with no oops.

**Fix.** `dts/aspire14-qref-supply.dtso` (`regulator-always-on`, commit 73f6041). Afterwards
plain poweroff stays off, and the PMIC logs reset type `SHUTDOWN (0x04)`.

**How it was found** (reuse for any "dies during shutdown" problem):
- Run `device_shutdown()` piecewise from a lab module, then call PSCI SYSTEM_OFF directly, and
  watch netconsole over Wi-Fi.
- Every run that reset stopped printing during the last teardown and never reached the SYSTEM_OFF
  line.
- **The shutdown order changes between boots** (device registration is async): a positional
  bisect gives contradictory answers. Select devices by name, then force the order.
- The trigger was a combination: any two of {display, USB a600000, USB a800000} were fine, and all
  three reset. When a problem needs a combination, list the regulators, clocks and power domains
  the members share in the DT. A rail with "3 consumers" that dies with the last one is the
  pattern.
- Confirm with an extra reference: `regulator_get()` plus `regulator_enable()` on one consumer,
  which turned the reset into a clean power-off.

General lesson: **a DT that leaves out a supply's real consumers lets Linux switch it off** (here at
shutdown; the same can happen in runtime PM or `regulator_init_complete`). Compare the board DT's
supply list with recent upstream DTs of the same SoC.

## Reading the PMIC power-on (PON) log

The PMIC keeps a ring of reset and power-on events in SDAM (SID 0, about 0x7445–0x75ff), readable
from the SID 0 regmap in debugfs.
- Read the newest entries as pairs: `Reset` + `Reset type` (how it went down), then `PON` reasons
  (why it came up: `CBLPWR`, `RTC`, `KPDPWR`, `SW Reset`).
- **After every cold boot, firmware does one extra `Hard Reset (0x07)` + `SW Reset` cycle.** The
  newest pair therefore always looks like a hard reset. The pair before it is the real shutdown
  (`SHUTDOWN 0x04` for a working poweroff).
- A power-on from the RTC alarm shows `PON RTC (0x0621)`.

## Wake alarm (RTC) is "not supported"

`rtc-pm8xxx` has no alarm (`qcom,no-alarm`): the PMIC RTC alarm belongs to the ADSP's battery
manager, which implements the ACPI Time-and-Alarm device over pmic_glink.
- Timed wake from s2idle: use the EL1 physical timer (CNTP, PPI 14 / GIC 30). TrustZone carries
  its deadline into the always-on wake timer during CPU suspend, so an `rtc` device on top of it
  wakes s2idle (`rtcwake -m freeze`, alarmtimer, suspend-then-hibernate).
- At EL2 the EL1 timers belong to KVM (`kvm guest ptimer/vtimer` in `/proc/interrupts`) and the
  kernel's tick is the EL2 physical timer. `rtc-cntp` uses the EL2 virtual timer (CNTHV, PPI 12)
  there, which TrustZone also takes into the wake deadline. dmesg says which one:
  `wake alarm on CNTHV, EL2 virtual timer`.
- Wake from poweroff or hibernate: the ADSP's ACPI time-and-alarm timers over pmic_glink (AC
  timer on the charger, DC timer on battery), in the repo as `pkgs/rtc-tad` (rtc2).
  - **Never set a timer to 0.** That sets a sticky retention flag. rtc-tad never sends 0.
  - An AC-timer alarm without the charger: firmware powers the laptop off again. A DC-timer alarm
    with the charger attached most likely does not wake either (ACPI power-source match; the one
    failed run had only the DC timer armed on the USB-C charger). rtc-tad arms both timers.
  - Stopping the ADSP (the hibernate pre-hook, at EL1 and EL2) keeps the armed alarm: SDAM and
    the PMIC alarm registers are unchanged.
  - An armed timer survives reboots; it expires harmlessly while Linux runs.
  - rtc2 reads fail with "Transport endpoint is not connected" while the ADSP is down (between
    the hibernate hooks, or after a pre/post run without the cold boot in between).
- The s2idle part is in the repo as `pkgs/rtc-cntp` (rtc1). It is also what makes systemd allow
  suspend-then-hibernate: without an alarm-capable RTC, logind answers "Sleep verb
  'suspend-then-hibernate' is not configured or configuration is not supported".
- The poweroff/hibernate part is `pkgs/rtc-tad` (rtc2), verified on the charger and on battery.

## Suspend-then-hibernate does nothing, or never hibernates

- "Sleep verb ... not supported": no alarm-capable RTC (load `rtc-cntp`; check that rtc1 has `wakealarm`).
  `busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanSuspendThenHibernate`
  answers `na` without one. An older `rtc-cntp` refused to load at EL2.
- It suspends but comes back after a second and stays up: an early wake counts as a manual wake.
  `cat /sys/power/pm_wakeup_irq`, then look that IRQ up in `/proc/interrupts`. Example: PDC 50
  `dp_hs_phy_irq` was the SD card reader's USB controller.
- After the resume the ADSP is broken (glink "rcid list", battmgr -110): the hibernate hooks
  didn't run (`journalctl -b | grep hibernate-pre`).
- "On battery" checks: the USB-C charger is `qcom-battmgr-usb`. `qcom-battmgr-ac` stays 0 with the
  USB-C charger plugged in.

## Hibernate problems

`docs/hibernate.md` has the full table. Almost all of them have the same shape: hardware or
firmware state set once at probe, which the cold boot between image write and restore resets.
- First split with `echo test_resume > /sys/power/disk` (restore without a cold boot).
- Trust hardware counters over framework caches.
- The boot after a hibernate came up fresh and dmesg says `Hibernate image saved at EL2, this boot
  runs at EL1: not restoring it` (or the reverse): the other entry of the generation was booted.
  The image is discarded on purpose (patch 2673); see `docs/el2.md`.
- No sound after a restore, `pactl` shows only "Dummy Output" or "Connection failure: Protocol
  error": PipeWire did not take the card back. `hibernate-post` handles it; by hand, delete
  `alsa_card.*=off` from `~/.local/state/wireplumber/default-profile` and
  `systemctl --user restart pipewire pipewire-pulse wireplumber`.
- At EL2, every NVMe command times out after a restore and ext4 aborts its journal: the PCIe
  SMMU was not reprogrammed (patch 2670 missing). A restore that keeps coming back on every
  power cycle: patch 2671 missing.

## Unclocked or unpowered register access = silent reset

On this SoC a CPU access to a block whose clock, power or reference is off often stalls the NoC
and resets the SoC without an oops. Examples:
- the Wi-Fi PCIe DBI before the host is up (hibernate);
- LPASS with the ADSP stopped;
- QREF unpowered at shutdown (above).

If netconsole just stops and the PMIC shows `PS_HOLD`/`Hard Reset`, look for what was switched off
right before.
