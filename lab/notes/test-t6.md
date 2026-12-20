# T6 — CL5/SS1/SS2/DRIPS via suspend, and hibernate (S4)

_2026-12-03, subagent T6. Host + static work only: nothing was deployed, the laptop was not
rebooted and not suspended._

Legend: **[V]** verified (command + output below) · **[I]** inferred · **[?]** needs a boot.

## TL;DR

1. **Suspend path: already implemented and deployed. No DTB change is needed.** The plan's T6
   fact ("`aspire-dtb` currently compiles the base DTS without `x1p-sleep.dtbo`") is **stale**.
   Commit `7f21f13` (2026-12-02, merged into `integration`) already builds
   `fdtoverlay base.dtb x1p-sleep.dtbo` in `aspire-dtb`, and gen 21 (the running system) contains
   that DTB. Rebuilding `aspire14-trim` from the tree **as it stood when T6 ran** (before the
   concurrent T1/T2/T5 kernel-patch hunks appeared in `flake.nix`) produced the **exact gen 21
   toplevel** (`9k6wvf0d…`), i.e. the running DTB is the one with the overlay.
   The DTB in the store and in the running `/proc/device-tree` show `cluster-sleep-1` with
   `system-state` and both cluster power domains referencing it (phandles `0x21 0x20f`).
   Creating `aspire-dtb-sleep` / `aspire14-sleep` would duplicate the default path; I did not
   add them.
2. **Suspend test is prepared but blocked on owner approval** (a real s2idle cycle is untested
   after the servo/S5 work). Plan, expected counters and the DC-ZVA caveat are in §3. No new
   boot entry is needed: gen 21 (`nixos-66003e66…conf`) is the suspend-capable entry.
3. **Hibernate variant built**: new `hibernate-test.nix`, new
   `nixosConfigurations.aspire14-hibernate`, same trim kernel and initrd as gen 21, plus a
   pre-created 32 GiB ext4 swapfile and `resume=`/`resume_offset=`. Toplevel
   `5xcxljmf6mcfix3bxi94mhkbr793ipsz-…` **[V]**. Not enabled anywhere by default.
4. Two observations for the coordinator: the **systemd-boot default is currently gen 24**
   (`nixos-798c267e…`, not gen 21 as plan §2 says) — not touched by me; and the dirty tree now
   contains another agent's untracked `patches/2622-…`, which breaks `nix build` from the dirty
   tree, so the hibernate variant was built from a clean `git archive HEAD` copy with only my
   two files added.

## 1. Suspend path — what is actually in the tree (no change needed)

`flake.nix`, `packages.<system>.aspire-dtb` `buildPhase` **[V]**:

```sh
cpp … x1p-sleep.dtso -o x1p-sleep.pre.dtso
dtc -@ -I dts -O dtb -o x1p-sleep.dtbo x1p-sleep.pre.dtso
for b in x1p42100-acer-aspire-14-ai x1p42100-acer-aspire-16-ai; do
  cpp … $b.dts -o $b.pre.dts
  dtc -@ -I dts -O dtb -o $b-base.dtb $b.pre.dts
  fdtoverlay -i $b-base.dtb -o $b.dtb x1p-sleep.dtbo    # <board>.dtb = base + sleep
  rm $b-base.dtb
done
```

This is the same composite the jglathe tree's Makefile builds for the IdeaPad Slim 5x
(`x1p42100-lenovo-ideapad-slim5x-*`): `<board>-base.dtb` + `x1p-sleep.dtbo` **[V]**
(`arch/arm64/boot/dts/qcom/Makefile:510-515`). Only the EL1 overlay is applied; `x1-el2*.dtbo`
would not be valid under Gunyah.

The overlay itself **[V]** (`x1p-sleep.dtso`): marks `cluster_cl5` `system-state` and adds it to
`cluster_pd0`/`cluster_pd1` after `cluster_cl4`; the comment states the DC-ZVA rule ("Runtime
idle must not use CL5 … 'system-state' keeps it out of runtime idle").

Built DTB **[V]**:

```
$ sha256sum /nix/store/r5j9gk84p5f2f8fws3lpn0hx7c5p0grk-dtbs-filtered/qcom/x1p42100-acer-aspire-14-ai.dtb
5c061f77b8bb5a9b5a1ee4b4927f24c9e5104d7510bf71eb4743d11fc3fdde58
$ dtc -I dtb -O dts <that dtb> | sed -n '/cluster-sleep-1 {/,/};/p'
cluster_cl5: cluster-sleep-1 {
    system-state;
    compatible = "domain-idle-state";
    arm,psci-suspend-param = <0x1000054>;
    entry-latency-us = <0x7d0>; exit-latency-us = <0x7d0>; min-residency-us = <0x1b58>;
    phandle = <0x20f>;
};
$ dtc … | sed -n '/power-domain-cpu-cluster0 {/,/};/p'
    domain-idle-states = <0x21 0x20f>;      /* cluster_cl4 + cluster_cl5 */
```

The running system uses exactly that DTB **[V]**:

```
$ ls -l /nix/store/9k6wvf0d…/dtbs
  -> /nix/store/r5j9gk84…-dtbs-filtered
# gen 21 entry:
devicetree /EFI/nixos/r5j9gk84p5f2f8fws3lpn0hx7c5p0grk-dtbs-filtered-x1p42100-acer-aspire-14-ai.dtb.efi
$ ls /proc/device-tree/cpus/domain-idle-states/cluster-sleep-1/
arm,psci-suspend-param compatible entry-latency-us exit-latency-us min-residency-us name phandle system-state
$ od -An -tx4 --endian=big /proc/device-tree/psci/power-domain-cpu-cluster0/domain-idle-states
 00000021 0000020f
$ od … power-domain-cpu-cluster1/domain-idle-states
 00000021 0000020f
```

Rebuild identity **[V]**:

```
$ nix build --impure --option extra-platforms aarch64-linux \
    .#nixosConfigurations.aspire14-trim.config.system.build.toplevel
$ readlink result-t6-trim
/nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-nixos-system-botsnap-26.11.20260920.44a9189
# == the running gen 21 toplevel; IDENTICAL_TO_GEN21
```

So: the "variant DTB" the plan asks for **is** the default DTB. The only thing that remains is
the hardware run (approval-gated).

## 2. Baseline on the running gen 21 (this boot, no suspend yet)

**[V]**, read over SSH before any test:

```
/sys/power/state            = freeze mem disk
/sys/power/mem_sleep        = [s2idle] deep
/sys/power/resume           = 0:0
/sys/power/resume_offset    = 0
swapon --show               = /dev/zram0 15.4G prio 5   (only swap)
root                        = /dev/nvme0n1p6, ext4, 693G free of 761G
/proc/cmdline               = … mem_sleep_default=s2idle panic=10 root=fstab …
qcom_stats/cxsd             = Count: 0, Last Entered At: 0, Accumulated Duration: 0
qcom_stats/aosd             = Count: 0, …
qcom_stats/ddr              = Count: 0, …
pm_genpd power-domain-cpu-cluster0 idle_states: S0 541050 ms/53204, S1 0/0
pm_genpd power-domain-cpu-cluster1 idle_states: S0 578313 ms/38939, S1 0/0
pm_genpd power-domain-system      idle_states: S0 0/0
suspend_stats success/fail  = 0/0
iw phy phy0 wowlan show     = WoWLAN is disabled
battery                     = 100 %, energy_now 58080000 µWh, "Not charging"
```

`S1` (CL5) usage = 0 at runtime and `power-domain-system` S0 = 0 since boot — the
`system-state` marking is doing its job on this boot **[V]**. (Prior gen 15 result, notes/suspend.md:
after short s2idle cycles `cxsd/aosd/ddr` went 0 → 3/2/4.)

## 3. Suspend test plan (needs owner approval; do not run unattended)

**Entry:** `nixos-66003e66b74c8ffde73041f458f0b9df8cd288bb84f9aedf3d029dfac5ffd1eb.conf`
(gen 21 "NixOS", trim kernel, full `aspire-dtb` DTB). One-shot it; do **not** change the default.
No deploy needed.

**Preconditions:** on battery (AC unplugged) if a drain number is wanted; WoWLAN stays disabled
(notes/suspend.md: armed WoWLAN keeps Wi-Fi/PCIe powered and deep-sleep counters did *not*
advance). No `rtcwake` on this RTC (no wakealarm), so the wake must be the EC power button or
the lid — i.e. a person (the owner) is present.

**Steps (coordinator, after approval):**

```sh
# 0. baseline, per boot (must be 0/0/0 before)
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}
sudo cat /sys/kernel/debug/pm_genpd/power-domain-cpu-cluster{0,1}/idle_states
sudo cat /sys/kernel/debug/pm_genpd/power-domain-system/idle_states
cat /sys/class/power_supply/qcom-battmgr-bat/energy_now

# 1. arm a 60 s suspend; the ssh session drops
sudo systemd-run --on-active=1 systemctl suspend
# 2. owner waits ~60 s, then presses the power button (or opens the lid)

# 3. after resume
cat /proc/uptime; sudo dmesg | grep -iE 'PM: suspend entry|PM: suspend exit'
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}
sudo cat /sys/kernel/debug/pm_genpd/power-domain-cpu-cluster{0,1}/idle_states
sudo cat /sys/kernel/debug/pm_genpd/power-domain-system/idle_states
cat /sys/power/suspend_stats/{success,fail,last_failed_dev,last_failed_step}
cat /sys/class/power_supply/qcom-battmgr-bat/energy_now
sudo dmesg | grep -iE 'PM:|suspend|resume|fail|timeout' | tail -60
```

Timing alternative if the owner cannot press the button at a fixed time: keep WoWLAN off and use
a **short** cycle (wake when the button is pressed, ≥ 10 s) — a 10 s cycle is long enough for
DRIPS (gen 15 did it) and preserves the counter signal; only the drain number needs a long
cycle. Do not arm WoWLAN for the counter test.

**PASS criteria (must all hold):**

1. `cxsd` count > 0 and `aosd` count > 0 (CX collapse and AOSS sleep actually entered), and
   `ddr` count > 0 with the LPM counters in `qcom_stats/ddr_stats` non-zero
   (DDR self-refresh/ LPM entered). A counter of 0 = DRIPS not reached; record the dmesg tail.
2. `pm_genpd/power-domain-cpu-cluster{0,1}/idle_states` S1 usage increments (CL5 used from
   `system-state`), and `power-domain-system` S0 usage > 0.
3. `suspend_stats/success` = 1, `fail` = 0, `last_failed_dev` empty.
4. Wi-Fi re-associates, BT/audio/EC fan still work after resume (same checks as
   notes/suspend.md §2/§4); display comes back.
5. Drain (only if run on battery, long cycle): record `Δenergy_now` over the wall-clock sleep
   and report Wh/h; expect the hundreds-of-mW range **[I]**.

**DC-ZVA caveat (hard rule):** CL5 is `system-state` on purpose; it must be used **only** from
S2idle. After the cycle, read `power-domain-cpu-cluster{0,1}/idle_states` twice a minute apart
with the screen on. If S1 usage grows outside suspend, the genpd `system-state` support is not
honoured and runtime CL5 would hit the DC-ZVA erratum → **stop, roll back to gen 21 default,
record**. Runtime CL5/SS1/SS2 stays off by design; do not claim them from the genpd counters
alone — only `cxsd/aosd/ddr` (and `ddr_stats` LPM) are evidence of a real system LPM state.

**Known risk:** `sbsa_gwdt` stops the watchdog in `.suspend`; a hang in the s2idle loop or
early resume is **not** caught by the 30 s watchdog and needs a long power-button press. Since
the entry is one-shot, a forced power-off returns to the default (currently gen 24 — see §6).

## 4. Hibernate (S4) — separate test variant, built, not enabled

### 4.1 Prerequisites measured on the laptop **[V]**

```
CONFIG_HIBERNATION=y  CONFIG_HIBERNATION_SNAPSHOT_DEV=y  CONFIG_HIBERNATION_DEF_COMP="lzo"
CONFIG_SWAP=y  CONFIG_PM_SLEEP=y
/sys/power/state = freeze mem disk          (disk is offered)
/sys/power/disk  = [shutdown] reboot suspend test_resume   (no "platform": no ACPI S4;
                   systemd's "platform shutdown" default therefore ends in shutdown mode,
                   i.e. swsusp image to swap + PSCI power-off — what we want)
/sys/power/sync_on_suspend = 1
/sys/power/image_size = 13129519104 (12.2 GiB = 2/5 of 30.7 GiB RAM)
root = /dev/nvme0n1p6  ext4  LABEL=aspire-root
       UUID=6a88fd45-8079-4b73-a66e-a61b70e1bdf4
       PARTUUID=e437d30d-3904-473f-a35e-ffa60e85adcd
cmdline: no resume=, no resume_offset=
swap: only /dev/zram0 (zram), so S4 cannot work today
PAGE_SIZE = 4096
```

The root is **ext4**, so a swapfile is supported (the plan's "offset only valid for ext4" note
does not bite here; on btrfs it would need a swap partition or `resume_offset` from btrfs
`filefrag`/`btrfs inspect-internal`, or no S4). **No repartitioning was done.**

### 4.2 Swapfile created now (test-only, nothing deleted)

```
/swap/hibernate.swap   32 GiB (34359738368 B), chmod 600, LABEL=hibernatetest
dd if=/dev/zero bs=1M count=32768 conv=fsync     (3.2 GB/s, ~10 s)
mkswap -L hibernatetest
swapon … ; swapon --show: /swap/hibernate.swap file 32G 0B -1 ; swapoff   # activation tested
df /: 62G used, 661G free (was 30G / 693G)
```

`resume_offset` = physical block of logical block 0, in PAGE_SIZE units **[V]**:

```
$ filefrag -v /swap/hibernate.swap
 ext:     logical_offset:        physical_offset: length:
   0:        0..    2047:  148625408.. 148627455:   2048:
   1:     2048..    4095:  198252544.. 198254591:   2048:
   2:     4096..  323583:  198385664.. 198705151: 319488:
$ debugfs -R "bmap <inode 31326210> 0" /dev/nvme0n1p6
148625408
```

Both agree, and the fs block size is 4096 = PAGE_SIZE, so `resume_offset=148625408`. The swap
signature is really in that page **[V]**:

```
$ dd if=/dev/nvme0n1p6 bs=4096 skip=148625408 count=1 status=none | tail -c 16 | od -An -c
   \0 \0 \0 \0 \0 \0   S   W   A   P   S   P   A   C   E   2
```

The file is
**not** contiguous (3+ extents) — explicitly allowed for swap files
(`Documentation/power/swsusp-and-swap-files.rst`: "swap files need not be contiguous"; swsusp
finds the image through the swap map). It is left **swapped off**; only the test variant
activates it. The file must never be deleted/recreated without recomputing the offset.

### 4.3 Code (exact diff)

New file `hibernate-test.nix` (full content in the repo; key part):

```nix
{ swapDevices = [ { device = "/swap/hibernate.swap"; } ];   # activate only, no size -> no mkswap
  boot.resumeDevice = "/dev/disk/by-partuuid/e437d30d-3904-473f-a35e-ffa60e85adcd";
  boot.kernelParams = [ "resume_offset=148625408" "no_console_suspend" ]; }
```

`flake.nix` (+4 lines, after `aspire14-trim`):

```nix
      # Test-only hibernate (S4): disk swapfile on the ext4 root + resume=.
      # Same kernel/system as the default; one-shot boot only, never the default
      # (notes/test-t6.md). Requires /swap/hibernate.swap on the installed root.
      nixosConfigurations.aspire14-hibernate = (mkSystem crossKernelTrim).extendModules {
        modules = [ ./hibernate-test.nix ];
      };
```

Notes:
- `boot.resumeDevice` emits `resume=<path>`; systemd's `systemd-hibernate-resume-generator`
  in the initrd also parses `resume_offset=` and writes both to `/sys/power/resume*` **[V]**
  (generator + `systemd-hibernate-resume` are in gen 21's initrd `x0dfm938…`). The generator was
  run out-of-band on the laptop with the variant's cmdline
  (`SYSTEMD_IN_INITRD=1 SYSTEMD_PROC_CMDLINE="resume=/dev/disk/by-partuuid/e437… resume_offset=148625408"`):
  it generated `systemd-hibernate-resume.service.d/90-device-dependency.conf` with
  `BindsTo=/After=dev-disk-by\x2dpartuuid-e437d30d…device` and
  `sysinit.target.wants/systemd-hibernate-resume.service`, i.e. the by-partuuid path resolves.
  If it ever did not, the fallback is `/dev/nvme0n1p6` (stable on this single-NVMe machine).
- I did **not** use `resume=UUID=…`: the kernel's documented `resume=` forms are
  `/dev/…`, `PARTUUID=…`, `major:minor`, hex — `UUID=` is not in the list. `by-partuuid` gives
  the same stability.
- `image_size` stays at the default 12.2 GiB; 32 GiB swap has room either way. zram stays
  enabled; swsusp uses only the resume device for the image.

### 4.4 Build result **[V]**

Built from a clean `git archive HEAD` + the two files above (see §6):

```
$ nix build --impure --option extra-platforms aarch64-linux \
    .#nixosConfigurations.aspire14-hibernate.config.system.build.toplevel
$ readlink result-t6-hibernate
/nix/store/5xcxljmf6mcfix3bxi94mhkbr793ipsz-nixos-system-botsnap-26.11.20260920.44a9189

boot.json:
  kernel  = /nix/store/brhq6z2v6zdhcsljrm31li2cz8rachdf-…-7.3.3/Image    # same trim Image as gen 21
  initrd  = /nix/store/x0dfm938wz74zckrqxfdvq6nhmv3cj79-…-initrd          # same initrd as gen 21
  params  = pd_ignore_unused clk_ignore_unused cma=128MB mem_sleep_default=s2idle panic=10 \
            resume_offset=148625408 no_console_suspend root=fstab \
            resume=/dev/disk/by-partuuid/e437d30d-3904-473f-a35e-ffa60e85adcd \
            loglevel=4 lsm=landlock,yama,bpf
/etc/fstab: "/swap/hibernate.swap none swap defaults"
```

So S4 deployment is cheap: only the system closure + boot entry change, no kernel/initrd rebuild.

### 4.5 Deploy and test (after approval)

```
nix copy --no-check-sigs --to ssh-ng://botmain@192.168.50.84 /nix/store/5xcxljmf…-nixos-system-…
ssh … sudo nix-env -p /nix/var/nix/profiles/system --set /nix/store/5xcxljmf…
ssh … sudo /nix/store/5xcxljmf…/bin/switch-to-configuration boot
ssh … sudo bootctl list        # new entry, confirm Default did not move
# coordinator: bootctl set-oneshot <new hibernate entry>.conf && systemctl reboot
```

Post-boot / pre-hibernate checks (all must hold before trying S4):

```sh
cat /proc/cmdline | tr ' ' '\n' | grep -E 'resume|mem_sleep'
cat /sys/power/resume /sys/power/resume_offset     # expect 259:6 (or the by-partuuid dev) and 148625408
cat /sys/power/state                               # "freeze mem disk"
swapon --show                                      # /swap/hibernate.swap 32G, plus zram
cat /sys/power/image_size                          # 13129519104
systemctl status systemd-hibernate-resume* --no-pager 2>/dev/null
journalctl -b | grep -iE 'hibernate|resume' | head
```

Then, with the screen unlocked and a serial-free console (no serial bridge right now):

```sh
sudo sh -c 'sync; systemctl hibernate'
# expected: image written, then the machine powers off (PSCI SYSTEM_OFF).
# If the S5 self-wake fires (~40 s) it powers itself back on; otherwise
#   tools/aspire-power press 600        (power on)
# and the firmware must pick up resume= and restore the image.
```

After **resume** (same boot, userspace continues):

```sh
dmesg | grep -iE 'PM: hibernation|resumed from|Image loading|S4|snapshot' | tail -40
cat /sys/power/suspend_stats/{success,fail,last_failed_dev,last_failed_step}
cat /proc/uptime; journalctl --list-boots | tail -3   # resume keeps the same boot_id
systemctl --failed; ping -c1 192.168.50.1; wpctl status | head; bluetoothctl show | head -3
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}   # S4 path may not touch these; note it
vkmark --winsys headless --samples 1 ; fastrpc_test -d 3 -U 1 -a v68   # GPU / DSP survival
```

**PASS:** machine powers off, powers on, prints "PM: hibernation: resumed from disk"-class
messages, userspace continues in the same boot, swap still active, GPU/DSP/Wi-Fi/audio work,
`systemctl --failed` empty.

**Expected failure points (record which one; each is a valid result):**

1. **Refused before writing:** `systemctl hibernate` fails immediately (logind: "Sleep verb not
   supported" / "Not enough swap space"). Check `journalctl -u systemd-logind -b`,
   `/sys/power/resume*`, `swapon --show`.
2. **Image write fails:** `PM: hibernation: Not enough free swap` / `-ENOSPC` / `-EINVAL` from
   `/sys/power/state`; check `image_size`, `free`, the swap header offset
   (`/sys/power/resume_offset` must equal 148625408).
3. **Powers off, boots fresh (no resume):** no "resumed from" in dmesg; the one-shot entry has
   expired → default boot. Cause: firmware/initrd didn't resolve the resume device, or the
   swapfile header/signature was not found. Check `journalctl -b -1` for the hibernate attempt
   and `systemd-hibernate-resume` in the *next* boot's journal.
4. **Resume hang before userspace:** the SBSA watchdog is stopped across S4 too; needs a
   long power-button press (or servo power-off/on). No evidence is captured unless the serial
   bridge is reattached; with `no_console_suspend` the last line stays on the panel (take a
   photo with `tools/aspire-cam out.jpg`).
5. **Resume to a half-dead system:** devices that were re-initialised by firmware (PCIe, USB,
   display, EC) don't match the restored kernel state — expect PCIe/AER, ath12k, nvme timeouts,
   or a GPU/DPU fault. Capture `dmesg`, `systemctl --failed`.

### 4.6 Known risks of S4 on this platform (why failure is the likely outcome)

- **Gunyah/TZ/DSPs are not hibernated.** S4 powers the SoC off and the kernel only saves *its*
  memory. On resume, XBL/UEFI/TZ/Gunyah have rebooted and re-initialised the platform, while the
  restored kernel's device state (PCIe links, SMMU, ADSP/CDSP/WPSS/GPU firmware, Iris, camera)
  refers to the pre-power-off world. S2 keeps firmware alive; S4 does not. Remoteprocs will
  almost certainly not survive; this is the main expected blocker.
- **Watchdog gap:** `sbsa_gwdt` suspend/resume callbacks stop the watchdog; a hang in the image
  read or early restore is not caught (same as s2idle).
- **Filesystem:** image write syncs (`/sys/power/sync_on_suspend` = 1 default) but the machine is
  powered off abruptly by PSCI SYSTEM_OFF, so an unclean ext4 is possible on the way back; the
  journal should replay. No data on `/` is deleted by this variant.
- **The 32 GiB file is permanent state** (`/swap/hibernate.swap`, 32 GiB of 693 GiB free). It
  costs no power while swapped off; delete only if the S4 work is abandoned, and then recompute
  nothing (the variant must be dropped first).
- **One-shot only.** Never set this entry as default: a boot without `/swap/hibernate.swap`
  (or after the file is recreated) would fail resume and fall back to a normal boot, but a
  default=hibernate entry would then be a normal boot that still boots — no worse, yet still not
  what plan §2 requires.

## 5. What must be approved / verified after a boot

| # | Needs | Check | PASS |
|---|---|---|---|
| S | Owner's OK for the first real s2idle cycle | §3 counters + drain | cxsd/aosd/ddr > 0, S1 usage up, success=1 |
| S′ | Same boot, screen on, 1 min apart | `S1` usage of cluster0/1 | **0** (no runtime CL5 / DC-ZVA) |
| H | Deploy + one-shot of `5xcxljmf…` | `resume=`, `resume_offset=`, swap active | all present before `systemctl hibernate` |
| H′ | `systemctl hibernate` | power-off → power-on → dmesg | "resumed from disk", same boot, services OK |

## 6. Notes for the coordinator (state I did not touch)

- **Default boot entry is gen 24**, not gen 21: `/boot/loader/loader.conf` says
  `default nixos-798c267e4112c7c066aa3f5a70f3da8f8a10f9df6333248e931e3bc20462282c.conf`
  (gen 24, untrimmed Image `h98rfc…`). The running system is gen 21 (`9k6wvf0d…`). Plan §2 says
  the default must stay gen 21. I did **not** change it; whoever moved it should put it back or
  the owner should decide. (All entries share the same sleep-capable DTB `r5j9gk84…`, so the
  suspend test still works from gen 24, but the baseline kernel would differ.)
- The worktree now has **concurrent T1/T2/T5 edits** in `flake.nix` (patches 2622-2625, VRR
  kernel, display-pm DTB variant) whose patch files are **untracked**; `nix build` from the
  dirty tree therefore fails with `path '…/patches/2622-…' does not exist`. My hibernate build
  used a clean `git archive HEAD` copy in `/tmp/opencode/t6-clean` with only
  `hibernate-test.nix` + the flake hunk added. `hibernate-test.nix` is `git add`-ed (staged,
  not committed) so the flake source can see it; the coordinator may commit or reset it.
  The `aspire14-hibernate` hunk in the repo's `flake.nix` is the last one in the file; the
  earlier hunks in `git diff flake.nix` belong to T1/T2/T5, not to T6.
- `aspire14-trim` rebuilt from the current dirty tree **before** T1's patch landed and was
  bit-identical to gen 21 (evidence in §1). After T1's patch is committed, the trim toplevel
  will change (pinctrl patch), but the DTB derivation and the overlay are unaffected.

## 7. Exact commands used (for reproduction)

```sh
# laptop facts (read-only)
cat /proc/cmdline; cat /sys/power/{state,mem_sleep,resume,resume_offset,image_size}
swapon --show; findmnt -no FSTYPE,SOURCE /; getconf PAGE_SIZE
zcat /proc/config.gz | grep -E 'CONFIG_HIBERNATION|CONFIG_SWAP='
sudo cat /sys/kernel/debug/qcom_stats/{cxsd,aosd,ddr}
sudo cat /sys/kernel/debug/pm_genpd/power-domain-{cpu-cluster0,cpu-cluster1,system}/idle_states
sudo blkid /dev/nvme0n1p6

# swapfile + offset
sudo dd if=/dev/zero of=/swap/hibernate.swap bs=1M count=32768 conv=fsync
sudo chmod 600 /swap/hibernate.swap; sudo mkswap -L hibernatetest /swap/hibernate.swap
sudo swapon /swap/hibernate.swap && sudo swapoff /swap/hibernate.swap
sudo filefrag -v /swap/hibernate.swap
sudo debugfs -R "bmap <$(stat -c %i /swap/hibernate.swap)> 0" /dev/nvme0n1p6

# builds
nix build --impure --option extra-platforms aarch64-linux -o result-t6-trim \
  .#nixosConfigurations.aspire14-trim.config.system.build.toplevel
nix build --impure --option extra-platforms aarch64-linux -o result-t6-hibernate \
  .#nixosConfigurations.aspire14-hibernate.config.system.build.toplevel
```

---

## Results (coordinator, 2026-12-03)

### Hibernate (S4) — DEAD END

Booted the variant (`5xcxljmf…`, gen 28 one-shot): `/swap/hibernate.swap` active (32 GiB),
cmdline `resume=/dev/disk/by-partuuid/e437d30d-…` + `resume_offset=148625408`.

`sudo systemctl hibernate` →
- `systemd-sleep: Performing sleep operation 'hibernate'…`
- `PM: hibernation: hibernation entry`
- machine dies ~2 s later (boot -1 ends 03:50:03); **no `Wrote … image` line**
- the page at the resume offset on `/dev/nvme0n1p6` is still **all zeros**
  (`dd if=/dev/nvme0n1p6 bs=4096 skip=148625408 count=1` → zeros)
- next boot 03:51:26 is cold: no `systemd-hibernate-resume`, no `PM: Image restored`, uptime 0
  (and it powered on by itself — the S5 self-wake).

Conclusion: the platform does not survive the image-writing phase. Hibernate is not usable on
this firmware as-is. The 32 GiB `/swap/hibernate.swap` can be deleted.

### s2idle — HANGS (regression vs gen 15)

On the default gen 25 (sleep DTB already present, `mem_sleep` = `[s2idle] deep`):
`systemctl suspend` → SSH dropped and never returned; servo presses at 400 ms and 600 ms did not
wake it; only a 16 s hold (force-off) + power-on recovered (03:56, gen 25). The boot log has no
`PM: suspend entry` (nothing flushed), so the failure point is not visible.

Do not retry unattended. Candidates: PCIe L1.2 `broken_l1ss_resume` (T7), wake-source/EC
regression, resume with the sleep DTB. Characterising it needs serial (S3 bridge is unplugged)
or a second observer.

### s2idle localisation with `pm_test` (2026-12-03, gen 34)

`/sys/power/pm_test` runs the suspend path but stops before the real idle entry and auto-resumes:

| level | result |
|---|---|
| `freezer` | rc=0, `PM: suspend exit` — OK |
| `devices` | rc=0 — OK (all drivers suspend/resume) |
| `platform` | rc=0 — OK (platform suspend ops) |
| `processors` | rc=124; `PM: Unsupported test mode for suspend to idle, please choose none/freezer/devices/platform` |

Conclusion: device and platform suspend are healthy. The hang in a real `systemctl suspend` is in
the **actual idle entry** (PSCI/S2Idle path, CL5/DRIPS territory), which `pm_test` cannot exercise
for s2idle. That is consistent with the sleep overlay/CL5 path and with the missing wake, and it
means the failure is firmware/idle-state, not a driver. Characterising further needs a serial
console (S3 bridge is unplugged) or a second observer.
