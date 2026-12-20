# Power / battery / thermal test — 2026-12-02

Kernel 7.3.3, BIOS V1.11. Tested over SSH from 21:05 to 21:14 (36 samples every 15 s, starting about 2 min after boot), with the charger connected.
Nothing was written to sysfs. The raw log is on the laptop at `/tmp/powersample.log` (copied to `/tmp/powersample-2026-12-02.log`; /tmp is lost on reboot).

## Summary

| Area | Result |
|---|---|
| Battery reporting (qcom-battmgr) | ✅ works: energy, voltage, temperature, cycles, manufacturer, model, serial, manufacture date |
| AC/charger detection | ✅ works, but through `qcom-battmgr-usb` + UCSI. `qcom-battmgr-ac` stays offline (normal for USB-C-only machines) |
| Charging behaviour | ❔ **not observed**: the battery was already at 100 %, `Not charging`, power_now 0 for the whole window. Capacity cannot rise from 100 %. |
| Charge limit (thresholds) | ⚠️ `charge_control_start/end_threshold` exist (rw, root) and read `0`/`0` (not set). There is no `charge_types` or `charge_behaviour`. upower shows no `charge-threshold-supported`. **Not written; untested.** |
| USB-C PD | ✅ port0 is a PD 3.1 sink, partner supports PD, and the UCSI psy reports `usb_type=C [PD] PD_PPS`, current 3.25 A. The voltage is not reported (0), and there are no source-cap PDOs in sysfs (`pd0` has only `revision`) |
| CPU frequency scaling | ✅ scmi cpufreq with schedutil. Two policies (CPUs 0–3, 4–7), 710 MHz to 2.957 GHz. It scales up under load and back down |
| CPU idle | ✅ psci_idle: WFI + cpu-sleep-0. The cluster0/1 and system genpd domains are entered too (PSCI OS-initiated) |
| Thermal | ✅ 43 zones read sensibly. Under light load: no throttling, cooling devices stay at 0 |
| Fan | ❔ not exposed to Linux (no fan/pwm hwmon). Probably EC-controlled |
| Idle draw | ❔ **cannot be measured while plugged in at 100 %** (battery power_now is 0; the UCSI current is a fixed value, not a measurement) |
| Journal | no battmgr/ucsi/thermal/throttle errors. Only harmless pmic_glink device-link messages |

## 1. Battery and charger

`/sys/class/power_supply/qcom-battmgr-bat`:
- status `Not charging` (upower: `fully-charged`), capacity 100 %, technology Li-ion
- energy_now = energy_full = **61.79 Wh**, energy_full_design = **55.7 Wh** (full is 111 % of design. The pack or fuel gauge reports "full" above design, so upower's health figure would be over 100 %. This is cosmetic.) energy_empty 0.532 Wh
- voltage_now 13.12 → 13.15 V (slow rise over the window, which looks like rest after topping off), voltage_max_design 0 (not reported)
- power_now 0 throughout, temp 30.5–30.6 °C (did not follow the SoC heating)
- cycle_count 21; manufacturer `COSMX KT0030B003`, model `AP22ABN~~~~~~~~~~~~~` (padding `~` in the string), serial 6502, made 2025-06-09
- `charge_*` (µAh) attributes return `ENODATA` (the driver only exposes energy). There is no `current_now`, `capacity` or `health` file. upower computes the percentage from energy. A thermal zone (`qcom-battmgr-bat`, zone 35) and hwmon36 (in0, power1, temp1) exist, with no trip points
- At boot, upower history briefly recorded `discharging` at **10.9 W** (12.8 V) before the charger was detected. This is a single boot-time point, not idle.

Supplies:
- `qcom-battmgr-ac` online=0, `qcom-battmgr-wls` online=0, `qcom-battmgr-usb` **online=1**
- `ucsi-source-psy-pmic_glink.ucsi.01`: online=1, status `Charging`, charge_type Standard, `usb_type C [PD] PD_PPS`, current_now 3 250 000 µA (constant). voltage_now, voltage_max and current_max are 0
- `ucsi...ucsi.02`: offline (the other port)

Type-C (`/sys/class/typec`):
- port0: power_role `source [sink]`, data_role `host [device]`, `usb_power_delivery` mode, PD rev 3.1, orientation reverse. Partner `port0-partner` supports PD. Its `pd0` has no source/sink capability directories, so the PDO list is not exposed
- port1: no partner (orientation unknown, default power mode)
- **Negotiated wattage:** the voltage is not reported. A constant 3.25 A is the typical 20 V × 3.25 A = **65 W** contract, but this is inferred, not read. Reading PDOs would need a UCSI GET_PDOS via debugfs (`/sys/kernel/debug/usb/ucsi/pmic_glink.ucsi.0/command`). I did not try this, so as not to disturb the UCSI/pmic_glink state while other tests were running.

## 2. Charge limit support

- `charge_control_start_threshold` / `charge_control_end_threshold`: present, mode `rw-r--r--`, both read `0` (no limit configured / not supported by the firmware state). They are in the uevent.
- `charge_types`, `charge_behaviour`: **absent**.
- upower 1.91.4 does not report `charge-threshold-supported`, so desktop UIs won't offer a limit.
- Whether writing e.g. end=80 actually stops charging is **untested** (writes were not allowed). This is a candidate follow-up: set end=80 when the battery is below 80 %, then check that status goes to `Not charging` at 80 %.

## 3. Thermal / CPU

- 43 thermal zones: aoss0-2, cpu0-{0..3}-{top,btm}, cpu1-{0..3}-{top,btm}, cpuss0/1, mem, video, nsp0-3, gpuss-0..3, camera0/1, qcom-battmgr-bat, pm8550, pm8550ve-2/8/9, pmc8380-3/4/5. All step_wise. CPU zones have only a 115 °C critical trip. aoss/mem/nsp/video/camera have 90 °C, GPU and PMIC 95 °C. Cooling devices: cpufreq-cpu0 (0/10), cpufreq-cpu4 (0/11), gpu devfreq (0/8).
- Idle temps about 39–42 °C SoC, 30.5 °C battery, PMICs 36–42 °C.
- cpufreq: driver `scmi`, governor `schedutil` (available: ondemand, userspace, performance, schedutil), both policies range 710.4–2956.8 MHz in 11 steps. policy4 lists a boost frequency of 2976 MHz, and boost=0. The SCMI firmware logs a harmless `[Firmware Bug]: Failed to add opps_by_lvl at 2956800 for NCC1 - ret:-16` (twice). Idle current freqs mostly 0.7–1.9 GHz.
- cpuidle: driver psci_idle, governor menu. States WFI (lat 1) and cpu-sleep-0 (lat 500), both used heavily (cpu0 spent about 90 % of time in cpu-sleep-0). genpd: power-domain-cpu-cluster0/1 and power-domain-system all show usage and time, so cluster and system low-power states are entered.
- Idle load average 0.02–0.15, about 97 % idle.
- **Load test:** 2 busy loops pinned to CPUs 4 and 5 for 60 s. policy4 held 2956.8 MHz (AMU `cpuinfo_avg_freq` 2.954 GHz = really running at max). The hottest zone, cpu1-1-btm, went 42 → 74.9 °C, rising about 1 °C every 5 s and still climbing at 60 s. cpuss1 reached 58 °C and pm8550 50 °C. Cooling states stayed at 0, with no throttle messages. After stopping: the cores were back to about 50 °C within 5 s and to 42 °C after about 4 min, and the frequency returned to 0.7–1.9 GHz. (The sampler log shows a second warm-up at 21:08:48–21:09:33 from another agent's load. It behaved the same way.)
- Not tested: sustained all-core load or the point where LMh/firmware throttling starts. 75 °C after 60 s on 2 cores leaves plenty of headroom to 115 °C.

## 4. Idle power

- Not measurable in this state. Battery power_now is 0 because the battery is full and the system runs from the adapter. The UCSI psy has no voltage and a fixed 3.25 A current, and there is no input-power sensor.
- The only data point is the boot-time 10.9 W discharge, which is not idle.
- Possibly relevant to idle draw: the kernel cmdline has `clk_ignore_unused pd_ignore_unused` (dmesg: "clk: Not disabling unused clocks", "PM: genpd: Not disabling unused power domains"). This leaves unused clocks and power domains on and will raise idle and suspend draw. It is a reasonable bring-up setting, but worth revisiting once everything works.
- No fan control or RPM is exposed. Fan behaviour could not be observed remotely.

## 5. Journal (`journalctl -b`)

- No errors from qcom_battmgr, ucsi_glink, pmic_glink, thermal, tsens or cpufreq. `PDR: Indication received from msm/adsp/charger_pd` is fine. `UCSI features: 0x0004`.
- Harmless: `qcom_pmic_glink pmic-glink: Failed to create device link (0x180) with supplier 1-0008/3-0008/a600000.usb/a800000.usb` (fw_devlink cycles with the typec muxes, same as on other X1 laptops). `hwmon35 (nvme) tempN not attached to any thermal zone`.
- Unrelated warnings already known: panel-edp WARN (unknown panel CSW 0x1458), ath12k board data, rtl8157 fw, `qcom-apm CMD timeout`.
- No new power or thermal messages after the load test.

## Needs the user

1. **Battery drain / idle power:** unplug the charger, then let it idle (screen on at fixed brightness, and screen off) for about 30 min while logging `power_now`/`energy_now` from `qcom-battmgr-bat` (e.g. rerun `/tmp/powersample.sh`). This gives idle watts and confirms that discharge reporting is accurate.
2. **Charging:** after that drain, plug back in and watch status → `Charging`, a negative/positive `power_now`, energy_now rising, and the ucsi status. This confirms charging rate and taper.
3. **Charge limit (optional):** with the battery below 80 %, `echo 80 | sudo tee .../charge_control_end_threshold` and check that charging stops at 80 %. Then reset it to 0.
4. (Optional) Read the PD source PDOs via UCSI debugfs to confirm the 65 W contract.
