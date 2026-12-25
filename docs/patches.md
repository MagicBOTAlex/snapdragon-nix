# Patches

Everything here was tested on the Acer Aspire 14 AI. The kernel is Tokor0's
kernel derivation and config ([x1p42100-nixos](https://github.com/Tokor0/x1p42100-nixos),
`modules/x1p42100.nix`) on Jens Glathe's
[linux_ms_dev_kit](https://github.com/jglathe/linux_ms_dev_kit) tree (the
`linux-src` input). Tokor0's derivation brings one patch of its own,
`drm-msm-dp-write-source-oui` (the OLED panel ignores brightness writes after a
resume until the source writes its OUI). It is always applied and comes first;
the series below goes on top.

## Kernel series

`patches/series.nix` lists the kernel patches in the order they are applied.
Each entry has the patch name used in the kernel derivation, the file, a group,
the upstream status, when it can be dropped, and why it is there. The order is
part of the derivation and later patches are made against the earlier ones, so
new entries go at the end unless they have to come earlier. None of the
patches was in the `linux-src` tree (`jg/ubuntu-qcom-x1e-7.3.3-jg-5`) when the
list was written, so all of them are `local`.

Each entry also says where it is applied (`where`): `"kernel"` entries go into
the kernel build, `"module:<package>"` entries do not; that package rebuilds
the in-tree module with them instead (see Replacement modules below).
`kernel/mk-kernel.nix` builds the kernel from the `"kernel"` entries. The flake exposes it as
`lib.mkKernel`:

```nix
snapdragon.lib.mkKernel { }                                   # = packages.aarch64-linux.kernel
snapdragon.lib.mkKernel { disabledGroups = [ "experimental" ]; }
```

With nothing disabled it is the same derivation as `packages.<system>.kernel`.
An unknown group name is an evaluation error, not a silent no-op.

## Feature switches

In NixOS, set the groups to leave out:

```nix
snapdragon.kernel.disabledPatchGroups = [ "experimental" ];
```

The default is `[ ]`, which keeps the flake's own kernel and out-of-tree
modules, so nothing is rebuilt. Any other value builds the kernel through
`mkKernel` without those groups, rebuilds the out-of-tree modules
(`kernel/out-of-tree.nix`) against it, and prints an evaluation warning.

| Group | Patches | What stops working without it |
|---|---|---|
| `display` | 2621, 2626, 2630, 2624 | eDP runs at 6 bpc until the first modeset; no VRR (`vrr_capable` and the runtime vtotal update); the MDP core clock goes back to 325 MHz in the 2-mixer eDP mode. |
| `audio` | 2674, 2675, 2676 | 2674: 3-channel VA capture channel map (the three internal mics). Without it 3-channel capture is rejected by the DSP. 2675: SoundWire qcom disables the controller interrupt before gating hclk on runtime suspend (upstream `6c067677192f`). 2676: wait for the SoundWire frame generator to stop before gating hclk; gating it while frames are still running leaves the WSA884x amps or WCD938x out of sync (bus clash, parity errors, AUTO_ENUM_FAILED, detached devices, spkr-vi-feedback muting and restarting the card profile). |
| `audio-vi` | 2661-2667 | DSP speaker protection with V/I feedback (`nixos/speaker-vi.nix`); the speakers fall back to the plain limiter sink. |
| `experimental` | 2655 | The `force_hpd` debugfs file for HDMI bring-up. Nothing in normal use. |
| `pinctrl` | 2622 | Reading `pinmux-pins` in debugfs oopses again. |
| `camera` | 2561, 2563 | Both cameras: the CAMSS support for this SoC and the IR camera's Y10 path. The out-of-tree sensor drivers (`ov05c10`, `hm1092`) are left out with the group, since they are of no use without it. |
| `usb-pm` | 2656 | The USB PHY power domains never power off, which costs idle power. |
| `battery` | 2570, 2571 | The charge limit cannot be turned off again and the `capacity` attribute is missing. The replacement `qcom-battmgr` module (2572) has nothing left to apply and installs nothing, so the stock driver loads: the battery's model name has a control character, udev drops its events, and upower's charge limit match no longer applies. |
| `hibernate` | 2631, 2633-2654 | Hibernation restore (see `docs/hibernate.md`): display, GPU, video codec, Bluetooth UART, interrupts and wake-up are broken after a restore, a userspace watchdog resets the machine about 30 s after it, and the audio stack cannot be reloaded, which `nixos/hibernate.nix` relies on. 2631 also fixes a NULL dereference when the ADSP restarts. |
| `input` | 2660 | The Fn key's glitch on the power-key line turns into a power-key press and powers the machine off. `dts/aspire14-pwrkey-quirk.dtso` sets the property this patch reads. |
| `dts` | none in the kernel | The device-tree patches are built in `modules/dtb.nix` (below) and are not switchable. 2510 and 2511 are listed in `series.nix` for reference only. |
| `diagnostic` | none in the kernel | 2627 and 2628 are hibernation diagnostics, kept for later debugging and not applied. |

### When a kernel bump breaks a group

`lab/tools/update kernel` finds these before a build: it dry-runs the whole
series on the new source in order (`patch -p1`, as the kernel build does) and
lists each patch as applying, already in the source, or failing, with the
groups that would have to be disabled. Failures are often knock-on effects of
an earlier failing patch in the same group.

1. Disable the group (`snapdragon.kernel.disabledPatchGroups`, or
   `lib.mkKernel { disabledGroups = [ ... ]; }` without NixOS).
2. Build. If it builds, the rest of the series still applies; if another group
   fails, disable that one too.
3. Rebase the disabled group's patches on the new tree, or drop the ones that
   are now in the kernel source (check `dropWhen`), then enable the group again.

## Kernel patches

Every entry of `patches/series.nix`, in order. Most of them are no longer applied to
the kernel itself: the ones listed under Replacement modules below
(`where = "module:<package>"`) are applied to that driver's replacement module
instead.

| Patch | Group | What it does |
|---|---|---|
| `2621-drm-msm-dp-recompute-the-eDP-bpp-once-the-link-caps-are-known` | display | The eDP link came up at 6 bpc until the first modeset; recompute bpp once the link caps are known. |
| `2626-drm-msm-dpu-runtime-vtotal-vrr-prototype` | display | Runtime interface vertical-total update driven by the CRTC `VRR_ENABLED` property, without a modeset. |
| `2630-drm-msm-dpu-charge-the-core-clock-per-layer-mixer` | display | The MDP core clock is charged per layer mixer and wide planes are split across mixers, so the 2-mixer eDP mode runs at 172 MHz instead of 325 MHz. `msm.dpu_lm_split_clk` (default on, writable at runtime). |
| `2661`-`2667` (x1e-speakers 0001-0007) | audio-vi | DSP speaker protection with V/I feedback, by Kirill Mitrofanov ([justririll/x1e-speakers](https://github.com/justririll/x1e-speakers), commit 83c4f1f, GPL-2.0-only), carried verbatim: WSA884x V/I sense on both channels and a "SPKR VI" capture DAI (2661, 2662), S32_LE capture in q6apm-dai (2663), topology module-config blobs for every module with the size fix and one SET_CFG per param (2664, 2665; replaces our former 2632), module control links from topology tokens 277-280 (2666), SP_VI channel map [2,1,4,3] (2667). Their 0008/0009 (Windows gain, volume-limit bypass) are not used: the volume caps stay. No effect without a topology that uses them (the normal entry's Romulus topology has no blobs or links). |
| `2655-drm-msm-dp-EXPERIMENTAL-debugfs-force-hpd` | experimental | **Experiment:** `<DP connector>/force_hpd` in debugfs runs the HPD plug/unplug path by hand (HDMI bring-up without a cable event). |
| `2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range` | display | Publishes connector `vrr_capable` from the panel's 30–120 Hz EDID range so userspace can enable it. |
| `2622-pinctrl-qcom-msm-bound-check-the-group-selector` | pinctrl | Bound-checks the pin group selector; reading `pinmux-pins` oopsed without it. |
| `2561-media-qcom-camss-Add-support-for-X1P42100-CAMSS` | camera | CAMSS resources for this SoC (Wenmeng Liu). |
| `2656-drm-bridge-aux-bridge-enable-runtime-PM` | usb-pm | The aux bridge (child of the QMP combo PHYs and Type-C muxes) sat in the PHY's power domain without runtime PM, so the GDSC never powered off. |
| `2563-media-qcom-camss-unpacked-Y10-and-S_FMT-following-the-pipeline` | camera | CSID 680 unpacks RAW10 to 16-bit `Y10` on the RDI path; the video node adopts the routed size/format on S_FMT, so plain V4L2/OpenCV users work. |
| `2570-power-supply-qcom_battmgr-Fix-disabling-the-charge-l` | battery | Charge limit can be turned off again. |
| `2571-power-supply-qcom_battmgr-Report-capacity-on-X1E8010` | battery | Reports battery capacity. |
| `2631-ASoC-qcom-q6dsp-lpass-clocks-set-drvdata-before-registering` | hibernate | Fixes a NULL dereference in the q6dsp clock driver when the ADSP restarts. |
| `2633-pinctrl-qcom-save-and-restore-TLMM-across-hibernation` | hibernate | Saves and restores the TLMM pin configuration, which is lost in the power cycle. |
| `2634-serial-qcom-geni-redo-port-setup-after-hibernation-restore` | hibernate | Redoes the GENI UART setup (Bluetooth) after a restore. |
| `2635-mailbox-qcom-ipcc-cpucp-re-enable-signals-after-hibernation-restore` | hibernate | Re-enables the IPCC/CPUCP mailbox signals after a restore. |
| `2636-irqchip-gic-v3-its-replay-mappings-on-resume` | hibernate | Replays the ITS device/collection/event mappings after a restore. |
| `2637-irqchip-gic-v3-its-preallocate-msi-map-device-tables` | hibernate | Allocates the ITS level-2 device-table pages for all msi-map devices at init. |
| `2638-irqchip-gic-v3-its-fixed-region-for-LPI-tables` | hibernate | Puts the LPI property/pending tables in a fixed reserved region, so the boot kernel and the restored kernel use the same addresses. Needs `dts/aspire14-gic-lpi.dtso`. |
| `2639-PM-hibernate-flush-disk-cache-after-writing-the-image` | hibernate | Flushes the disk cache after the image signature is written. |
| `2640-watchdog-sbsa_gwdt-sync-hardware-state-on-resume-restore` | hibernate | Stops a userspace-started watchdog while the system is frozen and reprograms (or stops) it after a restore. Without it the machine resets about 30 s after a restore. |
| `2641-drm-msm-adreno-redo-one-time-setup-after-hibernation-restore` | hibernate | Reloads the zap shader and redoes the GMU RSC/PDC setup after a restore, so the GPU works again. |
| `2642-irqchip-gic-v3-restore-distributor-state-after-hibernation` | hibernate | Saves and restores the GIC distributor's SPI enable/group/config/priority/routing state; the cold boot leaves the firmware's. |
| `2643-ASoC-codecs-wcd938x-remove-the-irq-domain-on-unbind` | hibernate | Makes the WCD938x codec reloadable (its IRQ domain leaked on unbind). |
| `2644-soundwire-qcom-dispose-of-the-irq-mapping-on-remove` | hibernate | Makes the SoundWire controller reloadable (stale IRQ mapping with the wrong type). |
| `2646-soundwire-qcom-disable-runtime-pm-on-remove` | hibernate | Makes the SoundWire controller reloadable: runtime PM stayed enabled after remove and the next probe oopsed in `sdw_bus_exit_clk_stop()`. |
| `2648-ASoC-qcom-q6apm-complete-the-unmap-command-with-its-own-opcode` | hibernate | Every q6apm memory unmap ran into a 5 s timeout (wrong opcode stored for the waiter); unbinding the sound card took 20 s. |
| `2649-clk-qcom-reprogram-the-DP-RCGs-after-hibernation-restore` | hibernate | The DP pixel/link clock generators are reprogrammed from the cached rate after a restore. The firmware leaves the eDP pixel clock at twice the rate (one pixel per clock) and `clk_set_rate()` skipped the write, so the panel stayed black. |
| `2650-media-iris-reload-the-firmware-after-hibernation-restore` | hibernate | The video codec reloads its firmware on the next open instead of failing until reboot. |
| `2651-reset-gpio-keep-the-reset-gpio-device-across-a-rebind-of-the-GPIO-provider` | hibernate | The shared reset line of the two speaker amplifiers could not be bound again after the LPASS pin controller was rebound (ADSP restart, audio reload); the sound card then never came back. |
| `2652-pinctrl-qcom-spmi-gpio-restore-the-pads-after-hibernation` | hibernate | Restores PMIC GPIO pads Linux configured (the first USB-C retimer's supplies are switched by them). |
| `2653-spmi-pmic-arb-program-the-interrupt-types-again-after-hibernation` | hibernate | Programs the PMIC interrupt types again and re-enables the SPMI arbiter for unmasked (wakeup) interrupts after a restore; without it the power key can't wake a later s2idle. |
| `2654-irqchip-qcom-pdc-restore-the-configuration-after-hibernation` | hibernate | Restores the PDC (wake-up interrupt controller) configuration of the pins in use. |
| `2660-input-pm8941-pwrkey-skip-release-only-glitch` | input | Ignores release-only power-key events on boards that set `qcom,no-synthetic-press`; the Fn key's glitch on KPDPWR was turned into a power-key press. |
| `2675-soundwire-qcom-disable-the-interrupt-before-gating-the-clock` | audio | Disables the qcom SoundWire controller IRQ before `hclk` is gated in `swrm_runtime_suspend()` and re-enables it once the clock is back in `swrm_runtime_resume()` (upstream commit `6c067677192f`). Fixes the clock-stop exit race that caused `SWR bus clsh detected`, codec parity errors and `AUTO_ENUM_FAILED`, leaving a WSA884x amp or the WCD938x UNATTACHED and triggering the speaker protection watchdog's 5 s card-profile restart. |
| `2676-soundwire-qcom-wait-for-frame-gen-stop-before-gating-clock` | audio | After the `ClockStopNow` broadcast, polls `FRAME_GEN_ENABLED` until the controller's frame generator has stopped before gating `hclk` (the SoundWire clock on x1e80100). Without this the clock was gated while link status was still `0x4009`/`0x88001` instead of the stopped state `0x110000`; the WSA884x amps or WCD938x then lost sync (`SWR bus clsh detected`, parity errors, `AUTO_ENUM_FAILED`) and the next resumption detached them until reboot, which `spkr-vi-feedback` turned into a 5 s card-profile restart. |

### Camera sensor drivers, out of tree

The two sensor drivers used to be kernel patches 2560 and 2562. They are
built as out-of-tree modules now (`kernel/out-of-tree.nix`, installed under
`lib/modules/<version>/extra`), so they need no kernel rebuild and are not
rebased with the series. The module names and DT compatibles are the same, so
udev still autoloads them. Each `default.nix` keeps the patch's authors and
the list of local changes, and the DT binding sits next to the source.

| Module | Source | Compatible | What it is |
|---|---|---|---|
| `ov05c10` | `pkgs/ov05c10` | `ovti,ov05c10` | Front camera sensor driver: AMD's v4 (Pratap Nirujogi, Venkata Narendra Kumar Gutta, Bin Du) with device-tree support added here. |
| `hm1092` | `pkgs/hm1092` | `himax,hm1092` | IR camera sensor driver: v5 by Ramshouriesh R; local additions: chip-ID log, the IR illuminator lit while streaming (`ir_led`), HFLIP/VFLIP, linear analogue gain. |

### Replacement modules

Some patches only change drivers the kernel builds as modules. Those entries
have `where = "module:<package>"` in `series.nix` and are not applied to the
kernel. Instead `kernel/replacement-module.nix` (`mkReplacementModule`) copies
the driver's directories from the kernel source, applies the kernel's own
patches for those directories (so the copy is what the in-tree module was
built from) and then the module's entries, builds the module against the
kernel's dev output and installs it to `lib/modules/<version>/updates/`.
depmod prefers `updates/` over `kernel/`, so modprobe loads the replacement,
and so does the initrd: its module closure is resolved with modprobe on the
same module tree. Such a patch needs no kernel rebuild and does not hold up a
kernel bump.

The stock module stays in the kernel as the fallback (the helper checks that
its option is `=m`). When a patch stops applying, has no hunk in the copied
directories, or also touches a file outside them, the package prints a
warning and installs nothing, so the stock module is used; the reason is in
`share/replacement-modules/<package>.FAILED` in the package output and
`lab/tools/update check` lists the package as `fallback`. The system build
does not fail because of it, but the fix is gone until the patch is rebased.
A disabled group whose patches are all in a replacement module leaves that
package with nothing to apply; it then installs nothing either
(`<package>.SKIPPED`). A compile error after the patches applied still fails
the build.

| Package | Patches | Modules |
|---|---|---|
| `pkgs/msm` | 2621, 2624, 2626, 2630 (display), 2641 (hibernate), 2655 (experimental) | `msm` (also in the initrd) |
| `pkgs/aux-bridge` | 2656 (usb-pm) | `aux-bridge` (also in the initrd) |
| `pkgs/qcom-audio` | 2674, 2675, 2676 (audio), 2661-2667 (audio-vi, Kirill Mitrofanov), 2631, 2643, 2644, 2646, 2648 (hibernate) | `snd-soc-wsa884x`, `snd-soc-wcd938x`, `snd-q6apm`, `q6apm-dai`, `snd-q6dsp-common`, `soundwire-qcom` |
| `pkgs/qcom-camss` | 2561, 2563 (camera) | `qcom-camss` |
| `pkgs/qcom-battmgr` | 2570, 2571, 2572 (battery) | `qcom_battmgr` |
| `pkgs/qcom-iris` | 2650 (hibernate) | `qcom-iris` |
| `pkgs/qcom-cpucp-mbox` | 2635b (hibernate, the CPUCP half of 2635) | `qcom-cpucp-mbox` |
| `pkgs/sbsa-gwdt` | 2640 (hibernate) | `sbsa_gwdt` |
| `pkgs/pm8941-pwrkey` | 2660 (input) | `pm8941-pwrkey` |

The kernel keeps only patches to built-in code: pin control (2622, 2633, 2652),
the GIC/ITS and PDC (2636-2638, 2642, 2654), the IPCC half of 2635, the geni
serial driver (2634), the PM and reset cores (2639, 2651), SPMI (2653), the DP
clocks with the clock core (2649), and Tokor0's write-source-oui.

Verified on botsnap (2026-12-06): every replacement module loads from
`updates/` (msm and aux-bridge from the initrd), and boot, hibernate,
suspend-then-hibernate and poweroff work. A fallback is costliest for
`pm8941-pwrkey` (without 2660 a Fn-key glitch can power the laptop off),
`qcom-audio` (no speaker protection) and `qcom-battmgr` (charge limit), so
watch for those in `update check`.

`2572-power-supply-qcom_battmgr-Handle-padded-Pascal-strings`: the battery's
model name is a padded Pascal-style string; without it the name had a control
character, udev dropped the battery's events and upower's charge-limit match
failed.

`pm8941-pwrkey` and `sbsa_gwdt` are built as modules (`kernel/mk-kernel.nix`)
so that their patches could move here.

### In `patches/` but not in the kernel build

| Patch | Group | Status |
|---|---|---|
| `2510-dt-bindings-arm-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI` | dts | Board bindings (Birk Skyum), only for an upstream submission. |
| `2511-firmware-qcom-scm-Allow-QSEECOM-on-the-Acer-Aspire-14-AI-and-16-AI` | dts | QSEECOM allowlist for these boards (Birk Skyum). Not applied; never run with QSEECOM here. |
| `2620-drm-msm-a6xx-EXPERIMENTAL-enable-IFPC-on-Adreno-X1-45` | experimental | Not applied. IFPC on X1-45, only tried in a one-shot kernel (`lab/notes/gpu-features.md`). |
| `2623-drm-panel-edp-Add-CSW-MNE007QS3-A` | display | Not applied. The panel works with the conservative fallback timings. |
| `2625-drm-msm-dp-EXPERIMENTAL-static-low-refresh-modes-for-eDP` | experimental | Not applied. Static low-refresh modes, superseded by 2624/2626; does not apply to the current tree. |
| `2627-pm-hibernate-skip-device-pm-diagnostic` | diagnostic | Not applied. Keeps the console alive while the hibernation image is written. |
| `2628-pm-hibernate-restore-path-tracing-diagnostic` | diagnostic | Not applied. Framebuffer bars and markers along the restore path; does not apply to the current tree. |
| `2629-PCI-qcom-power-the-host-fully-down-for-hibernation` | hibernate | Not applied. Forced PCIe power-down for freeze, unused since the other fixes. |

## Device tree

The DTB is built from the same `linux-src` tree in `modules/dtb.nix`, separately
from the kernel, so these patches are not part of the kernel series and are not
switchable. Applied in this order:

| Patch | What it does |
|---|---|
| `2512-arm64-dts-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI` | Base board description for both variants (Birk Skyum). Applied with its `Makefile` hunk filtered out (`filterdiff -x '*/Makefile'`), since the DTBs are compiled directly. |
| `2513-…-Enable-audio` | WSA884x speakers, WCD9385 codec, VA/DMIC microphones. |
| `2514-…-Enable-Iris` | Video codec with the Purwa firmware. |
| `2516-…-Enable-the-front-camera` | OV05C10 on CCI1/CSIPHY4. |

The board DTS stays exactly what these patches produce. The Aspire 14
add-ons in `dts/` are device-tree overlays, compiled on their own and applied
to the compiled board DTB with `fdtoverlay`, in this order:

| Overlay | What it does |
|---|---|
| `dts/aspire14-cpu-thermal.dtso` | CPU passive cooling at 84 °C, hot at 100 °C. |
| `dts/aspire14-camera.dtso` | Front camera orientation. |
| `dts/aspire14-ec.dtso` | Embedded controller at i2c5 0x70, IRQ gpio 66. |
| `dts/aspire14-ramoops.dtso` | pstore/ramoops region. |
| `dts/aspire14-dmic.dtso` | Lid microphone pair pins and power. |
| `dts/aspire14-battery.dtso` | PMIC SDAM cells for the charge limit. |
| `dts/aspire14-gic-lpi.dtso` | Reserved 1 MiB region for the GIC LPI tables (hibernation, patch 2638). |
| `dts/aspire14-ir-cam.dtso` | IR camera (HM1092) and its LM3644 illuminator. |
| `dts/aspire14-pwrkey-quirk.dtso` | `qcom,no-synthetic-press` on the power key (patch 2660). |
| `dts/aspire14-qref-supply.dtso` | Keeps the LDO that also feeds the QREF reference clocks on, so poweroff does not reboot. |

Each overlay is a separate file that targets labels or paths of the board
tree, so a kernel bump only breaks the overlays whose targets changed, and
`fdtoverlay` names them. They are compiled with `-@`, so their labels stay
available to later overlays (the NixOS `hardware.deviceTree.overlays`, for
example the speaker V/I one).

One fragment is still appended to `x1p42100-acer-aspire-14-ai.dts` before it is
compiled, because it deletes properties and an overlay cannot:

| Fragment | What it does |
|---|---|
| `dts/aspire14-lid-nowake.dtsi` | Lid switch reports state but is not a wake source. |

When the overlays replaced the appended fragments, the new DTB was checked
against the old one: the same nodes and properties with the same values, and
every phandle pointing at the same node. Only the phandle numbers differ.

The tree's `x1p-sleep.dtso` overlay (jglathe/linux_ms_dev_kit#102) is
applied last, to both board DTBs.

## Userspace

Each patched program is defined once in `pkgs/` and is both a flake package
(`packages.aarch64-linux.<name>`, also exposed under `x86_64-linux` for
evaluation, from `modules/userspace.nix`) and the build the NixOS module
installs, so `nix build .#btop` gives what the system uses. Each records the
nixpkgs version it was made for (`patchedFor`). When nixpkgs has another
version, evaluation prints a warning naming the package, both versions and
what to check (`pkgs/version-guard.nix`); the patch is still applied, so one
that no longer applies fails the build. After checking, set `patchedFor` to the
new version.

| Package | Defined in | Used by | Made for |
|---|---|---|---|
| `btop` | `pkgs/btop` | `nixos/btop.nix` (overlay) | btop 1.4.7 |
| `ffmpeg-iris` | `pkgs/ffmpeg-iris` | `nixos/iris.nix` (`ffmpeg` CLI only) | ffmpeg 9.0.1 |
| `libcamera-mono` | `pkgs/libcamera` | `nixos/libcamera-mono.nix` (`system.replaceDependencies`) | libcamera 0.7.2 |
| `v4l2-relayd` | `pkgs/v4l2-relayd` | `nixos/v4l2-cameras.nix` (overlay); no patch, only `meta.platforms` gains aarch64 | v4l2-relayd 0.1.5 |
| `llama-cpp-oryon` | `pkgs/llama-cpp-oryon.nix` | `nixos/llm.nix`; no patch, only build options (Vulkan, one armv8.6-a i8mm CPU backend) | llama-cpp 0.4.1 |

| Patch | Used by | What it does |
|---|---|---|
| `patches/ffmpeg/0001-avcodec-v4l2_buffers-copy-only-the-frame-rows-into-packed-buffers` | `nixos/iris.nix` | V4L2 m2m encode: copies only the frame's rows into a driver-padded buffer (Iris reports 1280x736 for 720p). Fixes the SIGSEGV of `h264_v4l2m2m`/`hevc_v4l2m2m` above 480p. Installed as the `ffmpeg` CLI. |
| `patches/btop/0001-linux-add-Qualcomm-Adreno-msm-GPU-support` | `nixos/btop.nix` | A "qualcomm" GPU backend for btop, fed by devfreq, thermal zones and DRM fdinfo (no root). |
| `patches/btop/0002-linux-show-the-Qualcomm-Hexagon-NPU-CDSP-next-to-the-GPUs` | `nixos/btop.nix` | Shows the Hexagon NPU (CDSP) next to the GPUs. |
| `pkgs/libcamera/softisp-mono-10bit-packed.patch` | `nixos/libcamera-mono.nix` | A monochrome path in libcamera's software ISP, so the HM1092 IR camera is offered as a normal processed camera (grey RGB with the usual black level, gains and gamma). Swapped into the closure with `system.replaceDependencies`. |

## Kernel configuration

`kernel/kernel-trim.nix` trims subsystems that cannot exist on this board (other
boards' sensors, CAN, NFC, legacy WAN, PCMCIA, DSI/SPI panels, unusual
filesystems) while keeping USB, Qualcomm, netfilter and containers/KVM.
