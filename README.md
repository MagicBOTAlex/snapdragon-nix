# snapdragon-nix

Linux platform support for the **Qualcomm Snapdragon X X1-26-100** (the X1P42100 "Purwa" die),
as found in the **Acer Aspire 14 AI** (A14-11M) and its 16" sibling.

This flake provides the kernel patches, device tree, firmware wiring,
out-of-tree drivers and the NixOS platform module. It contains no
machine-specific accounts or personal configuration — that lives in a
downstream flake (for example
[`nixos-botsnap`](https://github.com/MagicBOTAlex/nixos-botsnap)).

The flake follows the [dendritic pattern](https://github.com/mightyiam/dendritic):
`flake.nix` only wires inputs and imports every file under `modules/`.

## Disclaimer
AI made all of this, idk what is happening, but it works!

## Walkthrough

A 30 s timelapse of one unattended run, filmed on 2026-12-06:

https://github.com/user-attachments/assets/ef2e8ed3-c2f9-4dd4-afb5-482e60eddaa9

### More AI slop for ya
https://github.com/user-attachments/assets/8dbc4dc1-d3bf-4289-b6d4-2f9affd80a6e

BTW, videos on github has stopped working on Firefox. So womp womp ig

1. Cold boot to the desktop.
2. Terminal with fastfetch.
3. Keyboard backlight toggled.
4. `systemctl suspend-then-hibernate`: s2idle, an RTC wake on the CPU timer (`rtc-cntp`), the hibernate image, then a real power-off.
5. The ADSP RTC alarm powers the laptop back on, and it resumes into the same session, with the terminal still showing the same fastfetch output.

## Hardware

The exact unit everything here is developed and tested on:
[Acer Aspire 14 AI, Snapdragon X1, 32 GB / 1 TB, 14" IPS (Elgiganten 945761)](https://www.elgiganten.dk/product/computer-kontor/computere/barbar-computer/acer-aspire-14-ai-snap-x1321024ips-14-copilot-pc/945761#specifications).

As the machine reports itself:

| | |
|---|---|
| Model | Acer Aspire A14-11M (`Aspire 14 AI`, board `Tiguan_SX1`, BIOS V1.11) |
| SoC | Qualcomm Snapdragon X X1-26-100: 8 Oryon cores up to 2.97 GHz, X1P42100 "Purwa" die (Linux `qcom,x1p42100`; the same die is sold as Snapdragon X Plus X1P-42-100 with higher clocks) |
| Memory | 32 GB |
| Storage | 1 TB NVMe (WD PC SN5000S) |
| Display | 14" 1920×1200 IPS, 120 Hz, panel CSW MNE007QS3-A |
| Wi-Fi / Bluetooth | Qualcomm WCN7850 (FastConnect 7800, Wi-Fi 7) |

## What works

All of this was tested on the unit above.

| Area | Status |
|---|---|
| Boot (UEFI, systemd-boot) | works |
| Display: eDP 1920×1200 @ 120 Hz | works |
| Display: variable refresh | kernel side works (`vrr_capable`, 30–120 Hz), see `docs/features.md` |
| Brightness / DPMS | works |
| Audio: speakers, jack, internal mics | works |
| Wi-Fi (WCN7850) | works |
| Bluetooth | works |
| Webcam (OV05C10) + libcamera tuning | works: PipeWire/libcamera and V4L2 device "Webcam" (YUY2) |
| IR camera (HM1092) + IR illuminator | works: V4L2 device "IR Camera" (YUY2) and "Built-in IR Camera" in PipeWire; IR LED lit while streaming |
| GPU: Mesa/Adreno, Vulkan, OpenCL | works |
| Video decode/encode (Iris) | works; H.264/HEVC encode at 720p and 1080p through the patched `ffmpeg` that `nixos/iris.nix` installs |
| NPU / CDSP (FastRPC) at EL1 | works |
| Boot at EL2 with KVM (slbounce) | works, opt-in, EL1 or EL2 as the default (`aspire.el2`), see `docs/el2.md`; no NPU at EL2 |
| Suspend (s2idle) | works; reaches CX collapse and DDR low power (DRIPS), see `lab/notes/drips-residency.md` |
| Power off | works since 73f6041 (before that it rebooted, see `docs/troubleshooting.md`) |
| Timed wake from s2idle (`rtcwake`, alarm timers) | works: `rtc-cntp` (rtc1) puts the alarm on a CPU timer (CNTP at EL1, CNTHV at EL2) |
| Suspend-then-hibernate | works at EL1 and EL2 (`snapdragon.hibernate.enable`), see `docs/hibernate.md` |
| Scheduled power-on from poweroff/hibernate | works: `rtc-tad` (rtc2) arms the ADSP time-and-alarm timers; on the charger and on battery, at EL1 and EL2 (see `docs/features.md`) |
| Battery, charge limit, AC state | works |
| EC: fan curve, LEDs, mic-mute key | works |
| Keyboard backlight (F11 levels, idle auto-off) | works (EC-driven) |
| Thermal throttling | works |
| USB-C, USB-A, USB Ethernet | works |
| Keyboard, touchpad, lid | works |

Hibernate (S4) and suspend-then-hibernate are opt-in, see `docs/hibernate.md`. Not supported: the fingerprint
reader and TPM have no driver here.

Not working yet:
- **HDMI:** the monitor is detected (EDID) but gets no picture, and the desktop drops to
  1–2 fps while it is plugged in. The suspected cause is the PHY lane order; the
  `hdmi-lanes-normal` boot entry has the alternative and still needs a monitor test
  (`lab/notes/hdmi-no-signal.md`).
- **DSP speaker protection with V/I feedback** (port of
  [x1e-speakers](https://github.com/justririll/x1e-speakers) by Kirill Mitrofanov) needs a
  topology built from this unit's vendor calibration, so it is opt-in per host:
  `aspire.speakerVi.asDefault = true` puts it in the normal system, otherwise it is the
  `spk-protect` boot entry. Without it the kernel gain caps and the high-pass/limiter sink
  protect the speakers (`lab/notes/dsp-speaker-protection.md`).

## Benchmarks

### Battery (2026-12-06)

61 Wh full charge, screen at 55 %, no sound, sleep inhibited. Averages of `power_now` on
battery. Raw data and method: `docs/features.md` (Battery and charging).

| Load | Draw | Battery life implied |
|---|---:|---:|
| Idle, desktop, screen on | 3.6 W | about 17 h |
| 1080p30 H.264 video in mpv (software decode) | 4.6 W | about 13 h |
| All 8 cores busy (`stress-ng` matrixprod, max 72 °C) | 26.7 W | about 2.3 h |
| s2idle, 20 min | about 1.8 W (coarse) | about 34 h |

The charge limit works: with `charge_control_end_threshold` = 80, charging from 42 % stopped
at 80 % after 28 min (peak about 39 W in) and held there on the charger.

### LLMs with llama.cpp (2026-12-03)

Gemma 3 270M, `llama-bench` pp512 / tg128, tokens per second (mean of 3 runs). CPU and Vulkan
use the packaged `llama-cpp-oryon`, and the NPU uses the `ggml-hexagon` HTP0 backend on the
Hexagon v73 CDSP. Details: `lab/notes/test-llamacpp-matrix.md`, `lab/notes/test-npu-gemma.md`.

| Backend | Q8_0 prompt | Q8_0 generate | Q4_0 prompt | Q4_0 generate |
|---|---:|---:|---:|---:|
| CPU, 8 Oryon cores | 905 | 234 | 932 | **263** |
| GPU, Adreno X1-45 (Vulkan, turnip) | 1,009 | 67 | 1,039 | 63 |
| NPU, Hexagon HTP0 | **11,229** | 150 | **11,354** | 186 |

The NPU prefills about 12× faster than the CPU, and the CPU generates fastest. Splitting layers
between devices is slower than either pure mode.

Gemma 4 26B-A4B (QAT Q4_0, 14.4 GB, MoE with 3.8 B active parameters) on the CPU only, 8 threads:
156 t/s prompt (pp512), 29 t/s generate (tg128). Details: `lab/notes/test-gemma4-26b.md`.

### Qwen4-35B-A3B with llama.cpp (2026-12-07)

Qwen4-35B-A3B (MoE, 3 B active parameters) in two Unsloth GGUFs sized like Strata's packs:
UD-IQ2_XXS (11.9 GB, like Compact) and UD-Q4_K_S (22.7 GB, like Balanced), each plus the
model's 11.5 GB per-layer embedding table. Strata itself has no CPU, Adreno or Hexagon backend.
`llama-bench` pp512 / tg128, tokens per second, mean of 3 runs. Qwen4 needs llama.cpp 1.1.1 or
newer. Details: `lab/notes/test-qwen4-35b.md`.

| Backend | IQ2_XXS prompt | IQ2_XXS generate | Q4_K_S prompt | Q4_K_S generate |
|---|---:|---:|---:|---:|
| CPU, 8 Oryon cores (nixpkgs llama.cpp, i8mm build) | 25.0 | 15.5 | **57.9** | 15.5 |
| CPU, 8 Oryon cores (Qualcomm toolchain build) | 38.6 | **20.0** | 52.7 | **18.7** |
| GPU, Adreno X1-45 (Vulkan, turnip) | 25.8 | 5.5 | does not fit | does not fit |
| NPU, Hexagon HTP0 (4 of 41 layers, the rest on the CPU) | **39.9** | 18.9 | does not fit | does not fit |

The CPU is the way to run it: about 15–20 t/s generating at either size. The NPU can map only
about 1 GB of weights (8 layers already fail with `fastrpc_mmap`), so it adds nothing for a model
this size. The Vulkan build copies all weights into RAM, which does not fit for the 22.7 GB file.

## Layout

```
flake.nix           inputs + import-tree
modules/
  kernel.nix        the kernel package and lib.mkKernel
  dtb.nix           device tree for both board variants
  otm.nix           out-of-tree kernel modules (EC, HID, battmgr, camera sensors, ...)
  userspace.nix     patched userspace programs (btop, ffmpeg, libcamera, ...)
  checks.nix        flake checks: everything above, built in one go
  nixos.nix         flake.nixosModules.aspire14
nixos/
  aspire14.nix      the NixOS platform module (imports the rest)
  battery.nix …     per-subsystem modules (see docs/features.md)
  firmware-option.nix  the optional vendor firmware path
kernel/
  build-pkgs.nix    native or cross package set for kernel and modules
  mk-kernel.nix     the kernel derivation, with patch groups switchable
  out-of-tree.nix   the out-of-tree modules for a given kernel
  replacement-module.nix  rebuilds in-tree modules out of tree with patches
  kernel-trim.nix   generated kernel config trim
patches/            kernel and device-tree patches
  series.nix        the kernel patch series: order, groups, status
dts/                board device-tree overlays (and one appended fragment)
pkgs/               out-of-tree drivers, helpers and patched programs
camera/             libcamera tuning data
docs/               features, patches, hibernation, EL1/EL2
lab/                bring-up workshop: test notes, measurement tools,
                    ESP32 sketches for the test bench (lab/README.md)
```

### Inputs

- `nixpkgs`: nixos-unstable, the package set for everything.
- `linux-src`: the kernel source,
  [linux_ms_dev_kit](https://github.com/jglathe/linux_ms_dev_kit) by Jens Glathe (jglathe),
  pinned to a release tag. The kernel and the device tree are both built from it.
- `x1p42100-nixos`: [Tokor0's X1P42100 flake](https://github.com/Tokor0/x1p42100-nixos).
  Its kernel derivation and config are the base of `kernel/mk-kernel.nix`, and its `x1p`
  NixOS module is imported by `modules/nixos.nix`. It follows the `nixpkgs` and
  `linux-src` above, so the pins in this flake decide what it builds. The
  `tokoro.cachix.org` substituter in `flake.nix` is Tokor0's binary cache. His code is
  AI-generated, so not under copyright, and his repository has no license file; it is
  treated as MIT here, and credited all the same.

To bump the kernel, point `linux-src` at the new tag in `flake.nix`, run
`nix flake update linux-src`, and set `kernelVersion` in `kernel/mk-kernel.nix` to the new
version. Evaluation fails if `kernelVersion` does not match the source's `Makefile`.
Kernel patches that no longer apply show up in the kernel build; a group that breaks can be
left out with `snapdragon.kernel.disabledPatchGroups` until it is rebased
(`docs/patches.md`). Patches for modular drivers are not in the kernel: they are carried by
replacement modules, which fall back to the stock module when a patch stops applying, so
they never stop the build. `lab/tools/update kernel` does these steps and dry-runs every patch
first (see Updating).

## Usage

```nix
{
  inputs.snapdragon.url = "github:MagicBOTAlex/snapdragon-nix";

  # in the host configuration
  modules = [ inputs.snapdragon.nixosModules.aspire14 ];
}
```

On the device the kernel is built **natively for aarch64**; a first build
takes roughly half an hour, later ones are incremental.

```sh
nix build .#packages.aarch64-linux.kernel
nix build .#packages.aarch64-linux.dtb
```

On an x86_64 machine, **impure** evaluation switches the kernel and the
out-of-tree modules to a cross compiler (`kernel/build-pkgs.nix`), which is much
faster than building on the device. Copy the result over afterwards:

```sh
nix build --impure .#packages.aarch64-linux.kernel
nix copy --no-check-sigs --to ssh-ng://user@device /nix/store/…
```

The cross-built kernel has a different store path than the native one;
everything else in the system is the same. Pure evaluation always builds
natively.

For repeated kernel builds (patch work), `SNAPDRAGON_CCACHE=1` with `--impure`
compiles through ccache. The builder needs `/var/cache/ccache` (group `nixbld`,
writable) in nix's `extra-sandbox-paths`. After the first run, a rebuild with a
changed patch takes about 5 minutes instead of 20.

The flake checks are the kernel, the device tree, every out-of-tree module and every
patched program: everything this flake builds itself. On the desktop:

```sh
nix flake check --impure                         # evaluate everything, build the checks
nix build --impure .#checks.x86_64-linux.kernel  # one of them
lab/tools/update check                           # all of them, with a summary
```

`checks.x86_64-linux` holds the same aarch64 derivations as `checks.aarch64-linux`, as with
the packages: with `--impure` the kernel and its modules are cross-compiled, the rest is
built for aarch64 (binfmt or the binary cache). They are the derivations the system uses, so a
passing check run leaves in the store what a deploy needs.

## Updating

`lab/tools/update` (run on the desktop) does the routine steps. It edits `flake.nix` or
`flake.lock` only when asked to, keeps a copy of both under `$TMPDIR/snapdragon-update`, and
never commits, pushes or deploys.

- **Kernel**: `lab/tools/update kernel [REV|REF]` moves `linux-src` (to a new tag, a rev, or
  the newest commit of the current ref), then dry-runs every kernel patch on the new source
  in order, Tokor0's first. Each one applies, is already in the source (drop it, see
  `dropWhen` in `patches/series.nix`), or fails; the tool prints the groups to disable until
  they are rebased. Only the `where = "kernel"` entries go into the kernel; the
  `module:<package>` entries are dry-run too and listed separately, because a failing one
  does not stop the build: its replacement module installs nothing and the stock module
  is used until the patch is rebased. It then dry-runs the DTB patches on a clean tree and builds the device
  tree. Set `kernelVersion` in `kernel/mk-kernel.nix` when it says so. `--no-lock` tests the
  source the lock already has.
- **nixpkgs**: `lab/tools/update nixpkgs` moves `nixpkgs`, evaluates every check and prints
  the version warnings of the patched programs (`patchedFor`, `docs/patches.md`).
- **Patched programs**: for each warning, check the patch still does its job and set
  `patchedFor` in the file the warning names.
- **Build**: `lab/tools/update check`. A replacement module whose patches did not apply
  shows as `fallback`, with the reason from its `.FAILED` file; rebase those patches
  before the update is finished, or the feature they carry is missing.
- **Test**: `lab/tools/update test` prints the laptop test plan for the new generation
  (`lab/tools/bench`): one-shot boot with the old generation as fallback, `bench check`, one
  hibernate cycle, one suspend-then-hibernate cycle, and a power-off that stays off. Only
  then is the update committed.

## Optional vendor firmware

Some firmware is not redistributable (Wi-Fi board file, DSP images). Put the
vendor firmware tree in one directory and point the module at it:

```nix
{
  snapdragon.firmware.path = "/path/to/vendor-firmware";
}
```

Without it the machine still boots; Wi-Fi falls back to what `linux-firmware`
provides and the NPU user-space pieces are skipped.

## Documentation

- `docs/features.md` — what each subsystem does and how it was verified
- `docs/patches.md` — the kernel, device-tree and userspace patches, and the patch groups
- `docs/hibernate.md` — hibernation: what works, every fix, how to check a cycle
- `docs/el2.md` — booting at EL1 (Gunyah) or EL2 (KVM): choosing, what differs, how it works
- `docs/troubleshooting.md` — hard-to-find problems by symptom (poweroff reboots, wake alarm,
  silent resets) and how each was found
- `lab/notes/` — dated test and debugging notes

## License

Nix code and patches: MIT, except where a file says otherwise. Upstream kernel patches
carry the license of the files they change. `nixos/speaker-vi.nix`, `nixos/speaker-vi/`
(except `tplg-pcms.py`) and patches 2661-2667 come from
[x1e-speakers](https://github.com/justririll/x1e-speakers) by Kirill Mitrofanov and are
GPL-2.0-only (see `nixos/speaker-vi/CREDITS`). Vendor firmware and calibration data are
not included.
