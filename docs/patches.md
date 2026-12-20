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
