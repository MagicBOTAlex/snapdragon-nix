# The kernel patch series, in the order it is applied on top of Tokor0's
# kernel derivation (github.com/Tokor0/x1p42100-nixos, modules/x1p42100.nix,
# which brings his own drm-msm-dp-write-source-oui patch first) and Jens
# Glathe's linux_ms_dev_kit tree. Read by ../kernel/mk-kernel.nix; the groups
# are the feature switches of mkKernel and snapdragon.kernel.disabledPatchGroups
# (docs/patches.md).
#
# Fields:
#   name      the kernelPatches name. It ends up in the kernel derivation, so a
#             rename changes the kernel; keep it.
#   file      the patch.
#   group     the feature switch it belongs to (groups below).
#   where     "kernel": applied by mkKernel (../kernel/mk-kernel.nix).
#             "module:<package>": not in the kernel; the package rebuilds the
#             in-tree module out of tree with it (../kernel/replacement-module.nix)
#             and falls back to the stock module if it stops applying.
#   upstream  "local" unless the change is already in a released kernel.
#   dropWhen  when the entry can go.
#   why       what breaks without it.
#
# The order matters: later patches are made against the tree with the earlier
# ones applied, and the order is part of the derivation.
#
# None of these were in the linux-src tree (jg/ubuntu-qcom-x1e-7.3.3-jg-5) when
# this list was written, so every entry is "local".
{
  groups = [
    "dts"
    "camera"
    "display"
    "battery"
    "pinctrl"
    "usb-pm"
    "input"
    "audio"
    "audio-vi"
    "hibernate"
    "experimental"
    "diagnostic"
  ];

  kernel = [
    # The msm display and GPU patches (2621, 2626, 2630, 2655, 2624, and 2641
    # with the hibernation fixes) only touch drivers/gpu/drm/msm, which is a
    # module, so they are built into the msm replacement module (pkgs/msm),
    # not the kernel. 2649 also fixes the DP clocks for msm, but it changes
    # the clock core (clk-rcg2.c), which is built in, so it stays in the kernel.
    {
      name = "drm-msm-dp-edp-bpp";
      file = ./2621-drm-msm-dp-recompute-the-eDP-bpp-once-the-link-caps-are-known.patch;
      group = "display";
      where = "module:msm";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "eDP was driven at 6 bpc after boot, before the link caps were read.";
    }
    {
      name = "drm-msm-dpu-runtime-vtotal-vrr";
      file = ./2626-drm-msm-dpu-runtime-vtotal-vrr-prototype.patch;
      group = "display";
      where = "module:msm";
      upstream = "local";
      dropWhen = "msm gets runtime VRR in the kernel source";
      why = "Runtime interface vtotal update, driven by the CRTC VRR_ENABLED property.";
    }
    {
      name = "drm-msm-dpu-lm-split-clk";
      file = ./2630-drm-msm-dpu-charge-the-core-clock-per-layer-mixer.patch;
      group = "display";
      where = "module:msm";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "Core clock per layer mixer: the 2-mixer eDP mode runs the MDP at 172 MHz, not 325.";
    }

    {
      name = "asoc-audioreach-3ch-channel-map";
      file = ./2674-ASoC-qcom-audioreach-add-3-channel-default-channel-map.patch;
      group = "audio";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "audioreach_set_default_channel_mapping handles 3 channels upstream";
      why = "3-channel capture (the Acer's three internal mics) was rejected by the DSP with an empty channel map.";
    }

    # DSP speaker protection (SP + SP_VI with V/I feedback), patches by
    # Kirill Mitrofanov <kmitrqq@gmail.com> from justririll/x1e-speakers
    # (commit 83c4f1f, GPL-2.0-only; no Signed-off-by in the originals),
    # kept verbatim. 0005 supersedes our former 2632. 0008/0009 (DRE PA gain,
    # volume-limit bypass) are left out on purpose, so the gain caps stay;
    # 0010 is not needed while V/I runs at 48 kHz.
    # They only touch modular sound drivers, so they are built into the
    # qcom-audio replacement module (pkgs/qcom-audio), not the kernel.
    {
      name = "asoc-wsa884x-visense-2ch";
      file = ./2661-ASoC-codecs-wsa884x-enable-both-V-and-I-channels-of-.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "wsa884x VISENSE port: both channels (V and I).";
    }
    {
      name = "asoc-wsa884x-vi-capture-dai";
      file = ./2662-ASoC-codecs-wsa884x-add-V-I-sense-feedback-capture-D.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "wsa884x \"SPKR VI\" capture DAI with its own TX SoundWire stream.";
    }
    {
      name = "asoc-q6apm-dai-s32-capture";
      file = ./2663-ASoC-qcom-q6apm-dai-allow-S32_LE-capture.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "q6apm-dai: S32_LE capture (V and I packed in one 32-bit word).";
    }
    {
      name = "asoc-audioreach-module-cfg-any";
      file = ./2664-ASoC-qcom-audioreach-send-topology-module-config-to-.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "Topology module config blobs sent to every module (after the driver's params).";
    }
    {
      name = "asoc-audioreach-module-cfg-fix";
      file = ./2665-ASoC-qcom-topology-fix-module-config-blob-handling.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "Blob size fix (supersedes our 2632) and one SET_CFG per param.";
    }
    {
      name = "asoc-audioreach-ctrl-links";
      file = ./2666-ASoC-qcom-audioreach-add-module-control-links.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "Control links (SP_VI -> SP, intent 0x08001204) from topology tokens 277..280.";
    }
    {
      name = "asoc-audioreach-sp-vi-chmap";
      file = ./2667-ASoC-qcom-audioreach-fix-speaker-protection-VI-chann.patch;
      group = "audio-vi";
      where = "module:qcom-audio";
      upstream = "local";
      dropWhen = "x1e-speakers is in the kernel source";
      why = "SP_VI channel map [2,1,4,3] (Isense low half, Vsense high half).";
    }

    {
      name = "drm-msm-dp-force-hpd";
      file = ./2655-drm-msm-dp-EXPERIMENTAL-debugfs-force-hpd.patch;
      group = "experimental";
      where = "module:msm";
      upstream = "local";
      dropWhen = "HDMI output works without it";
      why = "EXPERIMENT: <DP connector>/force_hpd in debugfs, to train the HDMI bridge with no monitor.";
    }
    {
      name = "drm-msm-dp-edp-vrr-capable";
      file = ./2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range.patch;
      group = "display";
      where = "module:msm";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "The connector advertises the panel's 30-120 Hz range (vrr_capable).";
    }
    {
      name = "pinctrl-qcom-msm-group-bounds";
      file = ./2622-pinctrl-qcom-msm-bound-check-the-group-selector.patch;
      group = "pinctrl";
      where = "kernel";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "pinmux-pins oopsed on an out-of-range group selector.";
    }
    # The camera sensor drivers that used to sit here (2560 OV05C10, 2562
    # HM1092) are out-of-tree modules now: pkgs/ov05c10 and pkgs/hm1092.
    {
      name = "media-qcom-camss-x1p42100";
      file = ./2561-media-qcom-camss-Add-support-for-X1P42100-CAMSS.patch;
      group = "camera";
      where = "module:qcom-camss";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "CAMSS resources for this SoC.";
    }
    {
      name = "drm-bridge-aux-bridge-runtime-pm";
      file = ./2656-drm-bridge-aux-bridge-enable-runtime-PM.patch;
      group = "usb-pm";
      where = "module:aux-bridge";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "USB PHY power domains could never power off: the aux bridge child sat in them without runtime PM.";
    }
    {
      name = "media-qcom-camss-y10-unpacked";
      file = ./2563-media-qcom-camss-unpacked-Y10-and-S_FMT-following-the-pipeline.patch;
      group = "camera";
      where = "module:qcom-camss";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "IR camera as plain V4L2 Y10: CSID unpacks, S_FMT follows the pipeline.";
    }
    {
      name = "power-supply-qcom-battmgr-charge-control";
      file = ./2570-power-supply-qcom_battmgr-Fix-disabling-the-charge-l.patch;
      group = "battery";
      where = "module:qcom-battmgr";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "Charge limit can be turned off again; capacity is reported.";
    }
    {
      name = "power-supply-qcom-battmgr-x1e-capacity";
      file = ./2571-power-supply-qcom_battmgr-Report-capacity-on-X1E8010.patch;
      group = "battery";
      where = "module:qcom-battmgr";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "The capacity attribute exists, for tools that read it directly.";
    }
    {
      name = "power-supply-qcom-battmgr-padded-strings";
      file = ./2572-power-supply-qcom_battmgr-Handle-padded-Pascal-strings.patch;
      group = "battery";
      where = "module:qcom-battmgr";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "The battery's model name had a control character; udev dropped its events and upower's charge-limit match failed.";
    }
    {
      name = "power-supply-qcom-battmgr-online-and-full";
      file = ./2573-power-supply-qcom_battmgr-Notify-charger-supplies-of-online-changes-and-report-full-batteries.patch;
      group = "battery";
      where = "module:qcom-battmgr";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "Userspace was not told when the charger went online/offline, and a full battery on external power read as Not charging.";
    }
    {
      name = "power-supply-qcom-battmgr-frozen-capacity";
      file = ./2574-power-supply-qcom_battmgr-Recover-from-a-frozen-battery-capacity.patch;
      group = "battery";
      where = "module:qcom-battmgr";
      upstream = "local";
      dropWhen = "the ADSP battery firmware no longer returns a frozen capacity";
      why = "ADSP charger_pd can pin energy_now/capacity while charging; the driver integrates power until the firmware refreshes.";
    }
  ]
  # Hibernation (S4) fixes, see docs/hibernate.md. Each one is a no-op
  # outside hibernation except 2638, which only takes effect with the
  # linux,gic-lpi-tables reserved region from dts/aspire14-gic-lpi.dtso.
  # The audio ones (2631, 2643, 2644, 2646, 2648, 2651) make the sound stack
  # reloadable, which nixos/hibernate.nix relies on: it unloads audio around
  # the image. All but 2651 (the reset core, built in) are sound driver code
  # and go to the qcom-audio replacement module.
  # The name is the file name without .patch.
  ++ map
    (
      e:
      {
        name = e.stem;
        file = ./. + "/${e.stem}.patch";
        group = e.group or "hibernate";
        where = e.where or "kernel";
        upstream = "local";
        dropWhen = e.dropWhen or "in the kernel source";
        inherit (e) why;
      }
    )
    [
      {
        stem = "2631-ASoC-qcom-q6dsp-lpass-clocks-set-drvdata-before-registering";
        where = "module:qcom-audio";
        why = "NULL dereference in the q6dsp clock driver when the ADSP restarts.";
      }
      {
        stem = "2633-pinctrl-qcom-save-and-restore-TLMM-across-hibernation";
        why = "The TLMM pin configuration is lost in the power cycle.";
      }
      {
        stem = "2634-serial-qcom-geni-redo-port-setup-after-hibernation-restore";
        why = "The GENI UART (Bluetooth) is dead after a restore.";
      }
      # 2635 was one patch for both mailboxes. It is split by driver because
      # the IPCC is built in (its half has to be in the kernel) and the CPUCP
      # mailbox is a module (its half is a replacement module).
      {
        stem = "2635-mailbox-qcom-ipcc-re-enable-signals-after-hibernation-restore";
        why = "The IPCC mailbox signals stay off after a restore.";
      }
      {
        stem = "2635b-mailbox-qcom-cpucp-re-enable-channels-after-hibernation-restore";
        where = "module:qcom-cpucp-mbox";
        why = "The CPUCP mailbox channels stay off after a restore (SCMI times out).";
      }
      {
        stem = "2636-irqchip-gic-v3-its-replay-mappings-on-resume";
        why = "The ITS device/collection/event mappings are gone after a restore.";
      }
      {
        stem = "2637-irqchip-gic-v3-its-preallocate-msi-map-device-tables";
        why = "ITS level-2 device-table pages differ between the boot and the restored kernel.";
      }
      {
        stem = "2638-irqchip-gic-v3-its-fixed-region-for-LPI-tables";
        why = "The boot kernel and the restored kernel put the LPI tables at different addresses.";
      }
      {
        stem = "2639-PM-hibernate-flush-disk-cache-after-writing-the-image";
        why = "The image signature could still be in the disk cache at power-off.";
      }
      {
        stem = "2640-watchdog-sbsa_gwdt-sync-hardware-state-on-resume-restore";
        where = "module:sbsa-gwdt";
        why = "A userspace-started watchdog resets the machine about 30 s after a restore.";
      }
      {
        # msm is a module, so this goes to the msm replacement module.
        stem = "2641-drm-msm-adreno-redo-one-time-setup-after-hibernation-restore";
        where = "module:msm";
        why = "The GPU does not work after a restore (zap shader, GMU RSC/PDC).";
      }
      {
        stem = "2642-irqchip-gic-v3-restore-distributor-state-after-hibernation";
        why = "The cold boot leaves the firmware's GIC distributor state in place.";
      }
      {
        stem = "2643-ASoC-codecs-wcd938x-remove-the-irq-domain-on-unbind";
        where = "module:qcom-audio";
        why = "The WCD938x codec cannot be reloaded (IRQ domain leak).";
      }
      {
        stem = "2644-soundwire-qcom-dispose-of-the-irq-mapping-on-remove";
        where = "module:qcom-audio";
        why = "The SoundWire controller cannot be reloaded (stale IRQ mapping).";
      }
      {
        stem = "2646-soundwire-qcom-disable-runtime-pm-on-remove";
        where = "module:qcom-audio";
        why = "The next SoundWire probe oopses in sdw_bus_exit_clk_stop() after a remove.";
      }
      {
        stem = "2648-ASoC-qcom-q6apm-complete-the-unmap-command-with-its-own-opcode";
        where = "module:qcom-audio";
        why = "Every q6apm unmap waits for a 5 s timeout; unbinding the card took 20 s.";
      }
      {
        stem = "2649-clk-qcom-reprogram-the-DP-RCGs-after-hibernation-restore";
        why = "The panel stays black after a restore (eDP pixel clock left at twice the rate).";
      }
      {
        stem = "2650-media-iris-reload-the-firmware-after-hibernation-restore";
        where = "module:qcom-iris";
        why = "The video codec fails until reboot after a restore.";
      }
      {
        stem = "2672-media-iris-drop-the-firmware-IOMMU-mapping-on-hibernation-restore";
        where = "module:qcom-iris";
        why = "EL2 (no TZ): the firmware reload after a restore failed with -EEXIST on the old IOMMU mapping.";
      }
      {
        stem = "2651-reset-gpio-keep-the-reset-gpio-device-across-a-rebind-of-the-GPIO-provider";
        why = "The speaker amplifiers' shared reset line cannot be bound again; the sound card never comes back.";
      }
      {
        stem = "2652-pinctrl-qcom-spmi-gpio-restore-the-pads-after-hibernation";
        why = "PMIC GPIO pads (the first USB-C retimer's supplies) are lost after a restore.";
      }
      {
        stem = "2653-spmi-pmic-arb-program-the-interrupt-types-again-after-hibernation";
        why = "After a restore the power key cannot wake a later s2idle.";
      }
      {
        stem = "2654-irqchip-qcom-pdc-restore-the-configuration-after-hibernation";
        why = "The PDC wake-up interrupt configuration is lost after a restore.";
      }
      {
        stem = "2670-iommu-arm-smmu-v3-program-the-SMMU-again-after-hibernation-restore";
        why = "EL2: the PCIe SMMU keeps the boot kernel's tables after a restore, so every NVMe command times out.";
      }
      {
        stem = "2671-PM-hibernate-write-the-signature-reset-through-the-disk-cache";
        why = "The signature reset at load time could stay in the NVMe cache, so a failed restore came back on every power cycle.";
      }
      {
        stem = "2673-arm64-hibernate-refuse-an-image-saved-at-another-exception-level";
        why = "The EL1 and EL2 entries share a kernel; an image could be restored at the other exception level.";
      }
      {
        stem = "2660-input-pm8941-pwrkey-skip-release-only-glitch";
        where = "module:pm8941-pwrkey";
        group = "input";
        why = "The Fn key's glitch on KPDPWR became a synthetic power-key press and powered the machine off (needs dts/aspire14-pwrkey-quirk.dtso).";
      }
    ]
    ++ [
      {
        name = "remoteproc-q6v5-pas-allow-pas-at-el2-on-x1p42100";
        file = ./2661-remoteproc-q6v5-pas-allow-PAS-at-EL2-on-x1p42100.patch;
        group = "experimental";
        where = "kernel";
        upstream = "local";
        dropWhen = "qcom,x1p42100 is in el2_pas_capable_compats upstream";
        why = "EL2 only: provides the PAS path (compat list, EL2 SHM bridge, QDSP6SS RST_EVB and the Gunyah bring-up sequence) plus a qcom,el2-attach-only root opt-out. The shipped EL2 DTB uses the opt-out (attach-only, the configuration that boots); the PAS path is described in docs/el2.md.";
      }
      {
        name = "pmdomain-rpmhpd-keep-uefi-corners-at-el2";
        file = ./2663-pmdomain-rpmhpd-keep-uefi-corners-at-el2.patch;
        group = "experimental";
        where = "kernel";
        upstream = "local";
        dropWhen = "the EL2 DSP corner vote is handled elsewhere";
        why = "EL2 attach-only: rpmhpd_sync_state() drops cx/mxc/nsp to corner 0 because Linux has no consumer, pulling the floor from under the already-running CDSP (sleep_statsi.c:537). The DT property qcom,keep-uefi-corners preserves the corners UEFI/qebspil voted.";
      }
      {
        name = "remoteproc-q6v5-skip-handover-irq-on-attach";
        file = ./2662-remoteproc-q6v5-skip-handover-irq-on-attach.patch;
        group = "experimental";
        where = "kernel";
        upstream = "local";
        dropWhen = "upstream q6v5 no longer arms the handover IRQ when attaching";
        why = "EL2 attach-only: keep serving the DSP handover event (the CDSP needs it to bring up glink/fastrpc) but do not drop the ICC vote the attach path took (qcom_pas_handover() is skipped at EL2). Removes the sleep_statsi.c:537 late-wake trigger.";
      }
      {
        name = "remoteproc-q6v5-pas-let-broken-reset-select-attach-at-el2";
        file = ./2668-remoteproc-q6v5-pas-let-broken-reset-select-attach-at.patch;
        group = "experimental";
        where = "kernel";
        upstream = "local";
        dropWhen = "the per-DSP attach/PAS split is handled upstream";
        why = "EL2 CDSP experiment: qcom,broken-reset selects the attach path even on an EL2 PAS-capable machine, so the ADSP stays attach-only while the CDSP is started by Linux with PAS after qebspil has done the Gunyah clock/rail bring-up. Without it the driver refuses to probe the ADSP (broken-reset set) or forces PAS on both.";
      }
      {
        name = "remoteproc-q6v5-pas-restart-qebspil-image-via-mmio";
        file = ./2669-remoteproc-q6v5-pas-restart-qebspil-image-via-mmio.patch;
        group = "experimental";
        where = "kernel";
        upstream = "local";
        dropWhen = "the CDSP can be started by Linux at EL2 without the firmware-only clock gate";
        why = "EL2 CDSP experiment: reset the qebspil-authenticated image from the attach path with posted QDSP6SS writes (QDSP6SS_RESET -> RST_EVB -> clock branch), so the DSP boot-completion wake happens after fastrpc is up instead of ~5 s after UEFI started it. No second auth, so the QDSP6SS block is not gated and the ClockEnable read cannot hang the NoC.";
      }
      {
        name = "soundwire-qcom-disable-the-interrupt-before-gating-the-clock";
        file = ./2675-soundwire-qcom-disable-the-interrupt-before-gating-the-clock.patch;
        group = "audio";
        where = "module:qcom-audio";
        upstream = "6c067677192f (soundwire, merged 2026-10)";
        dropWhen = "the linux-src tree has commit 6c067677192f";
        why = "swrm_runtime_suspend() gated hclk while the clock-stop interrupt thread could still touch the controller; disable the interrupt before gating the clock and re-enable it once the clock is back.";
      }
      {
        name = "soundwire-qcom-wait-for-frame-gen-stop-before-gating-clock";
        file = ./2676-soundwire-qcom-wait-for-frame-gen-stop-before-gating-clock.patch;
        group = "audio";
        where = "module:qcom-audio";
        upstream = "local";
        dropWhen = "in the kernel source";
        why = "swrm_runtime_suspend() gated hclk (the SoundWire clock on x1e80100) right after the ClockStopNow broadcast while the controller's frame generator was still enabled (link status 0x4009/0x88001 instead of 0x110000), cutting the last frames. Slaves then reported parity errors or detached (WSA884x sdw:1, WCD938x sdw:2), and the next clock-stop exit failed with SWR bus clash / AUTO_ENUM_FAILED; spkr-vi-feedback saw lost V/I and toggled the card profile for 5 s. Wait for FRAME_GEN_ENABLED to clear before gating the clock (32/32 idle/play cycles clean vs repeated failures without it).";
      }
    ];

  # Patches in this directory that are not in the kernel build, for reference.
  # mkKernel does not read this list.
  notInKernel = [
    {
      file = ./2510-dt-bindings-arm-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI.patch;
      group = "dts";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "Board bindings (Birk Skyum). Only needed for an upstream submission; the DTB build does not check bindings.";
    }
    {
      file = ./2511-firmware-qcom-scm-Allow-QSEECOM-on-the-Acer-Aspire-14-AI-and-16-AI.patch;
      group = "dts";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "QSEECOM (UEFI variables) on these boards (Birk Skyum). Not applied: never run with QSEECOM here.";
    }
    {
      file = ./2620-drm-msm-a6xx-EXPERIMENTAL-enable-IFPC-on-Adreno-X1-45.patch;
      group = "experimental";
      upstream = "local";
      dropWhen = "IFPC for X1-45 is in the kernel source, or the experiment is abandoned";
      why = "Not applied: IFPC on X1-45 was only tried in a one-shot kernel.";
    }
    {
      file = ./2623-drm-panel-edp-Add-CSW-MNE007QS3-A.patch;
      group = "display";
      upstream = "local";
      dropWhen = "in the kernel source";
      why = "Not applied: the panel works with the conservative fallback timings.";
    }
    {
      file = ./2625-drm-msm-dp-EXPERIMENTAL-static-low-refresh-modes-for-eDP.patch;
      group = "experimental";
      upstream = "local";
      dropWhen = "runtime VRR (2626) covers it";
      why = "Not applied: static low-refresh modes, superseded by 2624/2626; does not apply to the current linux-src.";
    }
    {
      file = ./2627-pm-hibernate-skip-device-pm-diagnostic.patch;
      group = "diagnostic";
      upstream = "local";
      dropWhen = "never needed again";
      why = "Not applied: hib_skip_dev_pm keeps the console alive while the image is written.";
    }
    {
      file = ./2628-pm-hibernate-restore-path-tracing-diagnostic.patch;
      group = "diagnostic";
      upstream = "local";
      dropWhen = "never needed again";
      why = "Not applied: framebuffer bars and HIB markers along the restore path.";
    }
    {
      file = ./2629-PCI-qcom-power-the-host-fully-down-for-hibernation.patch;
      group = "hibernate";
      upstream = "local";
      dropWhen = "hibernation works without it (it does today)";
      why = "Not applied: forced PCIe power-down for freeze; unused since the other fixes.";
    }
  ];
}
