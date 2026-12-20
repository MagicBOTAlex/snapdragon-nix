# T7 — PCIe ASPM / D3hot / L1.2 idle policy

_2026-12-03, gen 21 (`9k6wvf0dw5jygr6ihwk425y4g0d6k8gq`, kernel 7.3.3-jg-5), read-only
inventory + two reversible runtime policy A/Bs. No reboot, no variant, no config written. The
only state changes were the ASPM policy knob and the `link/l1_2_aspm` bits; both were restored
and re-verified. On the laptop only `/tmp/t7-*.txt` + `/tmp/t7-pcie-idle-ab.sh` were created,
plus a store-only `nvme-cli` copy used to read APST._

Legend: **[V]** verified on the laptop · **[I]** inferred · **[B]** blocked.

## TL;DR

**PCIe idle power is already at the deepest state this hardware can reach. No policy change,
no cmdline variant, no reboot is justified.**

| Lever | Expected effect here | Why |
|---|---|---|
| `pcie_aspm.policy=powersupersave` | **exactly 0** | The resulting registers are identical to the current default (measured, §3). The only state supersave would add is ASPM L1.1 on the NVMe link, and the SN5000S does **not advertise** ASPM L1.1 (`L1SubCap … ASPM_L1.1-`), so the kernel does not even expose `link/l1_1_aspm` for that link. |
| `pcie_port_pm=force` (root port D3hot) | **0** | Needs the endpoints in D3hot first. `nvme-pci.c` has **no** `pm_runtime` calls at all and `ath12k` has only system-PM ops; both endpoints are `power/control=on` + `runtime_enabled=forbidden`. Nothing can put them in D3hot. |
| NVMe D3hot / APST | **already optimal** | APST is enabled: 100 ms → PS3 (0.02 W), 2000 ms → PS4 (0.005 W). Steady-state idle is 5 mW. `default_ps_max_latency_us=100000` only excludes PS5 (0.003 W, 176 ms entry). |
| Wi-Fi L1.2 | **already on** | L1 + L1.1 + L1.2 + PCI-PM L1.1/L1.2 enabled and programmed on both ends. |
| Idle `power_now` A/B | **[B]** | Battery full on USB-C PD, `power_now=0` by design; the charger cannot be unplugged from the dev host (no HA credentials). Script ready: `tools/t7-pcie-idle-ab.sh`. |

This is the plan's allowed bounded verdict: **“policy already optimal / not supported”**, with
the register-level proof below.

## 1. Inventory [V]

Only **two PCIe links exist on this board**: Wi-Fi (`pcie4`, `1c08000`) and NVMe (`pcie6a`,
`1bf8000`). `pcie5` (`1bd0000`) and `pcie6b` (`1c00000`) are `status = "disabled"` in the live
DT; there is no USB4/PCIe tunnelling device in Linux (`ps883x` rejects USB4, see
). So “USB4/PCIe bridges” from the task text = the two root ports.

(`lspci` sees 4 functions total: 2 root ports + 2 endpoints. The `6c00000`/`7c00000` addresses
in the plan do not exist on this DTB; the live nodes are the ones above.)

| Device | Link | ASPM cap (both ends) | `LnkCtl` now | L1SS cap | `L1SubCtl1` now | Runtime PM | Driver |
|---|---|---|---|---|---|---|---|
| `0004:00:00.0` RP (`pcie@1c08000`) | Gen3 x2 8 GT/s | L1 (<8 µs); ClockPM- | L1 enabled | PCI-PM 1.2/1.1 + ASPM 1.2/1.1; CM 70 µs; T_PWON 0 | PCI-PM 1.2+ 1.1+ ASPM 1.2+ 1.1+ · T_CM 70 µs · LTR₁.₂ 76 800 ns | auto / active / enabled | `pcieport` |
| `0004:01:00.0` WCN7850 | Gen3 x2 8 GT/s | L0s+L1 (L0s <1 µs, L1 <64 µs); ClockPM- | L1 enabled | same; CM 70 µs | PCI-PM 1.2+ 1.1+ ASPM 1.2+ 1.1+ · T_CM 0 · LTR₁.₂ 76 800 ns | **on / active / forbidden** | `ath12k_wifi7_pci` |
| `0006:00:00.0` RP (`pcie@1bf8000`) | Gen4 x4 16 GT/s | L1 (<64 µs); ClockPM- | L1 enabled | PCI-PM 1.2/1.1 + ASPM 1.2/1.1; CM 70 µs; T_PWON 0 | PCI-PM 1.2+ 1.1+ ASPM 1.2+ **1.1-** · T_CM 70 µs · LTR₁.₂ 86 016 ns | auto / active / enabled | `pcieport` |
| `0006:01:00.0` SN5000S | Gen4 x4 16 GT/s | L1 (<8 µs); ClockPM- | L1 enabled | PCI-PM 1.2+ 1.1+ ASPM 1.2+ **1.1-**; CM 32 µs; T_PWON 10 µs | PCI-PM 1.2+ 1.1+ ASPM 1.2+ **1.1-** · LTR₁.₂ 86 016 ns | **on / active / forbidden** | `nvme` |

Per-link kernel knobs (this tree exposes them at `<endpoint>/link/`):

| Endpoint | `l0s_aspm` | `l1_aspm` | `l1_1_aspm` | `l1_2_aspm` | `l1_1_pcipm` | `l1_2_pcipm` | `clkpm` |
|---|---|---|---|---|---|---|---|
| `0004:01:00.0` | absent (RP has no L0s) | 1 | 1 | 1 | 1 | 1 | absent |
| `0006:01:00.0` | absent (RP has no L0s) | 1 | **absent** | 1 | 1 | 1 | absent |

“Absent” = the state is not in `link->aspm_capable`, so no policy can enable it.

NVMe power states (`nvme id-ctrl`) and APST (`get-feature -f 0x0c`):

```
ps 0 : mp:5.60W  operational
ps 3 : mp:0.0200W non-operational enlat:2000us exlat:3000us
ps 4 : mp:0.0050W non-operational enlat:4000us exlat:12000us
ps 5 : mp:0.0030W non-operational enlat:176000us exlat:25000us
APSTE: Enabled — entry 100 ms → PS3, entry 2000 ms → PS4
```

`default_ps_max_latency_us = 100000` (100 ms) is why PS5 (176 ms entry) is not used. The SSD is
in PS4 (5 mW) whenever the link is idle; the remaining consumer is the link PHY, which is
already in L1.2.

## 2. dmesg, ASPM policy and boot state [V]

```
qcom-pcie 1bf8000.pcie: PCIe Gen.4 x4 link up
pci 0006:01:00.0: ASPM: default states L1
pcieport 0006:00:00.0: PME: Signaling with IRQ 164
qcom-pcie 1c08000.pcie: PCIe Gen.3 x2 link up
pci 0004:01:00.0: ASPM: default states L1
```

`/sys/module/pcie_aspm/parameters/policy` = `[default] performance powersave powersupersave`
(kernel built with `CONFIG_PCIEASPM_DEFAULT`; there is no `/sys/kernel/debug/pcie/`, i.e.
`CONFIG_PCIEASPM_DEBUG` is off → **actual L1.2 residency is not observable on this kernel**).

`policy=default` returns `link->aspm_default`, i.e. the state the firmware set. Firmware/BIOS
sets L1 **and** L1.2 here (`L1SubCtl1` bits were already set at boot), so the default policy is
already the firmware's deepest state.

## 3. The two A/Bs (runtime, reversible, no reboot) [V]

`echo <policy> > /sys/module/pcie_aspm/parameters/policy` runs the *same* code path as
`pcie_aspm.policy=` (`pcie_config_aspm_path()` on every link), so this is a valid substitute
for a cmdline variant.

**A → B → A, all four functions, `lspci -vv` `LnkCtl`/`L1SubCtl1`:**

| policy | `0004:00` RP | `0004:01` WCN7850 | `0006:00` RP | `0006:01` NVMe | `link/l1_2_aspm` |
|---|---|---|---|---|---|
| `default` (current) | ASPM L1, SS all + | ASPM L1, SS all + | ASPM L1, 1.1- | ASPM L1, 1.1- | 1 / 1 |
| `powersupersave` | **identical** | **identical** | **identical** | **identical** | 1 / 1 |
| `powersave` (control) | ASPM L1, **SS all -** | ASPM L1, **SS all -** | ASPM L1, **SS all -** | ASPM L1, **SS all -** | **0 / 0** |

The `powersave` row proves the knob works and reaches both links; the `powersupersave` row is
byte-identical to `default`. **There is no state left to enable** — supersave's
`PCIE_LINK_STATE_ASPM_ALL` is masked by `aspm_capable`, which lacks L0s (root ports advertise
L1 only), L1.1 (SN5000S advertises `ASPM_L1.1-`), and CLKPM (all four functions are `ClockPM-`).

**I/O check during the same runs** (contaminated by other agents, so only a sanity check):

| | default | powersupersave |
|---|---|---|
| NVMe `dd` 1 GiB O_DIRECT | 1.7 / 1.7 GB/s | 1.6 / 1.5 GB/s |
| Wi-Fi ping 20× to `192.168.50.58` via `wlP4p1s0` | 0 % loss, avg 4.8 ms | 0 % loss, avg 3.7 ms |

No regression, but the spread is noise (other agents were running); this does not replace the
5-minute measurement in §5.

**Final state:** policy back to `[default]`, `L1SubCtl1` re-verified with L1.2 on both links.

## 4. Is L1.2 advertised, and does the DT describe what the controller needs? [V]/[I]

- **Advertised:** yes, on all four functions (`L1SubCap … L1_PM_Substates+`), and enabled.
  `t-power-on-us` is **not** in the DT, so the qcom glue takes the driver default (0) and the
  PCI core programs the *larger* endpoint value (`T_PwrOn=10 µs`, SN5000S) — see
  `aspm_calc_l12_info()`. Nothing is missing in the DT for L1.2.
- **No DT mask:** the live DT has none of the kernel's ASPM override properties
  (`aspm-no-l0s`, `aspm-no-l1`, `aspm-no-l1ss`), so no state is suppressed by devicetree. On DT
  platforms the kernel additionally forces L0s/L1 into `aspm_default` (`pcie_aspm_override_default_link_state()`),
  which is what produces the boot line `ASPM: default states L1`; the L1SS bits themselves come
  from firmware and were already set.
- **Controller side:** `drivers/pci/controller/dwc/pcie-qcom.c` (2.7.0, `qcom,pcie-x1e80100`)
  does it unconditionally at init:

  ```c
  /* Enable L1 and L1SS */
  val = readl(pcie->parf + PARF_PM_CTRL);
  val &= ~REQ_NOT_ENTR_L1;
  writel(val, pcie->parf + PARF_PM_CTRL);
  pci->l1ss_support = true;
  ```
  so no extra DT clock/property vote is required for L1.2. The driver already keeps `aux`,
  `cfg`, `bus_master`, `bus_slave`, `slave_q2a`, `noc_aggr`, `cnoc_sf_axi` on while the link is
  up; L1.2 gating happens inside the PHY/controller, not via a Linux clock vote.
- **Known caveat (suspend only):** the same driver sets
  `pp->bridge->broken_l1ss_resume = true`: after a *system* suspend the PHY/refclk may be off,
  so an L1.2 exit can produce Link Down. That is why the core treats endpoint context as lost
  across suspend (`pci_suspend_retains_context()` returns false). It does not affect runtime
  idle and must be kept in mind for the suspend/hibernate tasks (T6), not changed here.
- **Do not force L1.2:** nothing to force — it is already enabled and the firmware agrees.

## 5. Idle power: [B] blocked, with the exact protocol

`power_now` is **0** because the pack is at 100 % on USB-C PD (`STATUS=Not charging`,
`ucsi…01 current_now=3.25 A` is a fixed contract value, not a measurement). There is no other
power sensor: `hwmon36 power1_input` is the same battery value; the EC hwmon exposes only
fan/temperature. The charger is on a smart plug but there are no HA credentials on the dev host,
so unplugging needs the coordinator.

The meaningful A/B is not “default vs supersave” (proven identical, §3) but **L1.2 on vs off**,
which *is* controllable at runtime through `<endpoint>/link/l1_2_aspm`:

```
tools/t7-pcie-idle-ab.sh      # run on the laptop as root, charger unplugged
DUR=300 OUT=/tmp/t7-ab.txt tools/t7-pcie-idle-ab.sh
```

Phases: A = as-is (L1.2 on) 300 s → B = L1.2 off on both links 300 s → C = `powersupersave`
300 s (sanity: must equal A) → restore. It samples `power_now` at 1 Hz and prints mean/min/max,
plus `energy_now` delta, and aborts if `power_now` stays 0.

Smoke-tested here (DUR=5, on AC) — it aborts exactly as intended and restores:

```
-- policy: [default] performance powersave powersupersave
-- backlight=1256   dp=  hdmi=
-- loadavg=0.07 1.30 1.07
== A_default: sampling 5s
!! A_default: power_now=0 (on AC / full / no gauge) — measurement INVALID, aborting
restored: policy=[default] performance powersave powersupersave   l1_2_aspm=1 1
```

The final check was taken at `loadavg 0.07` with no other agent active; the earlier A/B in §3
ran while task T4's 60 s stress test was finishing and another agent had a DP monitor attached,
so those I/O numbers are indicative only. The register comparisons are unaffected by load.

Expected result from the register evidence: **B − A ≈ 0** if L1.2 is entered and its saving is
below the gauge's step (unknown until the first run; the script prints raw min/max so the step
is visible), or a small positive delta (tens of mW) if L1.2 was not being entered. Either way
the conclusion for *policy* does not change; only the size of the L1.2 benefit becomes known.

## 6. Verdict

| Item | Verdict |
|---|---|
| ASPM policy change (`powersupersave`) | **PASS (bounded negative)** — register-identical to the current default; no variant built. |
| `pcie_port_pm=force` | **PASS (bounded negative)** — no endpoint runtime PM exists, so root-port D3hot is unreachable. |
| NVMe idle | **PASS** — APST PS4 (5 mW) after 2 s, ASPM L1.2. |
| Wi-Fi idle | **PASS** — L1 + L1.1 + L1.2 enabled, no runtime PM in ath12k. |
| Measured idle-power delta | **[B]** — needs the charger unplugged; script ready. |
| Actual L1.2 residency | **[B]** — `CONFIG_PCIEASPM_DEBUG` off, no debugfs counters. |

### Acceptance criteria (if the A/B is run later)

1. Charge on battery, no other agent active, screen state identical in all phases, `loadavg < 1`.
2. `power_now` non-zero in every phase (else the result is invalid).
3. PASS if `|mean(B) − mean(A)| < 0.05 W` → policy confirmed irrelevant (expected), keep `default`.
   If `mean(B) − mean(A) ≥ 0.05 W` → L1.2 saves that much; still do **not** change the policy
   (it is already on by default), just record the number in `FEATURES.md`.
4. No I/O regression in any phase: `dd` ≥ 1.5 GB/s, Wi-Fi 0 % loss, NVMe APST still enabled.
5. Restore `link/l1_2_aspm=1` and `policy=default`; re-verify with `lspci -vv`.

## 7. Artifacts

- `/tmp/opencode/t7/lspci-vv.txt` — full `lspci -vv` of all four functions.
- `/tmp/opencode/t7/live.dts` — live DTB dumped with dtc (pcie nodes, OPP tables, status).
- `/tmp/opencode/t7/io.sh`, `/tmp/opencode/t7/phase.sh` — the A/B snippets used here.
- `tools/t7-pcie-idle-ab.sh` — the battery A/B to run after unplugging.
- nvme-cli 2.16 was copied to the laptop store for the APST read (no config change).
