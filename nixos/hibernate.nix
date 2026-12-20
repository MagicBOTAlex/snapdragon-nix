# Hibernation (S4) support for the X1P42100 (Acer Aspire 14 AI). Opt-in:
#   snapdragon.hibernate.enable = true;
# The host still has to provide the swap space and the resume location
# (swapDevices, boot.resumeDevice, resume_offset for a swapfile).
#
# Between writing the image and restoring it the machine does a full cold
# boot; everything that keeps state in hardware or firmware is reset while the
# restored kernel still believes it is unchanged. The kernel side is handled
# by patches 2631/2633/2634/2636-2638 (modules/kernel.nix) and the fixed LPI
# table region (dts/aspire14-gic-lpi.dtsi). This module adds the parts that
# need the boot kernel (initrd) or userspace. Details: docs/hibernate.md.
{ config, lib, pkgs, ... }:
let
  cfg = config.snapdragon.hibernate;
in
{
  options.snapdragon.hibernate.enable = lib.mkEnableOption
    "hibernation (S4) support: initrd Wi-Fi host bring-up and pre/post-hibernate hooks";

  config = lib.mkIf cfg.enable {
    # Boot kernel: bring the Wi-Fi PCIe host (1c08000) up before resuming.
    # It waits for the WCN7850 power sequencer, normally a stage-2 module, and
    # the restored kernel assumes the host is powered (an unclocked DBI read
    # stalls the NoC and resets the SoC). Bounded wait (5 s), never blocks.
    # The clock controllers are in there as well: their PLL setup happens at
    # probe only and is lost in the cold boot, so the boot kernel has to redo
    # it for the restored kernel (dispcc and gpucc already are in the initrd
    # or built in; video and camera are not).
    boot.initrd.kernelModules = [
      "pwrseq_qcom_wcn" "pci_pwrctrl_pwrseq"
      "videocc_x1p42100" "camcc_x1p42100"
    ];
    boot.initrd.systemd.services.wait-wifi-pcie-host = {
      description = "Wait for the Wi-Fi PCIe host before hibernate resume";
      wantedBy = [ "systemd-hibernate-resume.service" ];
      before = [ "systemd-hibernate-resume.service" ];
      unitConfig.DefaultDependencies = false;
      serviceConfig.Type = "oneshot";
      script = ''
        for i in $(seq 50); do
          if [ -e /sys/bus/platform/devices/1c08000.pcie/driver ]; then
            echo "1c08000.pcie bound after $((i * 100)) ms"
            exit 0
          fi
          sleep 0.1
        done
        echo "1c08000.pcie not bound after 5 s, resuming anyway"
      '';
    };

    # Trace hardware (coresight): during the hibernate its runtime-PM callbacks
    # flood "qdss already disabled/unprepared" clock warnings and the SoC
    # resets mid image write or the kernel dies right after. A laptop has no
    # use for it. A blacklist alone is not enough: coresight_cti/_stm/_tmc/...
    # are autoloaded from DT and pull "coresight" in as a dependency, so make
    # loading the core module fail, which stops all of them.
    boot.blacklistedKernelModules = [ "coresight" ];
    boot.extraModprobeConfig = ''
      install coresight ${pkgs.coreutils}/bin/false
    '';

    systemd.services.hibernate-pre = {
      description = "Prepare devices for hibernation (Wi-Fi, Bluetooth, audio, DSP users)";
      wantedBy = [ "hibernate.target" ];
      before = [ "systemd-hibernate.service" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.kmod pkgs.kbd pkgs.systemd ];
      serviceConfig.Type = "oneshot";
      script = ''
        # GPU: with the compositor active, adreno's freeze times out waiting
        # for in-flight GPU work and the kernel aborts the hibernation
        # ("Timeout waiting for GPU to suspend", -EBUSY). Switching to another
        # VT deactivates the graphical session, so it stops rendering first.
        fgconsole > /run/hib-vt 2>/dev/null || echo 1 > /run/hib-vt
        chvt 2 && sleep 1 && echo "switched to VT 2 (from $(cat /run/hib-vt))"

        # Wi-Fi and Bluetooth (WCN7850): the firmware is gone after the cold
        # boot. Unload now, load again after resume (a normal first probe).
        modprobe -r ath12k_wifi7 ath12k && echo "ath12k unloaded" || echo "ath12k unload failed"
        modprobe -r hci_uart btqca && echo "hci_uart unloaded" || echo "hci_uart unload failed"

        # LPASS audio: its registers are only reachable while the ADSP runs,
        # and the ADSP is dead after the cold boot; any LPASS access then
        # stalls the bus and resets the SoC (runtime suspend of the SoundWire
        # masters right after resume). Unbind the audio stack so no LPASS
        # device is in the image. Audio stays off until the next boot.
        cd /sys/bus/platform/devices
        for d in sound audio-codec *.soundwire *.codec *.pinctrl; do
          [ -e "$d/driver" ] || continue
          drv=$(readlink -f "$d/driver")
          case "$(basename "$drv")" in
            x1e80100-tlmm) continue ;;   # the SoC TLMM, not LPASS
          esac
          # codec/macro drivers have no unbind attribute (suppress_bind_attrs);
          # their parents (soundwire, sound card) are unbound instead
          [ -e "$drv/unbind" ] || continue
          echo "$d" > "$drv/unbind" && echo "unbound $d ($(basename "$drv"))" \
            || echo "unbind $d failed"
        done

        # PMIC temperature alarms: after the cold boot their PMIC-side config
        # no longer matches the restored driver and the alarm interrupts
        # storm. Unbind now, re-probe after resume. Names go to /run (tmpfs,
        # part of the image).
        : > /run/hib-temp-alarm
        for d in /sys/bus/platform/drivers/spmi-temp-alarm/*/; do
          n=$(basename "$d")
          [ -e "/sys/bus/platform/devices/$n" ] || continue
          echo "$n" > /sys/bus/platform/drivers/spmi-temp-alarm/unbind \
            && echo "$n" >> /run/hib-temp-alarm && echo "unbound temp-alarm $n"
        done

        # Video codec (iris): its firmware and power state are gone after the cold
        # boot and its resume then fails over and over ("failed to resume").
        # Unbind it and probe it again after resume.
        : > /run/hib-rebind
        for d in aa00000.video-codec; do
          [ -e "/sys/bus/platform/devices/$d/driver" ] || continue
          drv=$(basename "$(readlink -f "/sys/bus/platform/devices/$d/driver")")
          echo "$d" > "/sys/bus/platform/drivers/$drv/unbind" \
            && echo "$drv $d" >> /run/hib-rebind && echo "unbound $d ($drv)"
        done

        # DSPs (ADSP: battery/charger, audio; CDSP: NPU) are reset by the cold
        # boot too and cannot be restarted after a restore yet. Requests to
        # them block for 10-20 s each (glink timeouts) and userspace piles up
        # behind that, so remove their pollers before the image is taken: the
        # NPU load publisher, the FastRPC channels and the battery driver.
        # They stay off until the next boot.
        systemctl stop npu-load.service 2>/dev/null && echo "stopped npu-load" || true
        for d in /sys/bus/rpmsg/devices/*fastrpc*; do
          [ -e "$d/driver" ] || continue
          basename "$d" > /sys/bus/rpmsg/drivers/qcom,fastrpc/unbind \
            && echo "unbound $(basename "$d")" || echo "unbind $(basename "$d") failed"
        done
        if [ -e /sys/bus/auxiliary/devices/pmic_glink.power-supply.0/driver ]; then
          echo pmic_glink.power-supply.0 > "$(readlink -f /sys/bus/auxiliary/devices/pmic_glink.power-supply.0/driver)/unbind" \
            && echo "unbound battmgr" || echo "unbind battmgr failed"
        fi
      '';
    };

    systemd.services.hibernate-post = {
      description = "Restore devices after hibernation (Wi-Fi, Bluetooth, sensors)";
      wantedBy = [ "hibernate.target" ];
      after = [ "systemd-hibernate.service" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.kmod pkgs.kbd ];
      serviceConfig.Type = "oneshot";
      script = ''
        if [ -s /run/hib-temp-alarm ]; then
          while read -r n; do
            echo "$n" > /sys/bus/platform/drivers/spmi-temp-alarm/bind \
              && echo "bound temp-alarm $n" || echo "bind temp-alarm $n failed"
          done < /run/hib-temp-alarm
        fi
        if [ -s /run/hib-rebind ]; then
          while read -r drv d; do
            echo "$d" > "/sys/bus/platform/drivers/$drv/bind" \
              && echo "bound $d ($drv)" || echo "bind $d ($drv) failed"
          done < /run/hib-rebind
        fi
        modprobe hci_uart && echo "hci_uart loaded" || echo "hci_uart load failed"
        modprobe ath12k_wifi7 && echo "ath12k loaded" || echo "ath12k load failed"

        vt=$(cat /run/hib-vt 2>/dev/null || echo 1)
        chvt "$vt" && echo "back on VT $vt"
      '';
    };
  };
}
