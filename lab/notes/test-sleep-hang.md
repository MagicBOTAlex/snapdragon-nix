# Suspend (s2idle) — root cause and working configuration (2026-12-03)

## Root cause: the lid hall switch was waking the SoC
`gpio-keys` is **only** the lid switch (EV_SW / SW_LID). Its wakeup counter climbed 5 events per
~10 s window, and `/proc/interrupts` showed the lid IRQ firing during every "sleep". The machine
suspended then resumed ~10–14 s later, which looked like a hang when the servo press afterwards
powered it off.

## Fix
DT fragment `dts/aspire14-lid-nowake.dtsi`:
```
&{/gpio-keys/switch-lid} {
	/delete-property/ wakeup-source;
	/delete-property/ wakeup-event-action;
};
```
The lid still reports SW_LID to userspace; it just no longer wakes the SoC.

## Verified working
With that DTB (and no other change):
- `echo mem > /sys/power/state` → stays asleep (>40 s, ping down)
- WoWLAN magic packet to `9c:c7:d3:e9:71:2e` (`iw phy phy0 wowlan enable magic-packet`) wakes it
- journal: `PM: suspend entry (s2idle)` 07:16:07 → `Restarting tasks: Done` → `PM: suspend exit`
  07:16:22; **uptime continues** (real resume), Wi-Fi re-associated, `systemctl --failed` empty.

## Caveats (open)
- **Power button does not wake** from s2idle (pwrkey is listed as a wake source but a 0.6–2 s
  press does not resume). Needs investigation (EC → PMIC KPDPWR path during suspend).
- **RTC wake is not available**: the PMIC RTC (`rtc-pm8xxx … rtc@6100`) has no `wakealarm` and its
  DT carries `qcom,no-alarm`. Removing that property makes probe fail with
  `request_irq(215) … -EPERM` (IRQ is protected), and the RTC then disappears entirely. So
  `rtcwake` could not be used on this unit at the time (update 2026-12-06: `rtc-cntp` now provides rtc1 with an alarm); wake sources are WoWLAN (works), lid (chatters, disabled),
  USB (disabled) and possibly the EC power key (does not work yet).
- Deep-state counters (`qcom_stats/{cxsd,aosd,ddr}`) stay 0 with WoWLAN armed, because the Wi-Fi
  wake path keeps the SoC out of full collapse. Measuring the deep states needs a non-WoWLAN wake.

## Second wake source: the battmgr (2026-12-03, gen 52)

After the lid fix the machine still woke in ~14 s; `/sys/kernel/debug/wakeup_sources` showed
`qcom-battmgr-bat` with 29 events and the suspend window was 08:11:09 → 08:11:23.

`batt-no-wake.service` (in `aspire14.nix`) disables every `qcom-battmgr-*` wakeup source at boot.
Verified on gen 52 (now the default):

- entry 08:17:22 → exit 08:18:26 = **64 s asleep**, uptime continuous, WoL magic packet woke it
- `systemctl --failed` empty, `batt-no-wake` and `wowlan` both active

So sleep is stable on the default with two wake sources neutralised (lid switch, battmgr) and
WoWLAN as the only wake path. The power key still does not wake (EC/HID-mediated) and the RTC has
no alarm; both are documented above.
