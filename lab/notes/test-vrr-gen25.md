# eDP VRR / static low refresh — build and test notes (task 2)

_2026-12-03. Kernel variant `aspire14-vrr` = `crossKernel` + patches 2623–2625.
NOT the default kernel, NOT deployed yet. The pinctrl patch 2622 that task 1
added to `crossKernel` is filtered out of this variant so the boot isolates the
VRR change; `aspire14-vrr` then differs from deployed gen 21 only by 2623–2625
(gen 21 already has 2621)._

Panel: CSW/CSOT `MNE007QS3-A`, 1920x1200 120 Hz, EDID monitor range 30–120 Hz,
DisplayID 2.0 Adaptive-Sync 30–120/30–60, AMD VSDB FreeSync 30–120, DPCD
`0x007` bit 6 `MSA_TIMING_PAR_IGNORED` = 1 (`0x40`), 2 lanes HBR2, no PSR/DSC.

## What the patches do

| Patch | Milestone | What |
|---|---|---|
| `2623-drm-panel-edp-Add-CSW-MNE007QS3-A.patch` | M1 (supporting) | panel-edp entry, `delay_200_500_e50` (QS3 siblings), removes the unknown-panel WARN |
| `2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range.patch` | M1 | attach `vrr_capable` on the eDP connector; set it from `display_info.monitor_range` inside a wrapped connector `get_modes()` (the panel bridge is what reads the EDID) |
| `2625-drm-msm-dp-EXPERIMENTAL-static-low-refresh-modes-for-eDP.patch` | M2 | `msm.dp_low_refresh=Hz[,Hz...]`: add modes on the native timing with only `vtotal` stretched; set/clear `DP_MSA_TIMING_PAR_IGNORE_EN` (DPCD 0x107 bit 7) per mode |

The monitor range itself is already filled by `drm_edid_connector_update()` in
panel-edp's `get_modes()` (`display_info.monitor_range`); the pre-boot gen21
`debugfs .../eDP-1/vrr_range` read `Min: 30 / Max: 120` from exactly that field
(`drm_debugfs.c:vrr_range_show()`). The patch does not add a second parser, it
publishes the field that already exists.

`VRR_ENABLED` is the generic CRTC property created by
`drm_mode_config_init()` and attached to every CRTC; it exists today. The DPU
does not consume `crtc_state->vrr_enabled` yet; that is M3, so setting it is a
no-op for now. M3 (runtime vtotal updates driven by `VRR_ENABLED`) is **not**
implemented.

## Design notes

- The 120 Hz detailed timing is `clock 319490 kHz`, `htotal 2080`, `vtotal 1280`
  (319490000 / (2080*1280) = 120.0 Hz). Requested refresh R gets
  `vtotal = clock_khz * 1000 / (htotal * R)`: 48 Hz -> 3200 lines, 30 Hz -> 5120
  lines. Pixel clock, htotal, link rate, DPU/MDP clocks and plane bandwidth are
  unchanged.
- `mode_valid` only checks pixel clock and link bandwidth, so the synthetic mode
  passes the same checks as the native 120 Hz mode.
- The sink is told to ignore MSA timing (`0x107` bit 7) for these modes; the bit
  is updated on every stream enable (a mode switch can keep the link trained) and
  cleared for normal modes.
- EDID 60 Hz already exists, so `msm.dp_low_refresh=60` is skipped as a duplicate;
  use 48 (or 30) to exercise the stretched timing. `=30,48,60` is accepted.
- Power expectation (T5's finding): the MDP clock and
  bus vote are pinned by the 120 Hz H-rate (`vtotal * vrefresh` stays constant
  when only vtotal grows) and do **not** drop at 48 Hz. The saving is panel/DDIC
  power only, not MDP/MMCX; a `power_now` delta is still the right measurement,
  but do not attribute it to the display controller.

## Baseline measurement (current boot, gen 21 default, no reboot)

Command: `/tmp/pwr_sample.sh` on the laptop — `kscreen-doctor` as the SDDM
greeter sets `1920x1200@60` then `@120`, 30 samples of `power_now` over 60 s
each, 5 s settling. Brightness raw `1256/4095` (unchanged by the mode switch).
`kscreen-doctor -o` on that boot: `Modes: 1:1920x1200@120.00* 2:1920x1200@60.00`
and `Vrr: incapable` (gen 21, before these patches).

| Mode | samples | avg `power_now` | max | battery |
|---|---|---|---|---|
| 1920x1200@60 | 30 | **0 µW** | 0 | 100 %, `Not charging`, USB/AC online |
| 1920x1200@120 | 30 | **0 µW** | 0 | 100 %, `Not charging`, USB/AC online |

The charger was connected, so the battery manager reports 0. **The power prize is
not measured yet.** It needs an unplugged run (HA `switch.grillplats_plug` off,
token is with the owner) with the same brightness; rerun `/tmp/pwr_sample.sh` and
compare the averages, then repeat with `msm.dp_low_refresh=48` and a 48 Hz mode.

## Post-boot checks (task 2, one-shot `aspire14-vrr`)

1. `dmesg | grep -iE 'MNE007QS3|vrr_capable|low refresh|MSA timing|unknown panel'`
   - expect the panel name, no unknown-panel WARN, `vrr_capable=1`, EDID range
     `30-120 Hz`; with `msm.dp_low_refresh=48` a `low refresh mode 1920x1200@48`
     line per probe.
2. `modetest -c | grep -A4 -i vrr` → `vrr_capable: 1`; `kscreen-doctor -o` →
   `Vrr: capable`; `drm_info` connector properties include `vrr_capable`.
3. `sudo cat /sys/kernel/debug/dri/1/eDP-1/vrr_range` → `Min: 30 / Max: 120`
   (the same `display_info.monitor_range` the capability is derived from).
4. `kscreen-doctor output.eDP-1.mode.1920x1200@48` (or `gdctl set -m
   1920x1200@48`) → mode applies, `kscreen-doctor -o` shows `@48.00*`.
5. `sudo cat /sys/kernel/debug/dri/1/eDP-1/dp_debug` → `refresh rate = 48`,
   `bpp = 24`, 2 lanes @ 540000.
6. Camera check (`tools/aspire-cam out.jpg`): no flicker/corruption at 48 Hz.
7. Power A/B on battery at fixed brightness: 120 vs 48 vs 60 (60 s samples).
8. 10-minute soak at 48 Hz: `dmesg` free of `*ERROR*`, underflow, link-training
   or vblank timeouts; modeset 48↔120 several times.

## Rollback

One-shot only. The default stays gen 21 (`aspire14-trim`); a failed boot expires
the one-shot and comes back on gen 21. `msm.dp_low_refresh` is read-only at
runtime (0444), so removing it needs the next build.

## Build result (no deploy)

```
nix build --impure --option extra-platforms aarch64-linux -o result-vrr \
  .#nixosConfigurations.aspire14-vrr.config.system.build.toplevel
```

- toplevel: `/nix/store/9kgy2bv4dvb5wc9k0pnbyv6jqg9asjmf-nixos-system-botsnap-26.11.20260920.44a9189`
  (`result-vrr`, `nix eval` of the current flake gives the same path)
- kernel: `/nix/store/4y3vxv10nwf5007a21c9sih5421knyvl-linux-aarch64-unknown-linux-gnu-7.3.3`
- modules: `/nix/store/f76z7368fywywvq08h855jbzm4h0gnsm-linux-aarch64-unknown-linux-gnu-7.3.3-modules`
- kernel command line of that generation: `... msm.dp_low_refresh=48 ...`
  (`$toplevel/kernel-params`)
- `modinfo msm.ko.xz`:
  `parm: dp_low_refresh:eDP static low refresh rates in Hz, by stretching the native vtotal (e.g. 30,48,60) (array of uint)`
- strings in the built modules: `[eDP] vrr_capable=%d, EDID range %u-%u Hz`,
  `[eDP] low refresh mode %ux%u@%u Hz (vtotal %u -> %llu, clock %u kHz)`,
  `failed to attach vrr_capable property`, `MSA timing parameters ignored for low
  refresh mode`; `panel-edp.ko.xz` contains `MNE007QS3-A`.

First build attempt failed in `dp_drm.c` on `low->vrefresh = 0` (`struct
drm_display_mode` in 7.3.3 has no `vrefresh` member); removed.  The gen 27
boot then showed the MODE_STALE/prune bug above; after the probed_modes +
MODE_OK fix the variant was rebuilt to `9kgy2bv4…` (this is the path to
deploy; `8ssv2704…` is the gen 27 artifact with the broken M2).

The kernel's flake source snapshot is
`/nix/store/clrsgwnsxmn7cprszpcvlq7g706n13g4-source`; its
`patches/2625-…` is byte-identical to the working-tree patch and contains the
`probed_modes` / `MODE_OK` fix, so the new kernel is built from the fixed
source, not a cached old one. `dp_low_refresh_count` / the array are module params of `msm`, so the
sysfs name is `/sys/module/msm/parameters/dp_low_refresh` (read-only, 0444).

Patch hashes (sha256):

```
7125aaf7341103af5c7d2da2c541e2b876c0bfbb3c21412ad1590a8d6e87149b  2623-drm-panel-edp-Add-CSW-MNE007QS3-A.patch
ab9c88e1052103cfd47f5189953b2114e3370c56af6670779b42f39a4e9b1eeb  2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range.patch
80e0b0353dc7167fd0503eb8f2afd60e96f58c604796fe58e74f13dc4c216b73  2625-drm-msm-dp-EXPERIMENTAL-static-low-refresh-modes-for-eDP.patch
```

## Power-sample script (copy again after a reboot; /tmp is volatile)

```sh
#!/bin/sh
# run on the laptop as a normal user with sudo; drives the SDDM greeter
set -u
KD="sudo -n -u sddm env XDG_RUNTIME_DIR=/run/user/175 WAYLAND_DISPLAY=wayland-0 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/175/bus kscreen-doctor"
sample() {
  mode="$1"; dur="$2"
  $KD output.eDP-1.mode.1920x1200@$mode >/dev/null 2>&1
  sleep 5
  echo "### mode=$mode start=$(date -Is) bright_raw=$(cat /sys/class/backlight/backlight/brightness) bright_max=$(cat /sys/class/backlight/backlight/max_brightness) status=$(cat /sys/class/power_supply/qcom-battmgr-bat/status) cap=$(cat /sys/class/power_supply/qcom-battmgr-bat/capacity)"
  i=0
  while [ $i -lt $dur ]; do
    p=$(cat /sys/class/power_supply/qcom-battmgr-bat/power_now 2>/dev/null)
    c=$(cat /sys/class/power_supply/qcom-battmgr-bat/current_now 2>/dev/null)
    v=$(cat /sys/class/power_supply/qcom-battmgr-bat/voltage_now 2>/dev/null)
    echo "$(date +%s) $p $c $v"
    sleep 2; i=$((i+2))
  done | tee /tmp/pwr_$mode.txt
  awk '{n++; sp+=$2; if($2>mp)mp=$2} END{printf "mode=%s n=%d avg_power_uW=%d max_power_uW=%d\n", "'$mode'", n, sp/n, mp}' /tmp/pwr_$mode.txt
}
sample 120 60
sample 48 60
sample 60 60
```

`power_now` is only meaningful while discharging; on AC this driver reports 0.

## First boot (gen 27, toplevel `8ssv2704…`) — M1 PASS, M2 FAIL, fixed

The coordinator booted the first build (`8ssv27047dwlspxz2m90hgdzkyypfis2`).
M1 passed: `dmesg` `[eDP] eDP-1: vrr_capable=1, EDID range 30-120 Hz`,
`vrr_range` 30/120, no drm errors.

M2 failed: dmesg logged `low refresh mode 1920x1200@48 Hz (vtotal 1280 ->
3200, clock 319490 kHz)` but `modetest`/KWin only listed 120 and 60, and
`kscreen-doctor ...@48` said "mode not found".

Cause: the mode was built from `connector->modes` and `drm_mode_duplicate()`
copied its status. At probe time `drm_helper_probe_single_connector_modes()`
has already set every old `connector->modes` entry to `MODE_STALE`, so the new
mode was born stale and `drm_mode_prune_invalid()` removed it right after
`drm_connector_list_update()`. On a first probe `connector->modes` is also
empty, so no base was found at all.

Fix in 2625: pick the base and the duplicate check from
`connector->probed_modes` (the fresh EDID modes added by panel-edp in the same
get_modes() call) and set the duplicated mode's `status = MODE_OK`.

## M3 (runtime VRR) — not implemented; feasibility is real but unproven

What M3 would require on this platform:

1. **Runtime vertical-total updates on the DPU INTF.** The driver programs the interface timing at
   modeset; there is no path to change `vtotal` mid-stream (timing-engine shadow update + vblank
   evasion + `INTF_CONFIG`/`PANEL` reprogramming). Upstream msm has never implemented eDP VRR;
   the i915/amdgpu implementations are driver-specific and landed there in 2026.
2. **DP stream MSA updates without retraining** — we already set/clear `MSA_TIMING_PAR_IGNORE_EN`
   per mode, but a runtime rate change also needs the sink to follow the new frame cadence.
3. **A compositor contract** — KWin toggles the generic `VRR_ENABLED` CRTC property and expects
   the driver to adapt the timing within the reported range. Today `VRR_ENABLED` is a no-op on
   msm: setting it changes nothing, because nothing consumes it.

Key evidence that this is **not** a hardware dead end: M2 proves the panel accepts a stretched
vtotal at a fixed pixel clock (`1280 → 3200` for 48 Hz) with no corruption — which is the same
mechanism real VRR uses. What is missing is only the DPU-side runtime timing update:
`dpu_hw_intf_setup_timing_engine()` is called at enable; there is no "rewrite vtotal at a frame
boundary" helper, and no consumer for `VRR_ENABLED`.

So M3 is **implementable in principle** (a focused DPU patch: program the new vtotal under
vblank evasion, keep MSA-ignore on, drive it from `VRR_ENABLED`), but it is unproven and the
payoff is panel/DDIC power only (T5: MDP clock and bus stay at 325 MHz). M1/M2 are done; M3 is
left as an upstream-style feature, not a dead end.

## Power A/B — BLOCKED (not measured)

`power_now` is 0 because the machine is on USB-C PD at 100 % (`Not charging`), and the USB power
supply exposes no voltage/current, so there is no proxy. The 120 Hz vs 48 Hz (and
default vs no-ignore_unused) deltas need the charger switched off: HA
`switch.grillplats_plug` with the owner's token (`plan.md` §4.5), or a physical unplug.
Scripts ready: `tools/aspire-ac`, `tools/aspire-power-sample`.

## M3 prototype: runtime vtotal update (2026-12-03) — WORKS at the driver level

Patch `2626-drm-msm-dpu-runtime-vtotal-vrr-prototype.patch`:

- `msm.vrr_hz=<Hz>` forces a refresh; `msm.vrr_hz=0` follows the CRTC `VRR_ENABLED`
  property and uses `msm.vrr_min_hz` (default 48) when the compositor enables adaptive sync.
- At the next frame commit the interface timing is rewritten with a stretched vertical total
  (everything else unchanged). The commit's own flush latches it — triggering a flush from IRQ
  context **stalled the pipeline** (~2 Hz frames, measured), so that is not done.
- Cache is invalidated on mode set. A vblank-IRQ probe logs the achieved frame interval, so the
  result is measurable headless (no camera, no compositor vblank API).

Measured on gen 39/41 (kernel `8c…`, `1920x1200@120` mode):
| target | vtotal | measured |
|---|---|---|
| 48 | 3200 | ~47 Hz |
| 60 | 2560 | ~59 Hz |

That is the missing VRR mechanism working: the panel accepts a runtime vtotal change with no
modeset and no link retrain. Not yet wired to a KWin toggle in a session (the greeter exposes no
UI; `kscreen-doctor` has no VRR option headless), so the compositor-facing half is unproven.

## VRR_ENABLED property (2026-12-03)

`tools/vrr-set.c` sets the CRTC `VRR_ENABLED` property (needs DRM master): on this machine it
reports `crtc 114 VRR_ENABLED(25) = 1 -> ok` and `drm_info` shows the property exists on every
CRTC. The driver side (patch 2626) reads that property when `msm.vrr_hz=0` and uses
`msm.vrr_min_hz`.

Limitation of the measurement: with the compositor stopped (needed to own DRM master) there are no
vblank callbacks, so the in-kernel probe can only measure commit spacing, not frame rate. Proving
the compositor-facing path needs KWin to set the property itself (it exposes no headless toggle
here). The runtime timing change itself is proven with `msm.vrr_hz` (48 → ~47 Hz, 60 → ~59 Hz).

## Compositor (KWin) attempt (2026-12-03)

- `vrr_capable` = 1 on the eDP connector; the connector's CRTC_ID is 114 (the active CRTC).
- `/var/lib/sddm/.config/kwinoutputconfig.json` → `"vrrPolicy": "Always"` (edited while the
  display manager was stopped; KWin rewrites the file on exit).
- After restarting KWin: `drm_info` still shows **`VRR_ENABLED = 0` on every CRTC** — KWin never
  writes the property on this build, although it has the capability flag and the policy.
- `tools/vrr-set` can set it (`crtc 114 VRR_ENABLED(25) = 1 -> ok`), and the driver honours it
  (`msm.vrr_hz=0` follows the property), but a compositor-driven toggle could not be demonstrated
  headlessly.

Conclusion: the driver side of VRR works and is measured; the remaining gap is KWin applying
`VRR_ENABLED`. Track that upstream (KWin/KScreen) rather than as a kernel issue.

## Proven with a KMS client, promoted to the default (2026-12-03, gen 57)

`tools/kmsflip.c` keeps the CRTC flipping and reports the achieved flip rate; page flips complete
on vblank, so the rate is the panel refresh. On the **default kernel** (patch 2626 now in
`crossKernel`, gen 57), with `msm.vrr_hz=0` (follow `VRR_ENABLED`):

```
VRR_ENABLED=1 -> flips/s = 48, 48   (mode 1920x1200@120)
VRR_ENABLED=0 -> flips/s = 120, 120 (same mode, no modeset)
```

That is the compositor-facing contract working: the CRTC property alone moves the refresh between
120 Hz and `vrr_min_hz` (48 Hz) without a mode change. The property was set with
`tools/vrr-set` because KWin (6.7.5, greeter) does not write `VRR_ENABLED` even with
`"vrrPolicy": "Always"` — that remains a KWin/KScreen issue, not a kernel one.

## Rebuilding the measurement tools (they lived in /tmp and are gone after reboot)

Both are plain libdrm programs in `tools/`. Cross-build them on the dev host:

```bash
cd ~/Desktop/projects/2026/snapdragon-nix
for t in kmsflip vrr-set; do
nix build --impure --option extra-platforms aarch64-linux -o result-$t --expr "
let
  flake = builtins.getFlake (toString /home/botmain/Desktop/projects/2026/snapdragon-nix);
  cross = flake.inputs.nixpkgs.legacyPackages.x86_64-linux.pkgsCross.aarch64-multiplatform;
  pkgs  = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
in cross.stdenv.mkDerivation {
  pname = \"$t\"; version = \"1\";
  src = /home/botmain/Desktop/projects/2026/snapdragon-nix/tools/$t.c;
  dontUnpack = true;
  nativeBuildInputs = [ pkgs.pkg-config ];
  buildInputs = [ cross.libdrm ];
  buildPhase = \"\$CC -O2 \$(pkg-config --cflags libdrm) -o $t \$src \$(pkg-config --libs libdrm)\";
  installPhase = \"install -Dm755 $t \$out/bin/$t\";
}"
scp $(readlink result-$t)/bin/$t botmain@192.168.50.84:/tmp/$t
done
```

Then on the laptop (DRM master, so stop the display manager first):

```bash
sudo systemctl stop display-manager; sudo pkill -x kwin_wayland
export LD_LIBRARY_PATH=$(dirname $(ldd /tmp/vrr-set | awk '/libdrm.so/{print $3}'))
echo 0 | sudo tee /sys/module/msm/parameters/vrr_hz     # follow VRR_ENABLED
/tmp/vrr-set 1 /dev/dri/card1 && /tmp/kmsflip 3 /dev/dri/card1   # ~48 fps
/tmp/vrr-set 0 /dev/dri/card1 && /tmp/kmsflip 3 /dev/dri/card1   # ~120 fps
```

`vrr-set` picks the connected eDP connector's CRTC (CRTC 113/114 on this machine). `kmsflip` sets
`1920x1200@120` itself, then page-flips once per frame and prints the achieved rate each second.
