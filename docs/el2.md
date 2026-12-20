# EL1 or EL2

The X1P42100 normally boots Linux at EL1, as a guest of Qualcomm's Gunyah
hypervisor. With [slbounce](https://github.com/TravMurav/slbounce) (Nikita
Travkin, BSD-3-Clause) Linux can boot at EL2 instead, which gives it KVM. Both
work with this flake, and you choose which one a generation boots by default.

| | EL1 (Gunyah) | EL2 (slbounce) |
|---|---|---|
| KVM (`/dev/kvm`) | no | yes |
| NPU / CDSP (FastRPC) | yes | no (CDSP disabled, see below) |
| Audio, battery, USB-C (ADSP) | yes | yes (ADSP started by qebspil, Linux attaches) |
| s2idle, timed wake (`rtc-cntp`) | yes (EL1 physical timer) | yes (EL2 virtual timer) |
| Power-on alarm from poweroff/hibernate (`rtc-tad`) | yes | yes |
| Hibernate, suspend-then-hibernate | yes | yes |
| Watchdog | Gunyah's SBSA watchdog | APSS watchdog (`qcom_wdt`) |
| PCIe SMMU, GIC ITS | Gunyah's | Linux's |

## Choosing

```nix
aspire.el2.enable = true;    # EL1 boots by default, plus an "el2" entry
aspire.el2.default = true;   # EL2 boots by default, plus an "el1" entry
```

With `enable` alone nothing changes for the default boot: every generation keeps its
normal (EL1) entry and gets a second entry tagged `el2`. With `default` the main entry
of every generation is the EL2 one and the `el1` entry is the fallback. Either way both
entries exist for every generation, and you can pick the other one in the systemd-boot
menu.

Leave the default to `loader.conf` (that is, to the newest generation's main entry). Don't
pin an entry with `bootctl set-default`: that EFI variable overrides `loader.conf`, so the
pinned generation keeps booting after you install a newer one.

`aspire.el2.enable` needs `tcblaunch.exe`, which is Microsoft-signed and not in this repo.
Copy it from the Windows partition (`C:\Windows\System32\tcblaunch.exe`) to
`<snapdragon.firmware.path>/el2/tcblaunch.exe`, or set `aspire.el2.tcblaunch`. Version
10.0.26100.3476 works; newer builds may lack the error path slbounce relies on. Test a copy
first with `sltest.efi` from the "EFI Shell" boot entry (`sltest.efi \tcblaunch.exe` draws a
green bar at EL2 and hangs on purpose).

## How it works

systemd-boot loads two drivers from `\EFI\systemd\drivers\` on every boot. Both act only
when the chosen entry installs the EL2 device tree, so EL1 entries are unaffected:

- **slbounce** hooks `ExitBootServices()`, runs Secure Launch with `tcblaunch.exe` and
  continues the boot at EL2. It acts only when the installed DT has the GPU zap shader
  disabled, which only the EL2 DT does.
- **[qebspil](https://github.com/stephan-gh/qebspil)** (Stephan Gerhold, GPL-2.0) starts
  the ADSP from UEFI (still at EL1, through TrustZone) for the remoteprocs marked
  `qcom,broken-reset`; Linux then attaches to it.

The EL2 system is the same kernel and initrd with:

- the EL2 device tree: the A14 DT plus the kernel's `x1-el2.dtso` (Linux owns the PCIe
  SMMU, the ITS and the APSS watchdog; zap shader off) and `x1-el2-sleep.dtso` (DRIPS is a
  system-suspend state only; without it the SoC hangs after the first s2idle);
- the CDSP node disabled, the ADSP attach-only;
- `id_aa64mmfr0.ecv=1` (without it starting a VM resets the machine);
- `qcom_wdt` loaded once `/dev/kvm` shows the boot really is at EL2.

Kill switch without rebuilding: rename `\tcblaunch.exe` on the ESP. slbounce then does
nothing and the EL2 entries boot at EL1 with the EL2 DT, which is only meant for recovery.

## NPU

The CDSP is disabled at EL2. Attaching to a qebspil-started CDSP ends in a CDSP crash
shortly after boot, and a full PAS start from Linux cannot bring back a clock only the
firmware enables. Patches 2661, 2662, 2663, 2668 and 2669 (group `experimental`) hold the
PAS path and the attach experiments; the shipped EL2 DT does not use them (attach-only via
the `qcom,el2-attach-only` opt-out). Use the EL1 entry for the NPU.

## Hibernation

Hibernation works at both levels; the EL2-specific fixes are in `docs/hibernate.md`.
An image can only resume at the level it was saved at. Both entries of a generation
share the kernel, so patch 2673 records the level in the image and refuses a mismatch:
booting the other entry after a hibernate logs
`Hibernate image saved at EL2, this boot runs at EL1: not restoring it` and boots fresh.
The session is lost then, the disk is not.

## Timed wake at EL2

`rtc-cntp` (rtc1) puts the wake alarm on a CPU timer that TrustZone takes into account
when the CPU sleeps. At EL1 that is the EL1 physical timer (CNTP). At EL2 the kernel's
tick uses the EL2 physical timer and KVM owns the EL1 timers, so the driver uses the
EL2 virtual timer (CNTHV, PPI 12; the DT has no interrupt for it, the driver maps it).
`rtcwake -d rtc1 -m freeze` and suspend-then-hibernate work with it.
