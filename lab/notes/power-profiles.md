# Power profiles (power-saver / balanced / performance)

_2026-12-02. Branch `feat/power-profiles`, build-verified, **not deployed**. Module: `power-profiles.nix`._

## Goal

KDE's battery applet (and `powerprofilesctl`) should switch between three profiles that actually change something.
Today power-profiles-daemon 0.30 runs on this laptop with no driver for it: no `platform_profile`, no
intel/amd pstate, and scmi-cpufreq has no EPP. It falls back to "placeholder", which offers only power-saver and
balanced and changes nothing.

## Facts checked on the laptop (read-only, kernel 7.3.3)

- cpufreq: `policy0` = CPUs 0-3, `policy4` = CPUs 4-7, driver `scmi`, governor `schedutil`, `rate_limit_us` 45.
  OPPs on both: 710400 806400 998400 1190400 1440000 1670400 1920000 2188800 2380800 2611200 2956800 kHz.
  `policy4/scaling_boost_frequencies` = 2976000, `policy0` has none. Global `cpufreq/boost` = 0, per-policy `boost` = 0.
- No `energy_performance_preference` or `energy_performance_available_preferences` (not a CPPC/pstate driver).
- GPU devfreq `3d00000.gpu`: `simple_ondemand`, 280/380/550/666/720/825/940/1014/1107 MHz, `max_freq` 1107 MHz.
- No `/sys/firmware/acpi/platform_profile`, no `/sys/class/platform-profile`.
- `power-profiles-daemon.service` is installed (Plasma enables it by default) but inactive; `powerprofilesctl` is on
  PATH; TuneD is not installed. `upower` is running. The battery is `qcom-battmgr-bat` (has `power_now`).
- Kernel (`drivers/cpufreq/cpufreq.c`): boost has its own freq QoS request (`policy->boost_freq_req`), separate from
  the `scaling_max_freq` request. Toggling boost therefore never undoes a `scaling_max_freq` cap, and the order in which
  the two are written doesn't matter.

## Options considered

| Option | Verdict |
|---|---|
| (a) power-profiles-daemon + a `platform_profile` from our EC driver | **No.** The EC fan profiles (reg 0x97, HID fan table) don't change fan RPM (`test-*`), so the profile would be fake. ppd has no generic cpufreq driver and can't run custom actions. |
| (b) **TuneD + `tuned-ppd`** | **Chosen.** nixpkgs has `services.tuned` with `ppdSupport` (on by default). `tuned-ppd` owns `net.hadess.PowerProfiles` and `org.freedesktop.UPower.PowerProfiles`, the D-Bus names PowerDevil and `powerprofilesctl` use. It maps each PPD profile to a TuneD profile, with a separate map on battery (via upower). TuneD profiles can write any sysfs file (globs allowed) and restore the old values when a profile is unapplied. The module disables power-profiles-daemon itself (plain `false` beats Plasma's `mkDefault true`). |
| (c) A custom D-Bus service implementing `net.hadess.PowerProfiles` | Overkill: it duplicates (b) and needs its own polkit policy and battery detection. |

Implementation details:
- Only TuneD's `sysfs` plug-in is used. The `cpu` plug-in opens `/dev/cpu_dma_latency` and, by default, holds a PM QoS
  latency request (dynamic `latency_low`/`latency_high`). That could keep cores out of C4/CL4, which is where idle power
  comes from. The governor stays `schedutil` in every profile.
- Every profile writes every knob, so the result doesn't depend on which profile was active before. TuneD also
  restores the original values when it unapplies a profile (profile switch, `systemctl stop tuned`).
- `dynamic_tuning` stays off (the default), so the daemon does nothing periodic.
- `powerprofilesctl` is installed as a one-line wrapper around ppd's CLI, so ppd's D-Bus and polkit files are not
  pulled in (they would duplicate tuned's).

## Profiles

PPD profile → TuneD profile (`/etc/tuned/ppd.conf`):

| PPD profile | AC | Battery | CPU max (both clusters) | Boost | GPU max | schedutil `rate_limit_us` |
|---|---|---|---|---|---|---|
| power-saver | `aspire-powersave` | same | 2188.8 MHz (Windows BetterBattery `MaxPerformance` 74 %) | off | 666 MHz | 2000 |
| balanced (default) | `aspire-balanced` | `aspire-balanced-battery` | AC: 2956.8 MHz (kernel default, unchanged) · battery: 2611.2 MHz (drops the top, least efficient OPP) | off | 1107 MHz | 45 |
| performance | `aspire-performance` | same | cluster 0: 2956.8 MHz · cluster 1: 2976 MHz (boost OPP) | **on** | 1107 MHz | 45 |

The sysfs writes are `/sys/devices/system/cpu/cpufreq/boost`, `.../policy{0,4}/scaling_max_freq`,
`.../policy*/schedutil/rate_limit_us` and `/sys/class/devfreq/3d00000.gpu/max_freq`.

Why these values:
- **power-saver** mirrors Windows "Best power efficiency": 74 % max, boost off. Per the energy model (cpu0: 23 mW at
  710 MHz up to 227 mW per core at 2957 MHz), the top OPPs cost much more power than the frequency they add. Capping at
  2.19 GHz gives up about 26 % peak single-thread speed for roughly half the per-core power at full load [I]. The GPU
  cap (666 MHz) still covers Plasma compositing; games and video decode at high resolution may suffer. A 2 ms schedutil
  rate limit stops the frequency from rising on very short bursts.
- **balanced on AC** is exactly what the laptop runs today, so the default changes nothing.
- **balanced on battery** removes only the 2.61 → 2.96 GHz step (+13 % frequency for the steepest power increase).
  This is a mild stand-in for Windows Balanced DC, which caps background/eco QoS work at 1200 MHz.
- **performance** turns on boost, which Windows also does on AC. Only cluster 1 has a boost OPP (2976 MHz, +0.65 %),
  so the gain is small. That is the only difference from balanced-on-AC, because the defaults already allow the full
  range. It is safe: the fan works (acer-aspire-ai-ec driver), the DT has the 84 °C passive trip, and the EM even rates
  2976 MHz as cheaper than 2956.8 MHz.
- Not done:
  - EPP: not present on scmi-cpufreq.
  - `performance` governor: it would pin 2.96 GHz and raise idle power and heat for no real gain.
  - Frequency floors (Windows AC `MinPerformance` 48 %): these cost idle power.
  - uclamp on background slices: Plasma apps don't run in `background.slice`, so the cap would hit almost nothing.
    `cpu.uclamp.max` also only works where the cpu controller is enabled. Revisit if KDE starts putting apps into
    systemd slices by role.

KDE: System Settings → Power Management can also switch the profile automatically on AC/battery/low battery
("Switch to power profile"). With tuned-ppd, battery-dependent behaviour already happens inside the balanced profile.

## Expected effect [I]

- Idle (screen on, about 6.7 W today): little change in any profile. Idle power is set by C4/CL4 residency, the panel
  and the always-on rails, not by the frequency cap. Expect at most a few tens of mW from power-saver.
- Light/bursty load (browsing, typing): power-saver saves the most here, through the lower cap, the slower ramp and the
  GPU cap. Perhaps 0.3–1 W [I].
- All-core load (about 21.5 W today at 2.957 GHz): power-saver should land around 10–13 W, balanced-battery around
  15–17 W, and performance the same as now [I]. Measure it; these are estimates.

## Test plan (after deploying; user present)

1. Services: `systemctl status tuned tuned-ppd` (both active); `systemctl status power-profiles-daemon` (not found or
   inactive). Run `journalctl -u tuned -b | grep -i -E 'error|warn'`. Expected: no errors for the sysfs writes
   (warnings about unused stock plug-ins are fine).
2. CLI: `powerprofilesctl list` should show all three profiles, with no "placeholder" driver line. Then `tuned-adm active`.
3. For each `p` in `power-saver balanced performance`, run `powerprofilesctl set $p` and check:
   ```sh
   cat /sys/devices/system/cpu/cpufreq/boost /sys/devices/system/cpu/cpufreq/policy{0,4}/scaling_max_freq \
       /sys/devices/system/cpu/cpufreq/policy{0,4}/schedutil/rate_limit_us /sys/class/devfreq/3d00000.gpu/max_freq
   tuned-adm active
   ```
   Expected per the table. For performance, `policy4/scaling_max_freq` shows 2976000.
4. Switch the same way from the KDE battery applet slider, and check that the applet shows the profile set from the CLI.
5. Battery map: on balanced, unplug AC. `tuned-adm active` should change to `aspire-balanced-battery` and
   `scaling_max_freq` to 2611200. Plug AC back in: `aspire-balanced`, 2956800.
6. Power: on battery, with the screen at a fixed brightness and Wi-Fi idle, sample
   `/sys/class/power_supply/qcom-battmgr-bat/power_now` (µW) once a second for 60 s per profile:
   - idle: `for i in $(seq 60); do cat /sys/class/power_supply/qcom-battmgr-bat/power_now; sleep 1; done | awk '{s+=$1} END {print s/NR/1e6 " W"}'`
   - load: the same loop while `stress-ng --cpu 8 --timeout 70s` runs (or a `nix build` of something small). Also note
     `scaling_cur_freq` and the cpuss temperatures.
   Record W per profile. Expected: power-saver < balanced-battery < performance under load; idle about the same.
7. Performance: `cat /sys/devices/system/cpu/cpu4/cpufreq/scaling_cur_freq` under a single-thread load pinned to
   cluster 1 (`taskset -c 4 stress-ng --cpu 1`). Expect 2976000 at times, and the temperature to stay below the 84 °C
   passive trip with the fan running.
8. Rollback: `systemctl stop tuned` should restore boost 0, max 2956800, rate_limit 45 and GPU 1107 MHz.
   `systemctl start tuned` (tuned-ppd re-applies the remembered profile).

Rollback for the whole feature: remove `./power-profiles.nix` from `aspire14.nix` imports; Plasma's default
power-profiles-daemon then comes back.
