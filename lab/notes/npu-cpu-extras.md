# NPU follow-ups and remaining CPU features (branch feat/npu2)

_2026-12-02, botsnap (Acer Aspire 14 AI, x1p42100, kernel jglathe 7.3.3). Read-only checks on the laptop over
ssh: temp files under `/tmp`, `nix shell`, `fastrpc_test` and `perf stat` only. No deploy, no reboot, no config
change. Load stayed under 60 s per run, and the hottest zone stayed below 45 °C during my runs. Another agent
rebooted the laptop at about 23:57; the later checks ran on `s8lryp65…-nixos-system-botsnap`._

Markers: **[V]** = verified on the laptop or in source. **[I]** = inferred.

## Results

| # | Item | Result | Notes |
|---|---|---|---|
| 1 | `fastrpc-healthcheck` YAML | **PASS with the new YAML** [V] | With `/etc/qcom/conf.d/aspire14.yaml` (tested by bind-mounting a copy of `/etc/qcom` in a user namespace): `DSP build ID: CDSP.HT.2.9.c1-00046-HAMOA-1_20250122_010216`, `CDSP Online / SignedPD Yes / UnsignedPD Yes / FastRPC Support Yes`. Without it (the current generation): `No / No / No (Missing DSP modules)`. `libcdsprpc` also parses it (`dsp_lib_paths is dsp`, `YAML arch … CDSP_ARCH: v73`), and `fastrpc_test` gives the same result as before (calculator and multithreading pass). **Added to `npu.nix`.** |
| 2 | `hap_example` 0x4e | **Root cause is on the DSP side, not DT** [V] | DSP FARF log (enabled with a `fastrpc_test.farf` file): `CDSP0:[DU]: Error 0x80000414: HAP_mmap2 failed for fd 15 of length 4096 bytes, flags 0x0, prot 0x3` → `0x80000414` = DSP `AEE_EUNSUPPORTED`. hap_example then returns `AEE_EBADPERMS` (0x4e) for method 5 (`sc 0x5000010` = one input dma-handle). `/dev/dma_heap/system` is now present (`root:fastrpc 0660`) and makes no difference. No DT fix proposed, see §2 |
| 3 | llama.cpp Hexagon (`ggml-hexagon`) | **Not built**: needs the Hexagon SDK; the container build was blocked (see §3) | No open-toolchain-only path exists. CPU + Vulkan baseline packaged (`llm.nix`, `pkgs/llama-cpp-oryon.nix`) |
| 3b | llama.cpp CPU vs Vulkan (Qwen2.5-0.5B Q4_0) | CPU 8 threads: **pp256 1652 t/s, tg64 218 t/s**. Vulkan (turnip, Adreno X1-45): **pp256 360 t/s, tg64 31.6 t/s** [V] | For this model on this SoC the CPU is about 4.5× faster than turnip in prompt processing and 7× faster in generation. Stock nixpkgs picks `libggml-cpu-armv8.2_2.so`, not an i8mm variant. The i8mm build (`llama-cpp-oryon`) gives **+14-17 % prompt processing** and the same generation speed (§3) |
| 4 | QAIRT / QNN SDK download | **Non-interactive: yes** [V] | `https://softwarecenter.qualcomm.com/api/download/software/sdks/Qualcomm_AI_Runtime_Community/All/<ver>/v<ver>.zip` → 301 → presigned S3, **no login**. 2.42.0.251225 = 1.54 GB, 2.47.0.260601 = 2.35 GB. Licence: "AI Stack License" accepted by downloading, no standalone redistribution (§4) |
| 5 | btop NPU line | **Done, tested on the laptop** [V] (patch 0002; the aarch64 btop from the system build was copied to the store and run from it with a throwaway config) | State, NSP temperature, FastRPC client count; awake % only when root can read `qcom_stats` (§5) |
| 6 | PMU / perf | **Works** [V] | `armv8_pmuv3` on all 8 CPUs, 13 counters (cycle + 12). `perf stat` (nixpkgs `perf` 7.2.6 against kernel 7.3.3) as user: `cycles:u`, `instructions:u` (shell loop: IPC 5.2), `branch-misses`, `cache-misses`, `stalled-cycles-backend`. As root, `-a` and `perf record` sampling work (872 samples, symbols resolved). `perf_event_paranoid = 2`. **No SPE** (no DT node, no `arm_spe_*` PMU; `CONFIG_ARM_SPE_PMU=m`). CoreSight ETM modules load and `cs_etm` exists |
| 7 | Crypto | **ARMv8 CE in use** [V] | Features: `aes pmull sha1 sha2 sha3 sha512 sm3 sm4 crc32 rng`. `/proc/crypto`: `*-aes-ce` (cbc/ctr/xts/gcm/ccm/cts/xctr), `essiv-cbc-aes-sha256-ce`, `gcm-sm4-ce`; sha1/224/256/384/512 and hmac show as `*-lib`, which in 7.x is the arch library (`CONFIG_CRYPTO_LIB_SHA1/SHA256/SHA512/SHA3_ARCH=y`, CE code). `CRC32/CRC64/CRC_T10DIF_ARCH=y`, `POLY1305/CHACHA/GF128HASH_ARCH=y`. `cryptsetup benchmark` (AF_ALG): aes-xts-512 1521/1589 MiB/s. RNG: `smccc_trng` (current) + `qcom_hwrng` |
| 8 | memlat | **Missing, nothing to carry right now** [V/I] | See §8 |
| 9 | EAS | **Nothing to gain** [V] | All `cpu_capacity` = 1024. `sched_energy_aware` exists but reads empty (EAS not possible without asymmetric capacity). The EM per cluster is nearly identical (cpu0 vs cpu4 at 2.9568 GHz: 226.9 vs 214.6 mW, cost 2215 vs 2110); cluster 1 has the extra 2.976 GHz boost OPP. Only the existing boost and uclamp ideas from  remain |

## What changed in the branch

| File | Change |
|---|---|
| `npu.nix` | `environment.etc."qcom/conf.d/aspire14.yaml"` (`mode = "0444"` so it's a regular file: `libcdsprpc`'s conf.d scan skips anything that isn't `DT_REG`, and NixOS `/etc` entries are symlinks by default) |
| `patches/btop/0002-linux-show-the-Qualcomm-Hexagon-NPU-CDSP-next-to-the-GPUs.patch`, `btop.nix` | btop NPU pseudo-GPU (§5) |
| `pkgs/llama-cpp-oryon.nix`, `llm.nix`, `aspire14.nix` | llama.cpp CPU (armv8.6-a +fp16 +dotprod +i8mm +bf16) + Vulkan, in `systemPackages` |

## 1. fastrpc-healthcheck YAML

Format from upstream `Docs/conf_guideline.md` and `Docs/schemas/fastrpc-config-schema.yaml` (v1.0.10):

```yaml
machines:
  Acer Aspire 14 AI (A14-11M):
    DSP_LIBRARY_PATH: dsp      # relative to CONFIG_BASE_DIR (/etc/qcom), no leading slash
    CDSP_ARCH: v73             # optional; only used when the kernel lacks the ARCH_VER capability
```

- The healthcheck reads `<CONFIG_BASE_DIR>/conf.d/*.yaml` and matches the key exactly against
  `/sys/firmware/devicetree/base/model`, then looks for shells in `/etc/qcom/<DSP_LIBRARY_PATH>/cdsp/`.
- The main library uses the same file to prepend `/etc/qcom/dsp` to its search path (already a compiled-in
  default here, so no behaviour change).
- Test without touching `/etc`: `unshare -rm sh -c 'mount --bind /tmp/…/q /etc/qcom && fastrpc-healthcheck'`,
  where `q` holds `conf.d/aspire14.yaml` plus symlinks to the **store paths** of `dsp/cdsp` and `firmware`.
  Symlinks back into `/etc/qcom` loop once the bind mount is in place.
- ADSP shows `Offline` in the healthcheck because only the CDSP image is copied to `/etc/qcom/firmware`.
  That's expected: the ADSP belongs to audio.

## 2. hap_example 0x4e

- The failing call is `hap_example_mem_dmahandle` (method 5). It passes an rpcmem buffer as an input dma-handle.
  The DSP-side example then calls `HAP_mmap()` on that fd, which fails with `AEE_EUNSUPPORTED` (0x80000414),
  and the example maps that to `AEE_EBADPERMS`. FARF, HAP_perf and the other HAP_mem parts pass.
- **Kernel side:** upstream `fastrpc.c` `fastrpc_get_args()` maps the handle and sends its fd, DMA address and size
  to the DSP (`pages[i]`, `rpra[i].dma`). So the buffer reaches the DSP. The CDSP firmware's `HAP_mmap2(fd)`
  path rejects it, most likely because it expects the downstream (Android `adsprpc`) driver's fd-map bookkeeping,
  which upstream doesn't implement **[I]**. The same failure happens on the signed PD and with the v75 skels.
- **"no reserved DMA memory for FASTRPC"** comes from the **CDSP** fastrpc node
  (`32300000.remoteproc:glink-edge.fastrpcglink-apps-dsp`), which has no `memory-region`. In `hamoa.dtsi` only the
  **ADSP** fastrpc node has `memory-region = <&adsp_rpc_remote_heap_mem>` + `qcom,vmids = <LPASS ADSP_HEAP>`.
  No upstream SoC dtsi (hamoa, glymur, sm8750, lemans, kodiak, …) gives the CDSP node either property. The kernel
  uses them only for the static-PD remote heap (audio PD) and SDSP memory assignment (`qcom_scm_assign_mem`), and
  for `FASTRPC_ATTR_SECUREMAP`. Neither applies to `HAP_mmap` of a dma-handle in a user PD.
  **Proposed DT fix: none.** Adding a CMA region + vmids to the CDSP node would only change remote-heap handling
  and could break the working PDs.
- **Impact:** plain offload (calculator, multithreading) works. Whether ggml-hexagon or QNN use the same
  `HAP_mmap(fd)` path is the open question. ggml-hexagon maps its buffers with `fastrpc_mmap(…, FASTRPC_MAP_FD)`
  (the `MEM_MAP` ioctl, which upstream has) **[I]**, so it may not hit this.
- Next check (cheap): `cat 0x1f > fastrpc_test.farf` in a dir listed first in `DSP_LIBRARY_PATH` gives the DSP log
  in the journal (`adspmsgd enabled`). Use the same trick with QNN or llama.cpp to see DSP-side errors.

## 3. llama.cpp: Hexagon backend vs the CPU/Vulkan baseline

**ggml-hexagon needs the Hexagon SDK. There is no open-only path:**
- The HTP side (`libggml-htp-v73.so`) is compiled with the Hexagon SDK's clang (`hexagon-clang`) against `HAP_*`,
  QuRT and the DSP C runtime headers/libs, and its FastRPC interface is generated by `qaic` (SDK-only IDL compiler).
  Upstream LLVM has a Hexagon target with HVX intrinsics, but not the QuRT/HAP headers and libraries, `qaic`, or the
  DSP-side libc++/startup objects. nixpkgs has no Hexagon SDK.
- **Hexagon SDK licence:** proprietary, free download (Qualcomm Package Manager / login); not redistributable.
  However, Qualcomm publishes **`ghcr.io/snapdragon-toolchain/arm64-linux:v0.8`** (public, linux/amd64): it contains
  Hexagon SDK 6.7.0.0, the Hexagon tools and an aarch64 Linux cross toolchain. llama.cpp's
  `docs/backend/snapdragon/linux.md` builds with it:
  ```sh
  docker run -it --rm -u $(id -u):$(id -g) -v $PWD:/workspace --platform linux/amd64 ghcr.io/snapdragon-toolchain/arm64-linux:v0.8
  cp docs/backend/snapdragon/CMakeUserPresets.json .
  cmake --preset arm64-linux-snapdragon-release -B build-snapdragon
  cmake --build build-snapdragon -j && cmake --install build-snapdragon --prefix pkg-linux
  # on the device: LD_LIBRARY_PATH=./lib ADSP_LIBRARY_PATH="./lib;/etc/qcom/dsp/cdsp" GGML_HEXAGON_DEVICES=HTP0 llama-cli -ngl 99 …
  ```
  The output has `libggml-htp-v73.so` (+ v75/v79/v81). Upstream llama.cpp at `ee46715` (2026-12-02) still lists v73.
- **Not done here:** running that container on the dev host was refused by the session's permission policy
  (`docker run`). That's the only blocker. The rest is ready: llama.cpp is cloned in the scratchpad and the preset
  exists.
- **Realistic plan (user-approved):** (1) run the container build above on the dev host (x86_64, about 15 min).
  (2) Keep the Hexagon part (`lib/libggml-htp-v73.so`) and the host libs out of the repo, in a gitignored dir
  (SDK-licensed output). (3) On NixOS, run the Ubuntu-built aarch64 binaries with
  `nix-ld`/`steam-run` or `patchelf --set-interpreter` against nixpkgs glibc. They `dlopen("libcdsprpc.so")`, so
  put `/run/current-system/sw/lib` (our fastrpc 1.0.10) on `LD_LIBRARY_PATH`. (4) Run `llama-bench -ngl 99` with
  `GGML_HEXAGON_DEVICES=HTP0` on a Q4_0 model, with the DSP FARF trick on. Expect unsigned PD (works here) and
  modest gains on v73 (the backend is tuned for v79+ and HMX on v81). Watch for the `HAP_mmap` issue from §2.
  (5) Only if it's worth it, package it as a local derivation that takes the prebuilt HTP lib as an `--impure`
  input (like `acerFirmware`), and build the host side from source with nixpkgs.

**Baseline packaged (`llm.nix`):** `pkgs/llama-cpp-oryon.nix` = nixpkgs `llama-cpp` (0.4.1 = upstream b8xxx)
with `vulkanSupport = true`, `cpuArchDynamicDispatch = false` and
`GGML_CPU_ARM_ARCH = armv8.6-a+fp16+dotprod+i8mm+bf16`.
- Why: nixpkgs' `GGML_CPU_ALL_VARIANTS` only builds i8mm (`MATMUL_INT8`) variants together with SVE
  (`armv8.6_1 = DOTPROD FP16 SVE MATMUL_INT8`). Oryon has no SVE, so the loader picked `armv8.2_2` (dotprod + fp16)
  and the SMMLA (i8mm) repack kernels for Q4_0/Q8_0 go unused. **[V]** for the selection (`load_backend: loaded CPU
  backend from …libggml-cpu-armv8.2_2.so`).
- Turnip Vulkan works (`Adreno X1-45 (turnip Mesa driver) | uma: 1 | fp16: 1 | int dot: 0 | matrix cores: none`),
  but it's slower than the CPU for small models. Use it to offload when the CPU is busy, not for speed.
- **Measured** [V] (same model, `-dev none -t 8 -r 3`, back to back): stock nixpkgs pp512 **1513 t/s**, tg128 206 t/s.
  `llama-cpp-oryon` pp512 **1723 t/s (+14 %)**, tg128 207 t/s (generation is bandwidth-bound, unchanged). The first
  run (pp256) gave 1652 → 1935 t/s (+17 %). Max zone temperature 45 °C.
- Build cost: the override isn't in cache.nixos.org, so it's built under aarch64 emulation on the dev host (llama.cpp
  + its web UI). The stock `llama-cpp-vulkan` is cached if you need a quick fallback.

## 4. QAIRT / QNN SDK

- **Download needs no login.** The "Direct Download" link from Qualcomm's AI Runtime docs works with plain HTTP:
  `curl -L -r 0-1023` returned `206`, `PK\x03\x04`, `content-range … /1543955191` (2.42.0.251225) and
  `/2351792163` (2.47.0.260601). A Nix FOD (`fetchurl` with the zip hash) is feasible. It needs one full download
  to pin the hash (not done: 1.5 GB). The version in the URL changes quarterly.
- **Licence** (`qairt/<ver>/LICENSE.pdf`, read): "AI Stack License", accepted by downloading or using. It grants
  use and copy to develop your applications, benchmarking, and distribution "solely in object code format and as
  incorporated in Your software application". There's **no standalone redistribution**, so don't commit it,
  don't push it to a public binary cache, and keep it a local, gitignored or FOD-only input. There's also a
  high-risk-use clause.
- **Contents relevant here (from the zip's central directory, read with HTTP range requests):**
  - `lib/aarch64-oe-linux-gcc11.2/`: `libQnnHtp.so`, **`libQnnHtpV73Stub.so`**, `libQnnHtpPrepare.so` (88 MB),
    `libQnnSystem.so`, `libGenie.so`, and `bin/…/qnn-net-run`, `qnn-platform-validator`, `genie-t2t-run`.
  - `lib/aarch64-ubuntu-gcc9.4/` has **only the V68 stub, no V73**, so use the `oe-linux-gcc11.2` set.
  - `lib/hexagon-v73/unsigned/libQnnHtpV73Skel.so` (+ `libqnnhtpv73.cat`, `libCalculator_skel.so`).
- **Not done:** running `qnn-platform-validator --backend dsp --testBackend` on the laptop (copy the subset to `/tmp`,
  run through nixpkgs' `ld-linux` with `LD_LIBRARY_PATH=<qairt>/lib/aarch64-oe-linux-gcc11.2:<fastrpc>/lib` and
  `ADSP_LIBRARY_PATH="<qairt>/lib/hexagon-v73/unsigned;/etc/qcom/dsp/cdsp"`). Copying the proprietary binaries to
  the laptop was refused by the session's permission policy. It's the next step, and a quick one, once the user
  approves it.

## 5. btop NPU line (patch 0002)

The NPU shows up as an extra device after the Adreno, named "Hexagon NPU", using the GPU plumbing:

| Field | Source | Without root | With root |
|---|---|---|---|
| state | `/sys/class/remoteproc/<name==cdsp>/state` | yes | yes |
| clients | processes with a `/dev/fastrpc-cdsp*` fd (`/proc/*/fd`) | own processes only | all |
| temperature | max of `nsp*` thermal zones | yes | yes |
| load | "awake %" = `100·(1 − Δ(Accumulated Duration)/(19.2 MHz·Δt))` from `/sys/kernel/debug/qcom_stats/cdsp` | n/a: the meter is replaced by "on N clients" (CPU box) / "running, N clients (load: root)" (NPU box) | meter + graph |

- CPU box line: `NPU on 0 clients        34°C` (or `NPU ■■■  12%  34°C` as root). In the full box (key `6` = gpu1),
  the meter label reads `NPU`.
- Graceful: no `cdsp` remoteproc → no device. The debugfs probe uses the `error_code` overload, because
  `/sys/kernel/debug` is 0700 and the throwing `fs::exists` would abort a non-root btop. The NPU is excluded from
  the "gpu-average" field (which is now averaged over the real GPUs only, instead of `gpus.size()`).
- Config: new `shown_gpus` value `npu`, in the default `"nvidia amd intel apple qualcomm npu"`. Configs saved with
  the two previous defaults (`… apple` and `… apple qualcomm`) also enable it. Remove `npu` to hide it.
- "Awake" isn't HVX/HMX load. Real load would need the DSP's sysMon over FastRPC (`libsysmon*_skel.so`, shipped in
  the CDSP package). Not done.
- **Laptop test** [V] (110x30 pty, `shown_boxes = "cpu gpu1"`, the legacy `"… apple qualcomm"` value, so it also
  exercises the migration path):
  - As botmain: box title `Hexagon NPU`, row `NPU running, 0 clients (load: root)  34°C`.
  - As root, with 3× `fastrpc_test` starting 1.5 s in: `NPU … 0%` → `69%` → `95%` → `99%`, NSP 33-34 °C.
- Test after deploy: `btop` → CPU box shows an `NPU` line. Run `fastrpc_test -d 3 -U 1 -t linux -a v68` in another
  terminal: clients goes 0 → 1, and as root the awake % jumps.

## 8. memlat

- Windows uses CPUCP memlat (bus DCVS) through a Qualcomm SCMI vendor protocol. Linux 7.3.3 (jglathe) has no
  memlat client, the hamoa CPU nodes have no `interconnects`, and SCMI exposes only protocols 0x13 (perf) and the
  base ones (`scmi_dev.1–4`).
- Upstream: "arm_scmi: vendors: Qualcomm Generic Vendor Extensions" (Sibi Sankar). V4 (2024-10, 5 patches incl.
  `arm64: dts: qcom: x1e80100: Enable LLCC/DDR/DDR_QOS dvfs`) and V5 (2024-11, 2 patches: protocol doc + vendor
  driver; the memlat client was split out). Reviewers (Sudeep Holla) raised firmware-interface compliance concerns.
  Johan Hovold hit `EOPNOTSUPP` on the CRD (fixed by the lowercase "memlat" algorithm string), while it probed on a
  T14s. Not merged as of this kernel.
- **Assessment:** carrying it means ~1.5k lines of out-of-tree code (vendor protocol + memlat client), a DT
  `protocol@80` node and per-CPU memlat tables (x1e80100 values, unverified on Purwa/x1p42100's CPUCP firmware), and
  rebasing on every kernel bump. The gain is moderate for memory-latency-bound work, and bwmon already scales DDR on
  bandwidth. **Not worth it now.** Revisit if a v6+ lands or jglathe picks it up. It would be a kernel rebuild in
  any case.

## Next steps

1. Deploy, then run `fastrpc-healthcheck` → expect `SignedPD Yes / UnsignedPD Yes / FastRPC Support Yes` and the
   matched build ID. Check `ls -l /etc/qcom/conf.d/aspire14.yaml` is a regular file.
2. btop: verify the NPU line as a user and as root (key `6` for the NPU box), with `fastrpc_test` running.
3. With the user's OK: QAIRT 2.42 `qnn-platform-validator --testBackend` on the CDSP (§4). Then a context-binary
   model (MediaPipe BlazeFace, ) with `qnn-net-run`.
4. With the user's OK: build ggml-hexagon in Qualcomm's public container (§3) and benchmark against
   `llama-cpp-oryon` CPU.
5. Optional: `perf` in `systemPackages` (nixpkgs `perf` works against 7.3.3), or `kernel.perf_event_paranoid=1` for
   per-user kernel profiling.

## Build

`nix build --impure --option extra-platforms aarch64-linux --no-link --print-out-paths .#nixosConfigurations.aspire14.config.system.build.toplevel`
→ `/nix/store/0dy4wblkkm1kz1wjvap417l0aiqvz7sm-nixos-system-botsnap-26.11.20260920.44a9189`. Kernel not rebuilt
(the dry run listed only btop, llama-cpp-oryon, the YAML etc entry, system-path, etc and units).
