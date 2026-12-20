# HANDOFF: conservative kernel config trim (branch `feat/kernel-trim`)

_2026-12-03. Read `notes/kernel-trim.md` for the full details (symbol families, keep lists, numbers)._

## Goal

Cut the cross-compiled kernel's build time (~5,780 modules built, ~200 loaded) without losing anything the
user might plug in. The user's rule is **be conservative**: trim only agreed families (non-Qualcomm IIO, third-party
HWMON + PMBus, CAN, NFC, legacy WAN/ATM/FDDI/ARCnet, PCMCIA, gameport/legacy joysticks, touchscreens and
DSI/SPI panels for other boards, unusual filesystems); keep everything USB, Bluetooth, Wi-Fi, netfilter,
containers, KVM/vhost/vfio, sound core, and all Qualcomm/msm drivers.

## Where

- Repo `/home/botmain/Desktop/projects/2026/snapdragon-nix`, worktree `../snapdragon-nix-wt/trim`, branch
  **`feat/kernel-trim`** (from `integration` @ `68cd257`). Commit: see `git log -1 feat/kernel-trim`
  (the commit that adds this file). Not merged, nothing pushed (no remote).
- Files: `kernel-trim.nix` (generated: 951 symbols to `n`), `flake.nix` (`kernelTrim`, `crossKernelTrim`,
  `packages.x86_64-linux.cross-kernel-trim`, `nixosConfigurations.aspire14-trim`; the EL2 entry was moved into a
  shared `el2Module`), `tools/kernel-trim/` (generator + module checker + must-have list),
  `notes/kernel-trim.md`.

## State

Done and verified:
- `aspire14-trim` **builds** (kernel, modules, both out-of-tree modules, toplevel
  `/nix/store/c78wc1kavdr88zib7lin8p1c0km7xrx6-nixos-system-botsnap-26.11.20260920.44a9189`).
- The default `aspire14` evaluates to the **same derivation** as on `integration` (default untouched; it is
  exactly what the laptop runs now, generation 17).
- Modules: 5,778 → **4,527** `.ko` (−1,253, −21.7 %); `=m` symbols 5,765 → 4,518.
- Build time: **not reliably measured**. Cold-ccache kernel builds: trimmed 1,029 s (host heavily loaded by
  other agents), untrimmed reference 716 s (quieter host later): not comparable. Work proxy: compiled module
  objects 15,779 → 12,869 (−18.4 %), so expect ~10–18 % less on an idle host. Re-measure back to back on an
  idle host (each with one extra harmless config change, e.g. `DEFAULT_HOSTNAME`, to force a cold cache).
- **Loaded-module check: OK** (`tools/kernel-trim/check-modules.py`): all 206 modules loaded on botsnap
  (incl. `acer_aspire_ai_ec`, `hid_acer_aspire_kbd`) exist in the trimmed build; 85-entry must-have list
  (`qcom_wdt` for EL2, USB storage/net/serial/Wi-Fi/audio/UVC, gamepads, filesystems, containers, KVM) all
  present; all 64 modules the default kernel binds to our DT compatibles (live DT + EL2 DTB) present;
  `depmod -e` reports no unresolved symbols.

Not done:
- **Never deployed or booted.** No runtime test.
- Not merged into `integration`; the default kernel is unchanged.

## Known risks

- Runtime-only regressions the static check cannot see (a driver probing via a path other than DT
  compatible / module name). Low: nothing removed is bound by our DT, and every loaded module survives.
- By request, **USB CAN adapters** (gs_usb/candleLight, peak_usb, kvaser_usb, ...) and **USB NFC readers**
  (pn533_usb, port100) no longer work. Re-enable with `CAN`/`NFC` = module if the user wants them.
- Any config change misses the whole ccache: the first build after switching the default is a full
  ~17-min compile. Batch further config changes.
- `kernel-trim.nix` is generated against this config/source; after a kernel bump, unknown symbols are
  harmless (`option no`), but new drivers in the trimmed families are not trimmed until regenerated.

## Next steps

1. Deploy `aspire14-trim` as a one-shot test generation (usual policy: `nix copy`, `switch-to-configuration
   boot`, `bootctl set-oneshot`, keep the last good default), then regression: audio, mics, webcam, Iris, NPU,
   Wi-Fi/BT, USB Ethernet, battery/charge limit, EC fan + hwmon, mic-mute key, suspend, and the EL2 entry
   (`qcom_wdt`, /dev/kvm).
2. If good, fold `kernelTrim` into `crossKernel` (snippet in `notes/kernel-trim.md`, "Switching the default").
3. Optionally a second batched trim of bigger families (ASoC codecs, media/i2c, regulators, MFD, RTC,
   power-supply, comedi PCI, DSA/PHY, other-SoC GPU drivers); needs the user's OK since they are outside the
   agreed list.

## Commands

```sh
cd /home/botmain/Desktop/projects/2026/snapdragon-nix-wt/trim
# build (no sudo; ccache in /var/cache/ccache)
nix build --impure --option extra-platforms aarch64-linux --no-link --print-out-paths \
  .#nixosConfigurations.aspire14-trim.config.system.build.toplevel
# module check (lsmod.txt from `ssh botmain@192.168.50.84 lsmod`; dt-compat from /proc/device-tree)
python3 tools/kernel-trim/check-modules.py <default-system>/kernel-modules/lib/modules/7.3.3 \
  <trim-system>/kernel-modules/lib/modules/7.3.3 lsmod.txt tools/kernel-trim/must-have.txt dt-compat*.txt
```

## Addendum 2026-12-03 — regression PASSED (gen21)

One-shot boot of gen21 (`/nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-…`,
trim toplevel; baseline `i1v1446p…`): **12/12 checks passed, 0 failed units**
(Wi-Fi −40 dBm + ping, BT powered/scan, ALSA `X1E80100-ACER-Aspire-14-AI`,
EC hwmon fans live — idle 5800/6000 rpm, 5400 rpm under 8× `yes` load within
15 s, webcam `ov05c10`, Iris video0=decoder/video1=encoder, NPU
`fastrpc_test` 2/3 with known 0x4e, upower charge-threshold 80 %,
`hid_acer_aspire_kbd` bound, `mem_sleep [s2idle]`, EL2 entries present for
gens 19/20/21, not booted). Static check re-run on the integration build:
RESULT OK (5,778 → 4,527 `.ko`; 206 loaded / 85 must-have / 64 DT-bound,
0 missing; kernel derivation bit-identical pre/post merge).

Full table: `notes/test-trim-gen21.md`. **Regression passed, promotion
pending** — promotion to default is being promoted separately.
