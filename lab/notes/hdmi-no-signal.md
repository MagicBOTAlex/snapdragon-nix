# HDMI: monitor gets no signal, desktop drops to 1-2 fps (2026-12-05, static analysis)

Reported: with HDMI plugged in, the laptop sees the monitor (EDID, mode list) but the
monitor shows no signal, and the whole desktop becomes 1-2 fps. No HDMI session is in the
retained journal, so this is from the DT and driver code only.

## Path
DP2 controller `ae9a000` -> QMP combo PHY `fdf000` (`usb_1_ss2_qmpphy`, `mode-switch`
deleted, so DP-only from the endpoint `data-lanes`) -> DP-to-HDMI bridge
(`parade,ps185hdm`, a guess copied from the Zenbook A14; the board does not name the chip)
-> `hdmi-connector`. HPD is gpio126 in its `usb2_dp` function, i.e. the DP2 controller's
own HPD (`msm_mdss` irq 14), not a GPIO interrupt.

## Leading hypothesis: lane order
The PHY endpoint has `data-lanes = <3 2 1 0>` (reversed orientation), copied from the
Zenbook. AUX (EDID, DPCD) is independent of the main lanes, so a wrong lane order gives
exactly "laptop sees the monitor, monitor sees nothing": link training on the main lanes
fails. msm_dp then retries training (lower rates, fewer lanes) with AUX timeouts inside
the atomic commit, which blocks KWin's commits for seconds -> 1-2 fps. A monitor without
signal that drops into standby also toggles HPD, which makes KWin re-probe repeatedly.

Ruled out from the code:
- the VRR patches 2624/2625 are eDP-only; 2626 rewrites vtotal on any video interface but
  only when `msm.vrr_hz` is set or the CRTC has VRR_ENABLED (HDMI has no vrr_capable);
- the PHY mode: probe derives DP_ONLY from the endpoint and logs no warning.

## Test kit (needs a monitor)
- Boot entry **"NixOS (hdmi-lanes-normal)"** (`nixos/hdmi-lanes.nix`): same system,
  `data-lanes = <0 1 2 3>` on `/soc@0/phy@fdf000/ports/port@0/endpoint@0`.
- `lab/tools/laptop/hdmicap.sh` (also `~/hdmicap.sh` on the laptop): run it, plug HDMI,
  wait 40 s. It records drm.debug=0x106 dmesg, per-second connector state, DP2/HPD irq
  counts, CPU load, DP debugfs, KWin journal, DPCD (0x200-0x207 = per-lane CR/EQ lock) and
  kms state into `/var/tmp/hdmicap-*.tgz`.
- Do it once on the normal entry and once on hdmi-lanes-normal. If the normal entry shows
  link-training failures and the other locks CR/EQ, swap the DT. If both fail the same
  way, the bridge guess (ps185hdm vs another converter needing power/enable) is next.

## Monitor-free attempt (2026-12-05, gen 93): the bridge stays silent without a sink
Patch 2655 adds `/sys/kernel/debug/dri/1/<DP connector>/force_hpd` (write 1 = run the
HPD-high plug path: PHY + AUX on, DPCD/EDID read; 0 = unplug). `lab/tools/laptop/hdmiforce.sh`
uses it to probe and link-train the bridge, then reads the link config (0x100) and the
per-lane CR/EQ lock (0x202-0x203).

With nothing on the HDMI side: the plug path ran (`HPD high`, `host_phy_init`), but both
AUX reads of DPCD 0x102 timed out (-110) and the driver backed off. AUX is its own pair,
independent of the main-lane order, and works with the current DT when a monitor is
attached (EDID is read), so the bridge's DP receiver only answers once an HDMI sink raises
HPD. Link training, and therefore the lane order, cannot be tested without a monitor.

With a monitor: plug it in, then run `hdmicap.sh` (passive) or `hdmiforce.sh` (reports the
per-lane lock directly) on the normal entry and on "hdmi-lanes-normal". The entry whose
0x202/0x203 show all four lanes locked (0x77 0x77) is the right one.
