# Hardware watchdog + panic policy so botsnap recovers by itself from hard hangs.
#
# The watchdog is the SBSA generic watchdog at 0x1c840000/0x1c850000
# (hamoa.dtsi `sbsa_watchdog`, SPI 0), which Gunyah emulates for the Linux
# VM. sbsa_gwdt is a module (CONFIG_ARM_SBSA_WATCHDOG=m, kernel/mk-kernel.nix,
# so its patch can live in a replacement module); udev loads it from the DT
# node and it binds as /dev/watchdog0 ("SBSA Generic Watchdog", 19.2 MHz,
# single-stage action=0). The firmware leaves it stopped, and systemd opens
# the device once it appears. No DT change is needed.
{ lib, ... }:
{
  # systemd PID 1 arms /dev/watchdog0 and pets it every runtimeTime/2.
  # If the kernel wedges (or PID 1 itself hangs), nobody pets the watchdog,
  # WS1 fires, and Gunyah/firmware resets the SoC. The single-stage sbsa_gwdt
  # programs WOR = timeout/2, so the reset comes at ~runtimeTime after the last pet.
  # 30 s is well under the 32-bit WOR limit (~223 s, x2 in single-stage mode).
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    # Armed by systemd-shutdown during reboot/poweroff so a hang there also
    # recovers. 10min is systemd's default, made explicit here.
    RebootWatchdogSec = "10min";
    # kexec into a crash kernel isn't set up. Keep it off.
    KExecWatchdogSec = "off";
  };

  # panic=10 on the command line so it applies before systemd-sysctl runs
  # (initrd / early-boot panics as well).
  boot.kernelParams = [ "panic=10" ];

  boot.kernel.sysctl = {
    # Reboot 10 s after a panic (PSCI SYSTEM_RESET via the normal restart path).
    # If that restart fails, the hardware watchdog above still fires, because
    # nothing pets it once the kernel has panicked.
    "kernel.panic" = 10;

    # Driver bring-up: an oops in process context usually leaves the machine
    # usable (ssh, dmesg). Keep it instead of rebooting it away, so the trace
    # can be read. Oopses in IRQ context, or with panic_on_oops forced,
    # already end in panic, and so in a reboot.
    # Set this to 1 for unattended use.
    "kernel.panic_on_oops" = lib.mkDefault 0;

    # Soft lockups (a CPU stuck in the kernel for 2*watchdog_thresh = 20 s)
    # and hard lockups (buddy detector, IRQs off ~10 s) mean the kernel is
    # broken. Panic, which then reboots.
    "kernel.softlockup_panic" = 1;
    "kernel.hardlockup_panic" = 1;
    # Print every CPU's backtrace when a lockup is detected, before the panic.
    "kernel.softlockup_all_cpu_backtrace" = 1;
    "kernel.hardlockup_all_cpu_backtrace" = 1;

    # Hung tasks (D state > 120 s) are left as warnings. Slow firmware loads
    # or remoteproc waits on this platform can trip it, and a stuck task
    # does not hang the whole machine.
    "kernel.hung_task_panic" = 0;
  };
}
