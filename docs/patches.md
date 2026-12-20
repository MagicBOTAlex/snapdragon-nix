# Patches

Everything here is applied to the Tokor0 x1p42100 kernel tree. All of it was
tested on the Acer Aspire 14 AI.

## Kernel

| Patch | What it does |
|---|---|
| `2621-drm-msm-dp-recompute-the-eDP-bpp-once-the-link-caps-are-known` | The eDP link came up at 6 bpc until the first modeset; recompute bpp once the link caps are known. |
| `2626-drm-msm-dpu-runtime-vtotal-vrr-prototype` | Runtime interface vertical-total update driven by the CRTC `VRR_ENABLED` property, without a modeset. |
| `2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range` | Publishes connector `vrr_capable` from the panel's 30–120 Hz EDID range so userspace can enable it. |
| `2622-pinctrl-qcom-msm-bound-check-the-group-selector` | Bound-checks the pin group selector; reading `pinmux-pins` oopsed without it. |
| `2560-media-i2c-Add-OV05C10-camera-sensor-driver` | Front camera sensor driver. |
| `2561-media-qcom-camss-Add-support-for-X1P42100-CAMSS` | CAMSS resources for this SoC. |
| `2562-media-i2c-hm1092-Add-Himax-HM1092-mono-NIR-sensor-driver` | IR camera sensor driver (v5 by Ramshouriesh R); local additions: chip-ID log, the IR illuminator lit while streaming (`ir_led`), HFLIP/VFLIP, linear analogue gain. |
| `2563-media-qcom-camss-unpacked-Y10-and-S_FMT-following-the-pipeline` | CSID 680 unpacks RAW10 to 16-bit `Y10` on the RDI path; the video node adopts the routed size/format on S_FMT, so plain V4L2/OpenCV users work. |
| `2656-drm-bridge-aux-bridge-enable-runtime-PM` | The aux bridge (child of the QMP combo PHYs and Type-C muxes) sat in the PHY's power domain without runtime PM, so the GDSC never powered off. |
| `2570-power-supply-qcom_battmgr-Fix-disabling-the-charge-l` | Charge limit can be turned off again. |
| `2571-power-supply-qcom_battmgr-Report-capacity-on-X1E8010` | Reports battery capacity. |
| `2631-ASoC-qcom-q6dsp-lpass-clocks-set-drvdata-before-registering` | Fixes a NULL dereference in the q6dsp clock driver when the ADSP restarts. |
| `2633-pinctrl-qcom-save-and-restore-TLMM-across-hibernation` | Hibernation: saves and restores the TLMM pin configuration, which is lost in the power cycle. |
| `2634-serial-qcom-geni-redo-port-setup-after-hibernation-restore` | Hibernation: redoes the GENI UART setup (Bluetooth) after a restore. |
| `2636-irqchip-gic-v3-its-replay-mappings-on-resume` | Hibernation: replays the ITS device/collection/event mappings after a restore. |
| `2637-irqchip-gic-v3-its-preallocate-msi-map-device-tables` | Hibernation: allocates the ITS level-2 device-table pages for all msi-map devices at init. |
| `2638-irqchip-gic-v3-its-fixed-region-for-LPI-tables` | Hibernation: puts the LPI property/pending tables in a fixed reserved region, so the boot kernel and the restored kernel use the same addresses. |
| `2639-PM-hibernate-flush-disk-cache-after-writing-the-image` | Hibernation: flushes the disk cache after the image signature is written. |
| `2640-watchdog-sbsa_gwdt-sync-hardware-state-on-resume-restore` | Stops a userspace-started watchdog while the system is frozen and reprograms (or stops) it after a restore. Without it the machine resets about 30 s after a restore. |
| `2641-drm-msm-adreno-redo-one-time-setup-after-hibernation-restore` | Hibernation: reloads the zap shader and redoes the GMU RSC/PDC setup after a restore, so the GPU works again. |
| `2635-mailbox-qcom-ipcc-cpucp-re-enable-signals-after-hibernation-restore` | Hibernation: re-enables the IPCC/CPUCP mailbox signals after a restore. |
| `2642-irqchip-gic-v3-restore-distributor-state-after-hibernation` | Hibernation: saves and restores the GIC distributor's SPI enable/group/config/priority/routing state; the cold boot leaves the firmware's. |
| `2643-ASoC-codecs-wcd938x-remove-the-irq-domain-on-unbind` | Makes the WCD938x codec reloadable (its IRQ domain leaked on unbind). |
| `2644-soundwire-qcom-dispose-of-the-irq-mapping-on-remove` | Makes the SoundWire controller reloadable (stale IRQ mapping with the wrong type). |
| `2646-soundwire-qcom-disable-runtime-pm-on-remove` | Makes the SoundWire controller reloadable: runtime PM stayed enabled after remove and the next probe oopsed in `sdw_bus_exit_clk_stop()`. |
| `2648-ASoC-qcom-q6apm-complete-the-unmap-command-with-its-own-opcode` | Every q6apm memory unmap ran into a 5 s timeout (wrong opcode stored for the waiter); unbinding the sound card took 20 s. |
| `2649-clk-qcom-reprogram-the-DP-RCGs-after-hibernation-restore` | Hibernation: the DP pixel/link clock generators are reprogrammed from the cached rate after a restore. The firmware leaves the eDP pixel clock at twice the rate (one pixel per clock) and `clk_set_rate()` skipped the write, so the panel stayed black. |
| `2650-media-iris-reload-the-firmware-after-hibernation-restore` | Hibernation: the video codec reloads its firmware on the next open instead of failing until reboot. |
| `2651-reset-gpio-keep-the-reset-gpio-device-across-a-rebind-of-the-GPIO-provider` | The shared reset line of the two speaker amplifiers could not be bound again after the LPASS pin controller was rebound (ADSP restart, audio reload); the sound card then never came back. |
| `2652-pinctrl-qcom-spmi-gpio-restore-the-pads-after-hibernation` | Hibernation: restores PMIC GPIO pads Linux configured (the first USB-C retimer's supplies are switched by them). |
| `2653-spmi-pmic-arb-program-the-interrupt-types-again-after-hibernation` | Hibernation: programs the PMIC interrupt types again and re-enables the SPMI arbiter for unmasked (wakeup) interrupts after a restore; without it the power key can't wake a later s2idle. |
| `2654-irqchip-qcom-pdc-restore-the-configuration-after-hibernation` | Hibernation: restores the PDC (wake-up interrupt controller) configuration of the pins in use. |
| `2630-drm-msm-dpu-charge-the-core-clock-per-layer-mixer` | The MDP core clock is charged per layer mixer and wide planes are split across mixers, so the 2-mixer eDP mode runs at 172 MHz instead of 325 MHz. `msm.dpu_lm_split_clk` (default on, writable at runtime). |
| `2661`-`2667` (x1e-speakers 0001-0007) | DSP speaker protection with V/I feedback, by Kirill Mitrofanov ([justririll/x1e-speakers](https://github.com/justririll/x1e-speakers), commit 83c4f1f, GPL-2.0-only), carried verbatim: WSA884x V/I sense on both channels and a "SPKR VI" capture DAI (2661, 2662), S32_LE capture in q6apm-dai (2663), topology module-config blobs for every module with the size fix and one SET_CFG per param (2664, 2665; replaces our former 2632), module control links from topology tokens 277-280 (2666), SP_VI channel map [2,1,4,3] (2667). Their 0008/0009 (Windows gain, volume-limit bypass) are not used: the volume caps stay. No effect without a topology that uses them (the normal entry's Romulus topology has no blobs or links). |
| `2655-drm-msm-dp-EXPERIMENTAL-debugfs-force-hpd` | **Experiment:** `<DP connector>/force_hpd` in debugfs runs the HPD plug/unplug path by hand (HDMI bring-up without a cable event). |

## ffmpeg

| Patch | What it does |
|---|---|
| `ffmpeg/0001-avcodec-v4l2_buffers-copy-only-the-frame-rows-into-packed-buffers` | V4L2 m2m encode: copies only the frame's rows into a driver-padded buffer (Iris reports 1280x736 for 720p). Fixes the SIGSEGV of `h264_v4l2m2m`/`hevc_v4l2m2m` above 480p. Installed as the `ffmpeg` CLI by `nixos/iris.nix`. |

## Device tree

The DTB is built from the same tree and includes the upstream board patch plus
local fragments:

| Patch / fragment | What it does |
|---|---|
| `2512-arm64-dts-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI` | Base board description for both variants. |
| `2513-…-Enable-audio` | WSA884x speakers, WCD9385 codec, VA/DMIC microphones. |
| `2514-…-Enable-Iris` | Video codec with the Purwa firmware. |
| `2516-…-Enable-the-front-camera` | OV05C10 on CCI1/CSIPHY4. |
| `dts/aspire14-cpu-thermal.dtsi` | CPU passive cooling at 84 °C, hot at 100 °C. |
| `dts/aspire14-ec.dtsi` | Embedded controller at i2c5 0x70, IRQ gpio 66. |
| `dts/aspire14-ramoops.dtsi` | pstore/ramoops region. |
| `dts/aspire14-dmic.dtsi` | Lid microphone pair pins and power. |
| `dts/aspire14-battery.dtsi` | PMIC SDAM cells for the charge limit. |
| `dts/aspire14-lid-nowake.dtsi` | Lid switch reports state but is not a wake source. |
| `dts/aspire14-gic-lpi.dtsi` | Reserved 1 MiB region for the GIC LPI tables (hibernation, patch 2638). |

## Kernel configuration

`kernel/kernel-trim.nix` trims subsystems that cannot exist on this board (other
boards' sensors, CAN, NFC, legacy WAN, PCMCIA, DSI/SPI panels, unusual
filesystems) while keeping USB, Qualcomm, netfilter and containers/KVM.
