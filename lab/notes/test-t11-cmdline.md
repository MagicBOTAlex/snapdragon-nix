# T11 — drop `pd_ignore_unused` / `clk_ignore_unused` from the cmdline

_2026-12-03. Host-side work only: flake + three one-shot variants built, no laptop
mutation, no reboot, default entry untouched. [V] verified here, [I] inferred._

Plan: `plan.md` §11 T11. Owned files: `flake.nix` (three new
`nixosConfigurations`). Test note: this file.

## 1. Where the two flags come from

They are **not** in our repo's modules. `aspire14.nix` does not set them; they come from
the imported upstream module `x1p42100-nixos.modules.nixos.x1p`
(flake input `x1p42100-nixos`, file `modules/x1p42100.nix`). The local reference copy is
`ref/tokor0/modules/x1p42100.nix:212-216`:

```nix
kernelParams = [
  "pd_ignore_unused"
  "clk_ignore_unused"
  "cma=128MB"
];
```

So the only ways to remove them are (a) override the whole `boot.kernelParams` list, or
(b) filter the merged list from outside the extended config. The variants use (b): the
list is read from the **base** system (`mkSystemWith aspire-dtb kernelDisplayPm`, i.e.
gen 21) and filtered before being forced into the extended system, so no cmdline is
hard-coded and nothing else in the list can drift.

## 2. Variants (one-shot only, default unchanged)

Added to `flake.nix` (not committed yet):

```nix
      # T11: built from the deployed default (gen 21 = aspire14-trim) with only
      # boot.kernelParams changed. gen 21 predates patch 2622, hence
      # kernelDisplayPm (= crossKernelTrim without it, same filter T5 uses).
      baseTrim = mkSystemWith self.packages.${system}.aspire-dtb kernelDisplayPm;
      dropKernelParams = drop: nixpkgs.lib.filter
        (p: !builtins.elem p drop)
        baseTrim.config.boot.kernelParams;
      mkPowerVariant = drop: baseTrim.extendModules {
        modules = [
          el2Module
          { boot.kernelParams = nixpkgs.lib.mkForce (dropKernelParams drop); }
        ];
      };
...
      nixosConfigurations.aspire14-power-a =
        mkPowerVariant [ "pd_ignore_unused" "clk_ignore_unused" ];
      nixosConfigurations.aspire14-power-b = mkPowerVariant [ "pd_ignore_unused" ];
      nixosConfigurations.aspire14-power-c = mkPowerVariant [ "clk_ignore_unused" ];
```

| variant | flags dropped | cmdline (`/kernel-params`) | toplevel |
|---|---|---|---|
| **a** | both | `cma=128MB mem_sleep_default=s2idle panic=10 root=fstab loglevel=4 lsm=landlock,yama,bpf` | `/nix/store/khq9yvz0aascyk39x6wq2i9pwifi6sad-nixos-system-botsnap-26.11.20260920.44a9189` |
| **b** | `pd_ignore_unused` | `clk_ignore_unused cma=…` (rest identical) | `/nix/store/pdgf0gh19fz57p0jzkx52fvz3mq55dvf-nixos-system-botsnap-26.11.20260920.44a9189` |
| **c** | `clk_ignore_unused` | `pd_ignore_unused cma=…` (rest identical) | `/nix/store/lv6ninipzfrihrshjx6f3g92say58h99-nixos-system-botsnap-26.11.20260920.44a9189` |
| gen 21 (control) | none | `pd_ignore_unused clk_ignore_unused cma=…` | `/nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-nixos-system-botsnap-26.11.20260920.44a9189` |

Built with:

```sh
for v in a b c; do
  nix build --impure --option extra-platforms aarch64-linux -o result-power-$v \
    .#nixosConfigurations.aspire14-power-$v.config.system.build.toplevel
done
```

Identity checks (so the power delta is attributable to the cmdline alone):

- kernel `Image`, modules and initrd are **byte-identical to gen 21** in all three:
  `kernel = /nix/store/brhq6z2v6zdhcsljrm31li2cz8rachdf-linux-aarch64-unknown-linux-gnu-7.3.3/Image`,
  `modules = /nix/store/a9a2abzn6m4yaqay1kv3sfqrf8p84vg1-…-modules`,
  `initrd = /nix/store/x0dfm938wz74zckrqxfdvq6nhmv3cj79-…-initrd`.
  This is why `kernelDisplayPm` is used: the current tree's `aspire14-trim` would carry
  patch 2622 (T1) and build a different kernel (`8drfaiq…`); gen 21 does not have it.
- DTB is the same `dtbs-filtered` (`/nix/store/r5j9gk84p5f2f8fws3lpn0hx7c5p0grk-dtbs-filtered`)
  that gen 21 uses (verified via both toplevels' store references).
- `nix store diff-closures gen21 power-a`: only `npu-profile 0.1` and
  `unit-npu-load.service` appear — the T8 poller that landed in the tree after gen 21.
  It is **not** part of gen 21 and polls the CDSP at 1 Hz, so the measurement protocol
  stops it (`systemctl stop npu-load`) before sampling. Everything else is identical.
- The three variants differ from each other only in which strings were filtered.

## 3. What the kernel does with the flags (read in this tree)

`linux-src` = `/nix/store/5ipgai09n7shy6zl8lh14ljiiyrja3hi-source` (7.3.3).

- `clk_ignore_unused` (`drivers/clk/clk.c:1609-1671`)
  - Set, the unused-clock sweep is a no-op (`clk: Not disabling unused clocks`).
  - Unset, `clk_disable_unused()` runs at `late_initcall_sync` for **orphan** clocks
    (no owning device), and each clock provider issues `clk_sync_state()` when its
    consumers have all bound; that per-device pass only touches that provider's clocks
    (`clk_core_skip_unused`, `clk.c:1515-1531`). Clocks with `CLK_IGNORE_UNUSED` /
    `CLK_IS_CRITICAL` and clocks with `enable_count > 0` are kept.
  - Consequence on this tree: gcc/dispcc/gpucc/camcc/videocc clocks are all
    **device-associated**, so the global `late_initcall` pass does not touch them;
    they are swept at the controller's `sync_state`, i.e. after their DT consumers
    (msm, iris, camss, pcie, usb, gpu) have probed. That is much later and much safer
    than the old "disable everything at late_initcall" behaviour.
- `pd_ignore_unused` (`drivers/pmdomain/core.c:1356-1387`)
  - Set, `genpd_power_off_unused()` returns immediately (`genpd: Not disabling unused
    power domains`).
  - Unset, it queues `genpd_power_off()` for every domain at `late_initcall_sync`.
    Domains that were **on at `pm_genpd_init`** get `stay_on = true` (core.c:2376-2412)
    and are skipped until `of_genpd_sync_state()` clears it (core.c:3679-3704,
    3711-3735). That sync_state path is **not** gated by `pd_ignore_unused`.
  - Consequence: for gdsc providers (onecell + device → `dev_add_sync_state`) the
    flag's marginal effect is small; domains whose provider `sync_state` never runs
    (a consumer that never probes) stay on either way. Domains initialized
    `is_off=true` (all rpmhpd domains, `rpmhpd.c:1176`) are already "off" in genpd.

Both options are `__setup()` handlers, so they are parsed before any initcall.

## 4. Risk analysis (DT evidence from the deployed DTB)

DTB examined: `dtbs-filtered/qcom/x1p42100-acer-aspire-14-ai.dtb` (the one both gen 21
and the variants install), dumped with `dtc`. Consumers of each power-domain
provider were extracted from `power-domains` phandles.

**Enabled consumers** (GDSC stays on because a live device references it):

| block | DT consumer → domain |
|---|---|
| NVMe (`0006:00`, root fs) | `pcie@1bf8000` → `GCC_PCIE_6A_GDSC`; `phy@1bfc000` → `GCC_PCIE_6_PHY_GDSC` |
| Wi-Fi (`0004:00`, WCN7850) | `pcie@1c08000` → `GCC_PCIE_4_GDSC`; `phy@1c0e000` → `GCC_PCIE_4_PHY_GDSC` |
| USB | `usb@a200000`→`GCC_USB20_PRIM_GDSC`, `a400000`→`USB30_MP`, `a600000`→`USB30_PRIM`, `a800000`→`USB30_SEC`; `phy@88e3000`→`USB3_MP_SS0_PHY`, `phy@88e5000`→`USB3_MP_SS1_PHY`; `phy@fd5000`/`fda000`/`fdf000`→`USB_0/1/2_PHY` |
| eDP/DPU | `display-subsystem@ae00000` → `dispcc MDSS_GDSC`; DP controllers vote `RPMHPD_MMCX` |
| GPU | `gmu@3d6a000` → `gpucc GPU_CX_GDSC` + `GPU_GX_GDSC`; `iommu@3da0000` → `GPU_CX_GDSC` |
| Iris | `video-codec@aa00000` → `VIDEO_CC_MVS0C_GDSC` + `MVS0_GDSC` (+ MXC/MMCX) |
| Camera | `cci@ac16000`, `isp@acb7000`, `csiphy@acec000` → `CAM_CC_TITAN_TOP_GDSC` / `IFE_0_GDSC` |
| DSPs | ADSP → `RPMHPD_LCX/LMX`; CDSP → `RPMHPD_CX/MXC/NSP` |
| PMICs | no GDSC; SPMI/regulators only (unaffected by either flag) |

**Unreferenced GDSCs — exactly what an unset `pd_ignore_unused` turns off** (all belong
to DT nodes that are `status = "disabled"` or to unused sub-blocks, so nothing enabled
loses power): `gcc` PCIe 0/1/2 tunnel, PCIe 3, PCIe 3 PHY, PCIe 5 + PHY, PCIe 6B, UFS
MEM PHY, UFS PHY, USB30_TERT, USB4_0/1/2; `dispcc MDSS_INT2`; `camcc BPS/IFE_1/IPE_0/
SFE_0`; `videocc MVS1C/MVS1`. Every enabled block in the table above **has** a DT
consumer, so the expected `pd` effect is: those dead-block GDSCs go off, nothing else.

**Predicted failure modes, worst first**

| what may break | which flag | expected symptom | recovery |
|---|---|---|---|
| NVMe / root fs | clk (PHY pipe clocks gated before `phy-qcom-qmp-pcie` votes), pd (6_PHY GDSC if the PHY ever detaches) | `nvme0n1` missing → root mount fails → panic after `panic=10`; or I/O timeouts + read-only root | kernel panic/reboot is automatic; watchdog; one-shot is consumed → back to gen 21 |
| eDP / DPU | clk (dispcc gated before `msm` binds), pd (`MDSS_GDSC`) | black screen; KMS errors `*ERROR*` / `Timed out`; SSH may still work | if SSH works: collect dmesg, do not power off |
| USB (incl. the `.84` USB-Ethernet SSH link) | clk/pd on the PHY GDSCs | a port stops enumerating, `enu2` gone, `phy ... -ETIMEDOUT` | reach the laptop over Wi-Fi `192.168.50.218` |
| GPU / zap | clk (gpucc), pd (GPU_CX/GX) | `msm … failed to load zap shader` / `-EINVAL`, no `/dev/dri/renderD128`; desktop falls back to llvmpipe | functional, not fatal |
| Wi-Fi | clk/pd on PCIe4 | ath12k probe fails/timeouts, `wlP4p1s0` missing | USB Ethernet still up |
| Iris / camera | clk (videocc/camcc) | `/dev/video0/1` or `cam -l` missing, probe deferral | T4 checks 4a/5a fail |
| audio (ADSP) | clk (LPASS clocks) | no card / no sink, `qcom-apm CMD timeout` | T4 check 3a fails |
| NPU (CDSP) | clk (xo is critical; no gcc gate) | `fastrpc-healthcheck` fails, no `/dev/fastrpc-cdsp` | T4 7a fails |

Because genpd `sync_state` already powers off unused GDSCs once consumers bind, **`pd`
is expected to be near-no-op on this kernel**; `clk` is the flag with real risk (and
possibly the only measurable win). A boot hang is possible on `clk` if a bootloader-on
clock that no driver claims is gated before the display/NVMe is up.

## 5. Post-boot checklist (identical for a/b/c, run over SSH)

Set `V=a|b|c` and save outputs under `/tmp/t11-$V/` (lost on reboot; copy off before
rebooting again).

```sh
V=a   # b, c
mkdir -p /tmp/t11-$V
exec > >(tee /tmp/t11-$V/check.log) 2>&1

# 0. identity
cat /proc/cmdline | tr ' ' '\n' | grep -E 'ignore_unused' || echo "no ignore_unused flags"
uname -r
systemctl --failed --no-legend
cat /sys/kernel/debug/devices_deferred          # expect empty
dmesg --level=err,warn | grep -iE 'gdsc|genpd|clk|power.?domain|defer|timed out|failed to (enable|get|attach|probe)'

# 1. flag markers (crisp proof of which sweep ran)
dmesg | grep -E 'clk: (Not )?[Dd]isabling unused|genpd: (Not )?[Dd]isabling unused'
#  a: "clk: Disabling unused clocks not associated with a device"
#     + one "clk: Disabling unused clocks" per clock provider that reached sync_state
#     + "genpd: Disabling unused power domains"
#  b: only "clk: Not disabling unused clocks" + "genpd: Disabling unused power domains"
#  c: only the clk "Disabling …" lines + "genpd: Not disabling unused power domains"

# 2. genpd state
cat /sys/kernel/debug/pm_genpd/pm_genpd_summary > /tmp/t11-$V/genpd.txt
for d in /sys/kernel/debug/pm_genpd/*/; do
  printf '%-45s %s\n' "$(basename $d)" "$(cat $d/current_state)"
done > /tmp/t11-$V/genpd-states.txt
# compare with gen 21 baseline: the unreferenced list in §4 must be OFF in a (and
# unchanged in b); every consumer in §4 must stay ON in all variants.

# 3. clocks
awk 'NR>3 && $2 ~ /^[0-9]+$/ && $2+0>0 {n++} END{print "enabled_clocks="n+0}' \
  /sys/kernel/debug/clk/clk_summary | tee /tmp/t11-$V/enabled-clocks.txt
cat /sys/kernel/debug/clk/clk_summary > /tmp/t11-$V/clk_summary.txt
# expect a (and c) <= gen21 count; b == gen21.

# 4. devices (commands from notes/test-el1-gen21.md)
nvme list; lsblk -o NAME,MODEL,SIZE,MOUNTPOINTS
lspci -nn | grep -E '144d|17cb'                    # NVMe (0006) + WCN7850 (0004)
ip -br a; iw dev wlP4p1s0 link; ping -c3 1.1.1.1
lsusb -t; ip -br a show enu2                        # rtl8157 USB Ethernet, .84
cat /proc/asound/cards
sudo -u sddm XDG_RUNTIME_DIR=/run/user/$(id -u sddm) wpctl status | head -30
cat /sys/class/video4linux/video*/name | head -3; cam -l
drm_info | head -6; vkmark --winsys headless -b cube:duration=1
fastrpc-healthcheck; ls -l /dev/fastrpc-*
cat /sys/class/power_supply/qcom-battmgr-bat/{status,capacity}
sensors | grep -E 'fan|temp1'
```

PASS for a variant = clean boot (`systemctl --failed` empty, no new err/warn),
`devices_deferred` empty, every §4 consumer PRESENT, unreferenced domains OFF (a/b
expected), clock count not lower than baseline except the swept set, and all device
checks above green. Any missing device ⇒ FAIL for that variant; note which flag it
implicates, do not promote.

## 6. Idle power measurement — 5 min on battery

Baseline first, on the **default gen 21** boot, before installing anything (it has no
`npu-load.service`, so nothing to stop). Then once per variant. Same conditions every
time: screen on, same brightness (`cat /sys/class/backlight/*/brightness`), Wi-Fi
connected, no ssh session except the sampler, no build/load.

```sh
# coordinator: HA charger off (switch.grillplats_plug), wait for Discharging
cat /sys/class/power_supply/qcom-battmgr-bat/status      # Discharging
systemctl stop npu-load 2>/dev/null                      # T8 poller, not in gen21
cat /sys/class/backlight/*/brightness > /tmp/t11-$V/brightness
uptime; vmstat 1 2
sleep 60                                                  # settle
e0=$(cat /sys/class/power_supply/qcom-battmgr-bat/energy_now)
for i in $(seq 1 30); do
  printf '%s %s\n' "$(date +%s)" "$(cat /sys/class/power_supply/qcom-battmgr-bat/power_now)"
  sleep 10
done > /tmp/t11-$V/power.txt
e1=$(cat /sys/class/power_supply/qcom-battmgr-bat/energy_now)
awk '{s+=$2; if(NR==1||$2<mn)mn=$2; if($2>mx)mx=$2} END{printf "power_now uW: n=%d mean=%.0f min=%.0f max=%.0f\n",NR,s/NR,mn,mx}' \
  /tmp/t11-$V/power.txt | tee -a /tmp/t11-$V/power.txt
awk -v a=$e0 -v b=$e1 'BEGIN{printf "energy delta %.2f Wh in 5 min = %.3f W average\n",(a-b)/1e6,(a-b)/1e6*12}'
# coordinator: charger back on; systemctl start npu-load
```

Report `mean power_now` and the energy-delta W for gen21 / a / b / c in one table, plus
the enabled-clock count and the genpd on/off diff. Acceptance (plan §11 T11): a
measurable idle delta with no device loss, or a documented reason the flag is still
required (name the device that fails without it).

## 7. Boot order, recovery

Order: **a first** (most information), then b, then c. Each is its own one-shot; any
reboot returns to gen 21 because the one-shot is consumed. Coordinator does the
`nix copy` + `switch-to-configuration boot` + `bootctl set-oneshot` + reboot (see plan
§4.2/§4.4); this note does not arm anything.

If a boot hangs or never reaches SSH:

1. Wait ≥ 3 min — the 30 s SBSA watchdog (`panic=10`, `watchdog.nix`) should reboot it
   into gen 21. A panic on root-mount failure does the same via `panic=10`.
2. Otherwise servo: `tools/aspire-power press 400` (off), wait ≥ 30 s,
   `tools/aspire-power press 600` (on). The one-shot has expired → gen 21.
3. If SSH is up but the panel is black, do **not** power-cycle: capture dmesg/genpd and
   use `tools/aspire-cam out.jpg` to confirm, then report.

Never `modprobe -r qrtr_mhi`, never read `pinctrl/*/pinmux-pins` (plan §3).

## 8. Results

Not yet booted (host-side only). Fill in:

| boot | cmdline has | boot clean | devices | enabled clocks | genpd OFF (unreferenced) | idle mean (µW) | 5-min W |
|---|---|---|---|---|---|---|---|
| gen 21 | pd clk | (baseline) | — | | | | |
| a | — | | | | | | |
| b | clk | | | | | | |
| c | pd | | | | | | |
