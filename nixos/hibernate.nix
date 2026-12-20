# Hibernation (S4) support for the X1P42100 (Acer Aspire 14 AI). Opt-in:
#   snapdragon.hibernate.enable = true;
# The host still has to provide the swap space and the resume location
# (swapDevices, boot.resumeDevice, resume_offset for a swapfile).
#
# Between writing the image and restoring it the machine does a full cold
# boot; everything that keeps state in hardware or firmware is reset while the
# restored kernel still believes it is unchanged. The kernel side is handled
# by patches 2631-2654 (patches/series.nix) and the fixed LPI table region
# (dts/aspire14-gic-lpi.dtso). This module adds the parts that
# need the boot kernel (initrd) or userspace. Details: docs/hibernate.md.
{ config, lib, pkgs, ... }:
let
  cfg = config.snapdragon.hibernate;
  # The audio stack, top (machine driver) first. All of it is unloaded before
  # the ADSP is stopped (patches 2643/2644 make these modules reloadable).
  audioModules = [
    "snd_soc_x1e80100"
    "snd_soc_wsa884x" "snd_soc_wcd938x" "snd_soc_wcd938x_sdw"
    "snd_soc_lpass_va_macro" "snd_soc_lpass_tx_macro" "snd_soc_lpass_rx_macro" "snd_soc_lpass_wsa_macro"
    "soundwire_qcom" "pinctrl_sm8550_lpass_lpi"
    "q6apm_lpass_dais" "q6apm_dai" "q6prm_clocks" "q6prm" "snd_q6apm"
  ];
in
{
  options.snapdragon.hibernate.enable = lib.mkEnableOption
    "hibernation (S4) support: initrd Wi-Fi host bring-up and pre/post-hibernate hooks";

  config = lib.mkIf cfg.enable {
    # Suspend-then-hibernate is one systemd-sleep run, so hibernate.target and
    # the units above never fire for it. Without the hooks the image keeps the
    # ADSP/CDSP running; after the cold boot the firmware-started ADSP opens
    # its glink channels again into the restored kernel's channel table
    # ("Unable to insert channel into rcid list", duplicate rpmsg devices) and
    # battmgr/TAD calls time out. systemd-sleep passes the current step in
    # SYSTEMD_SLEEP_ACTION, so run the units only around the hibernate step:
    # the devices stay up during the s2idle part. The post hook also runs when
    # the hibernate step fails (systemd then suspends again).
    environment.etc."systemd/system-sleep/snapdragon-hibernate".source =
      pkgs.writeShellScript "snapdragon-hibernate-sleep-hook" ''
        [ "$2" = suspend-then-hibernate ] && [ "$SYSTEMD_SLEEP_ACTION" = hibernate ] || exit 0
        case "$1" in
          pre)  exec ${pkgs.systemd}/bin/systemctl start hibernate-pre.service ;;
          post) exec ${pkgs.systemd}/bin/systemctl start hibernate-post.service ;;
        esac
      '';
    # systemd-sleep freezes user.slice before it runs the hooks. The pre unit
    # unbinds the sound card, which waits in snd_card_disconnect_sync() until
    # every PCM is closed, and a frozen PipeWire never closes them. Keep user
    # sessions running for suspend-then-hibernate (plain hibernate runs the
    # pre unit before the freeze, so it is not affected).
    systemd.services.systemd-suspend-then-hibernate.environment.SYSTEMD_SLEEP_FREEZE_USER_SESSIONS = "0";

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
      description = "Prepare devices for hibernation (Wi-Fi, Bluetooth, audio, DSPs)";
      # Plain hibernate and hybrid-sleep: run before systemd-sleep starts (and
      # before it freezes user.slice). Suspend-then-hibernate: started by the
      # system-sleep hook below, right before its hibernate step.
      wantedBy = [ "hibernate.target" "hybrid-sleep.target" ];
      before = [ "systemd-hibernate.service" "systemd-hybrid-sleep.service" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.kmod pkgs.kbd pkgs.systemd pkgs.gnugrep ];
      serviceConfig.Type = "oneshot";
      script = ''
        log() { echo "$*"; echo "hibernate-pre: $*" > /dev/kmsg; }

        # Hardware watchdog: the driver stops it at freeze and starts it
        # again at thaw, right after the snapshot. Writing the image (and,
        # for test_resume, reading it back) then runs with userspace frozen,
        # so systemd cannot ping it. The APSS watchdog used at EL2 (qcom_wdt)
        # has a 32 s maximum, and a large image takes longer: it reset the
        # machine in the middle of a test_resume (2026-12-07). Stop systemd's
        # runtime watchdog for the hibernation; hibernate-post re-arms it.
        busctl get-property org.freedesktop.systemd1 /org/freedesktop/systemd1 \
          org.freedesktop.systemd1.Manager RuntimeWatchdogUSec | cut -d' ' -f2 > /run/hib-watchdog
        if [ "$(cat /run/hib-watchdog)" != 0 ]; then
          busctl set-property org.freedesktop.systemd1 /org/freedesktop/systemd1 \
            org.freedesktop.systemd1.Manager RuntimeWatchdogUSec t 0 \
            && log "runtime watchdog off (was $(cat /run/hib-watchdog) us)"
        fi

        # GPU: with the compositor active, adreno's freeze times out waiting
        # for in-flight GPU work and the kernel aborts the hibernation
        # ("Timeout waiting for GPU to suspend", -EBUSY). Switching to another
        # VT deactivates the graphical session, so it stops rendering first.
        fgconsole > /run/hib-vt 2>/dev/null || echo 1 > /run/hib-vt
        chvt 2 && sleep 1 && log "switched to VT 2 (from $(cat /run/hib-vt))"

        # Wi-Fi and Bluetooth (WCN7850): the firmware is gone after the cold
        # boot. Unload now, load again after resume (a normal first probe).
        modprobe -r ath12k_wifi7 ath12k && log "ath12k unloaded" || log "ath12k unload failed"
        modprobe -r hci_uart btqca && log "hci_uart unloaded" || log "hci_uart unload failed"

        # Video codec (iris): left alone. Unbinding it can deadlock against
        # its own interrupt thread (iris driver bug), which hangs the
        # hibernation; patch 2650 reloads its firmware after a restore.

        # DSP users: the NPU load publisher talks to the CDSP over FastRPC.
        systemctl stop npu-load.service 2>/dev/null && log "stopped npu-load" || true

        # Audio: the LPASS codec macros take their clocks from the ADSP, so
        # the whole audio stack has to be gone before the ADSP is stopped
        # (several of these drivers cannot be unbound through sysfs). Unbind
        # the card first (closes userspace's PCMs), then unload the modules;
        # repeated passes sort out the dependency order.
        d=/sys/bus/platform/devices/sound
        [ -e $d/driver ] && echo sound > "$(readlink -f $d/driver)/unbind" && log "sound card unbound"
        : > /run/hib-audio
        for m in ${lib.concatStringsSep " " audioModules}; do
          grep -q "^$m " /proc/modules && echo "$m" >> /run/hib-audio
        done
        for pass in 1 2 3 4 5 6; do
          left=""
          while read -r m; do
            grep -q "^$m " /proc/modules || continue
            rmmod "$m" 2>/dev/null || left="$left $m"
          done < /run/hib-audio
          [ -z "$left" ] && break
          sleep 1
        done
        log "audio modules unloaded: $(wc -l < /run/hib-audio), still loaded:''${left:- none}"

        # DSPs (ADSP: audio, battery/charger, USB-C; CDSP: NPU) do not survive
        # the cold boot. Stop them cleanly so the image holds them as
        # "offline"; hibernate-post starts them again. The ADSP is only
        # stopped once nothing from the audio stack is left.
        : > /run/hib-rproc
        # The DSPs this system has (at EL2 the CDSP node is disabled), so
        # hibernate-post waits only for those.
        cat /sys/class/remoteproc/remoteproc*/name > /run/hib-dsps 2>/dev/null || true
        for r in /sys/class/remoteproc/remoteproc*; do
          name=$(cat $r/name)
          [ "$(cat $r/state)" = running ] || continue
          if [ "$name" = adsp ] && [ -n "$left" ]; then
            log "not stopping adsp: audio stack still loaded"; continue
          fi
          echo stop > $r/state && echo "$r" >> /run/hib-rproc && log "$name stopped"
        done

        # SMP2P (the DSP handshake bits) lives in SMEM, which the boot
        # firmware rebuilds on every cold boot: after a restore our SMP2P items
        # are gone and a DSP's "ready" never arrives (start times out). Unbind
        # the SMP2P devices (the remoteprocs, their consumers, go with them);
        # hibernate-post binds them again, which allocates fresh items and
        # re-probes the remoteprocs, which then boot.
        : > /run/hib-smp2p
        for s in smp2p-adsp smp2p-cdsp; do
          [ -e /sys/bus/platform/devices/$s/driver ] || continue
          echo $s > /sys/bus/platform/drivers/qcom_smp2p/unbind && echo $s >> /run/hib-smp2p && log "unbound $s"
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
            && echo "$n" >> /run/hib-temp-alarm
        done
        log "temp-alarm unbound: $(wc -l < /run/hib-temp-alarm)"

      '';
    };

    systemd.services.hibernate-post = {
      description = "Restore devices after hibernation (DSPs, audio, Wi-Fi, Bluetooth, sensors)";
      wantedBy = [ "hibernate.target" "hybrid-sleep.target" ];
      after = [ "systemd-hibernate.service" "systemd-hybrid-sleep.service" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.kmod pkgs.kbd pkgs.systemd pkgs.util-linux pkgs.gawk pkgs.gnused pkgs.gnugrep ];
      serviceConfig.Type = "oneshot";
      script = ''
        log() { echo "$*"; echo "hibernate-post: $*" > /dev/kmsg; }

        w=$(cat /run/hib-watchdog 2>/dev/null || echo 0)
        if [ "$w" != 0 ]; then
          busctl set-property org.freedesktop.systemd1 /org/freedesktop/systemd1 \
            org.freedesktop.systemd1.Manager RuntimeWatchdogUSec t "$w" \
            && log "runtime watchdog back on ($w us)"
        fi

        if [ -s /run/hib-temp-alarm ]; then
          while read -r n; do
            echo "$n" > /sys/bus/platform/drivers/spmi-temp-alarm/bind || log "bind temp-alarm $n failed"
          done < /run/hib-temp-alarm
          log "temp-alarm rebound"
        fi

        # DSPs: bind SMP2P again (fresh SMEM items); the remoteprocs re-probe
        # as its consumers and boot by themselves. Start any that did not.
        while read -r sdev; do
          echo $sdev > /sys/bus/platform/drivers/qcom_smp2p/bind && log "bound $sdev" || log "bind $sdev failed"
        done < /run/hib-smp2p
        for name in $(cat /run/hib-dsps 2>/dev/null || echo adsp cdsp); do
          st=missing
          for i in $(seq 40); do
            for r in /sys/class/remoteproc/remoteproc*; do
              [ "$(cat $r/name 2>/dev/null)" = "$name" ] || continue
              st=$(cat $r/state)
              [ "$st" = offline ] && [ "$i" = 20 ] && { echo start > $r/state || true; }
            done
            # EL2 attach-only DSPs (nixos/el2.nix) come back "attached".
            [ "$st" = running ] || [ "$st" = attached ] && break
            sleep 0.5
          done
          log "$name: $st"
        done

        # Audio stack back (reverse of the unload order); the card binds once
        # the ADSP services are up.
        if [ -s /run/hib-audio ]; then
          reload_audio_modules() {
            tac /run/hib-audio | while read -r m; do modprobe "$m" || log "modprobe $m failed"; done
            log "audio modules loaded"
          }

          # The card went away under the users' PipeWire (the unbind in
          # hibernate-pre) and came back as a new device. PipeWire does not
          # always recover: WirePlumber saves "off" as the card's profile
          # (no sinks, also after later reboots), or PipeWire keeps streams
          # on the vanished PCMs and stops answering ("Protocol error").
          # Both seen with suspend-then-hibernate, where user sessions keep
          # running through the hooks. Once the card is back, drop a saved
          # "off" and restart each logged-in user's audio stack.
          restart_audio_stacks() {
            for d in /run/user/*; do
              uid=''${d##*/}
              user=$(awk -F: -v u="$uid" '$3 == u { print $1 }' /etc/passwd)
              home=$(awk -F: -v u="$uid" '$3 == u { print $6 }' /etc/passwd)
              [ -n "$user" ] || continue
              systemctl --user -M "$user@" is-active --quiet pipewire.service || continue
              f=$home/.local/state/wireplumber/default-profile
              if [ -f "$f" ] && grep -q '^alsa_card\..*=off$' "$f"; then
                runuser -u "$user" -- sed -i '/^alsa_card\..*=off$/d' "$f"
                log "dropped the saved 'off' card profile of $user"
              fi
              systemctl --user -M "$user@" restart pipewire.service pipewire-pulse.service wireplumber.service \
                && log "audio stack restarted for $user"
            done
          }

          reload_audio_modules
          for i in $(seq 50); do [ -e /sys/class/sound/card0 ] && break; sleep 0.2; done
          restart_audio_stacks

          # The WSA884x amps sometimes never attach on the resume-time reload
          # (SoundWire enumeration races the freshly booted ADSP): card and
          # sinks look fine, but the speakers stay silent with the amps
          # UNATTACHED and spkr-vi-feedback mutes after its V/I timeout. A
          # second unload/load cycle once the ADSP has settled re-enumerates
          # them (seen 2026-12-10; fixed live by re-running the cycle).
          amps_attached() {
            for s in /sys/bus/soundwire/devices/sdw:1:*/status; do
              [ "$(cat "$s" 2>/dev/null)" = Attached ] || return 1
            done
            return 0
          }
          for i in $(seq 25); do amps_attached && break; sleep 0.4; done
          if ! amps_attached; then
            log "WSA amps unattached after resume reload, retrying audio modules"
            for d in /run/user/*; do
              uid=''${d##*/}
              user=$(awk -F: -v u="$uid" '$3 == u { print $1 }' /etc/passwd)
              [ -n "$user" ] || continue
              systemctl --user -M "$user@" stop pipewire.service pipewire-pulse.service wireplumber.service 2>/dev/null || true
            done
            while read -r m; do modprobe -r "$m" || log "modprobe -r $m failed (busy is ok)"; done < /run/hib-audio
            sleep 1
            reload_audio_modules
            for i in $(seq 50); do [ -e /sys/class/sound/card0 ] && break; sleep 0.2; done
            restart_audio_stacks
            for i in $(seq 25); do amps_attached && break; sleep 0.4; done
            if amps_attached; then
              log "WSA amps attached after second reload"
            else
              log "WARNING: WSA amps still unattached after second reload"
            fi
          fi
        fi

        modprobe hci_uart && log "hci_uart loaded" || log "hci_uart load failed"
        modprobe ath12k_wifi7 && log "ath12k loaded" || log "ath12k load failed"

        vt=$(cat /run/hib-vt 2>/dev/null || echo 1)
        chvt "$vt" && log "back on VT $vt"

        # NPU load publisher (needs the CDSP)
        systemctl start --no-block npu-load.service 2>/dev/null || true
      '';
    };
  };
}
