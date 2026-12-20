# Suspend (s2idle) defaults + crash-log persistence (ramoops -> systemd-pstore).
# Findings, the DT side (x1p-sleep.dtbo, ramoops node) and the remote test plan:
# notes/suspend.md.
{ pkgs, ... }:
let
  # Must match dts/aspire14-ramoops.dtso.
  ramoopsBase = "0x900000000";
  ramoopsEnd = "0x9000fffff";
in
{
  # The firmware (FADT LOW_POWER_S0_IDLE, no S3) only does modern standby, but PSCI
  # offers SYSTEM_SUSPEND, so the kernel currently shows "s2idle [deep]" and
  # `systemctl suspend` would take the untested PSCI SYSTEM_SUSPEND path under Gunyah.
  # The x1p-sleep overlay (CL5 as genpd system-state -> DRIPS) works through s2idle.
  boot.kernelParams = [ "mem_sleep_default=s2idle" ];

  # ramoops (CONFIG_PSTORE_RAM=m). Not autoloaded by udev: the DT reservation is only
  # safe to use if it actually succeeded. With KASLR the EFI stub may (rarely, ~0.2 %
  # per boot) place the kernel image over 0x9_0000_0000; the no-map reservation then
  # fails with -EBUSY, but the ramoops platform device is created anyway and the driver
  # would zero "its" buffer, i.e. live kernel memory. So load it only when the range is
  # a hole in /proc/iomem (no-map succeeded), before systemd-pstore archives /sys/fs/pstore.
  boot.blacklistedKernelModules = [ "ramoops" ];

  systemd.services.ramoops-load = {
    description = "Load ramoops if its DT reservation succeeded";
    wantedBy = [ "sysinit.target" ];
    before = [ "systemd-pstore.service" "sysinit.target" ];
    wants = [ "systemd-pstore.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.kmod pkgs.gawk ];
    script = ''
      base=$((${ramoopsBase})); end=$((${ramoopsEnd}))
      if [ ! -e /proc/device-tree/reserved-memory/ramoops@900000000 ]; then
        echo "no ramoops node in the DT, skipping"; exit 0
      fi
      # A successful no-map reservation turns the range into a hole (or a top-level
      # "reserved" entry) in /proc/iomem. Any other resource overlapping it (System RAM,
      # Kernel code/data) means the reservation did not take effect.
      clash=0
      while IFS=- read -r s e; do
        s=$((0x$s)); e=$((0x$e))
        if [ "$s" -le "$end" ] && [ "$e" -ge "$base" ]; then clash=1; fi
      done < <(awk -F' : ' '{ sub(/^ +/, "", $1) } $2 != "reserved" { print $1 }' /proc/iomem)
      if [ "$clash" = 1 ]; then
        echo "ramoops range ${ramoopsBase}..${ramoopsEnd} overlaps an iomem resource (reservation failed, KASLR?), not loading ramoops" >&2
        exit 0
      fi
      modprobe ramoops
    '';
  };

  # systemd-pstore (enabled by NixOS, WantedBy=sysinit.target) copies /sys/fs/pstore to
  # /var/lib/systemd/pstore/<timestamp>/ and deletes the pstore entries (which frees the
  # ramoops records for the next crash). These are systemd's defaults, made explicit.
  environment.etc."systemd/pstore.conf.d/50-aspire.conf".text = ''
    [PStore]
    Storage=external
    Unlink=yes
  '';
  systemd.services.systemd-pstore = {
    after = [ "ramoops-load.service" ];
  };

  # The SD card reader's USB controller (usb_2, a200000.usb, Realtek RTS5176E) woke the laptop
  # ~2 s into every s2idle while a card was inserted (wake IRQ dp_hs_phy_irq, PDC 50). A card
  # reader shouldn't be a wake source. Measured 2026-12-03, notes/suspend.md.
  # (a udev "add" rule doesn't work: the platform device exists before udevd starts)
  # The tmpfiles write alone is racy: when dwc3-qcom probes after tmpfiles-setup, its probe
  # sets wakeup back to enabled (seen 2026-12-06: enabled at runtime, a suspend-then-hibernate
  # woke after 0.2 s from PDC 50 and never reached the hibernate step). The "bind" uevent comes
  # after probe, so the udev rule wins whichever order they run in.
  systemd.tmpfiles.rules = [ "w /sys/bus/platform/devices/a200000.usb/power/wakeup - - - - disabled" ];

  # Timed wake from s2idle: rtc-pm8xxx has no alarm (the ADSP owns it), so systemd refuses
  # suspend-then-hibernate ("Sleep verb ... not supported": no CLOCK_BOOTTIME_ALARM) and rtcwake
  # fails. rtc-cntp (pkgs/rtc-cntp) puts an RTC alarm on the CPU's physical timer, which wakes
  # s2idle; alarmtimer adopts it.
  #
  # Power-on at a set time from poweroff or hibernation: rtc-tad (pkgs/rtc-tad) arms the ADSP
  # battery manager's time-and-alarm timers over pmic_glink, which survive power-off and switch
  # the laptop on. It cannot wake s2idle, so it registers after rtc-cntp and alarmtimer keeps
  # rtc-cntp. Use: rtcwake -d rtc2 -m off|disk -s SECONDS.
  boot.kernelModules = [ "rtc-cntp" "rtc-tad" ];
  services.udev.extraRules = ''
    ACTION=="bind", SUBSYSTEM=="platform", KERNEL=="a200000.usb", ATTR{power/wakeup}="disabled"
  '';
}
