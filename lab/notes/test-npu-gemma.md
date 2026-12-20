# Task 3 — Gemma 3 270M on the Hexagon NPU (CDSP), EL1

_2026-12-03, `botsnap` (Acer Aspire 14 AI, x1p42100), default boot gen 21
(`9k6wvf0dw5jygr6ihwk425y4g0d6k8gq`, EL1/Gunyah). No reboot, no config change,
no files written outside `/tmp` on the laptop. NPU work is on the **CDSP**
(`remoteproc1`, domain `nsp1000`), not the ADSP._

**Verdict: PASS.** llama.cpp's `ggml-hexagon` backend runs Gemma 3 270M IT
end-to-end on the NPU with the unsigned PD, 19/19 layers on HTP0. Prompt
processing is **11–12× faster** than the CPU; token generation is **0.6–0.7×**
the CPU (i.e. slower). No `HAP_mmap` 0x4e on this path, so the QAIRT/QNN
fallback was not needed.

Markers: **[V]** verified on the laptop, **[I]** inferred.

## 1. Model

Smallest current Gemma: **Gemma 3 270M IT** (268.10 M params).

| File | Size (B) | sha256 | Source |
|---|---:|---|---|
| `gemma-3-270m-it-Q8_0.gguf` | 291,545,600 | `0ef57d2c838458a1952664260dcba38e5bdda37494f3af732f06e4add24068e3` | `huggingface.co/ggml-org/gemma-3-270m-it-GGUF` |
| `gemma-3-270m-it-Q4_0.gguf` | 241,574,944 | `e479ea2962bdcdc7e6321b91148b9ac2f516f649e0921412561d4936aadef158` | `huggingface.co/unsloth/gemma-3-270m-it-GGUF` |

Licence: **Gemma Terms of Use** (model card `license: gemma`). Not OSI, but
local use and redistribution under those terms are allowed. Weights stay out of
git; `tools/npu-gemma/fetch-model.sh` downloads and verifies them.

## 2. Baseline on the running boot

```sh
$ cat /sys/class/remoteproc/remoteproc*/name /sys/class/remoteproc/remoteproc*/state
adsp cdsp
running running
$ fastrpc-healthcheck | tail -6
DSP build ID      : CDSP.HT.2.9.c1-00046-HAMOA-1_20250122_010216
DSP      State      SignedPD  UnsignedPD* FastRPC Support
CDSP     Online     Yes       Yes         Yes
$ fastrpc_test -d 3 -U 1 -t linux -a v68
[FAIL] libhap_example.so (error code: 0x4e)   # known DSP-side HAP_mmap issue
[PASS] libmultithreading.so
Total tests run: 3  Passed: 2  Failed: 1
```

This reproduces the documented state (
`notes/npu-cpu-extras.md`): unsigned PDs work on the retail firmware, and
`libhap_example` 0x4e is a DSP-side `HAP_mmap(fd)` limitation, unrelated to
what llama.cpp uses. **[V]**

## 3. Build — `ggml-hexagon` (path a)

No open-toolchain-only build exists, so this uses Qualcomm's public container.
Nothing proprietary is committed.

```sh
# dev host
cd /tmp/opencode/t3
git clone --depth 1 https://github.com/ggml-org/llama.cpp.git   # ee46715, 2026-12-02
cd llama.cpp
cp docs/backend/snapdragon/CMakeUserPresets.json .
docker run --rm -u $(id -u):$(id -g) -v "$PWD:/workspace" --platform linux/amd64 \
  ghcr.io/snapdragon-toolchain/arm64-linux:v0.8 bash -lc '
    cd /workspace && cmake --preset arm64-linux-snapdragon-release -B build-snapdragon &&
    cmake --build build-snapdragon -j 16 &&
    cmake --install build-snapdragon --prefix pkg-linux'
```

Result **[V]**:

* image `ghcr.io/snapdragon-toolchain/arm64-linux:v0.8` (id `3be65949f67b`,
  5.22 GB), Hexagon SDK 6.7.0.0, tools 21.0.04, clang 21.1.8;
* `libggml-htp-v73.so`, `libggml-hexagon.so`, `libggml-cpu.so`,
  `bin/llama-cli`, `bin/llama-bench`; build `ee46715` (1.1.0-dev);
* `pkg-linux.tar.gz` 21 MB, sha256
  `b4cf10498ff5198edd1528f9ff8c934e26cbe2f3de92f258e0319037154627ea`.

Reproducer: `tools/npu-gemma/build-hexagon.sh` (pins the commit, writes only to
`/tmp/opencode/npu-gemma` or `$OUT`).

### Running it on NixOS

The binaries are Ubuntu-aarch64; NixOS has no `/lib64/ld-linux`. No patchelf or
rebuild was needed — run them through the Nix glibc loader:

```sh
GLIBC=$(nix build --no-link --print-out-paths nixpkgs#glibc.out)
GCCLIB=$(nix build --no-link --print-out-paths nixpkgs#gcc-unwrapped.lib)
LP=pkg-linux/lib:$GLIBC/lib:$GCCLIB/lib:/run/current-system/sw/lib
export ADSP_LIBRARY_PATH=pkg-linux/lib:/etc/qcom/dsp/cdsp
export GGML_HEXAGON_DEVICES=HTP0
$GLIBC/lib/ld-linux-aarch64.so.1 --library-path "$LP" \
  pkg-linux/bin/llama-cli -m MODEL --device HTP0 -ngl 99 -p "..." -n 32
```

Three non-obvious requirements **[V]**:

1. `/run/current-system/sw/lib` on the path: the backend `dlopen`s
   `libcdsprpc.so`, which lives in our `fastrpc` 1.0.10 package. Without it:
   `failed to load libcdsprpc.so` and `Available devices: (none)`.
2. `ADSP_LIBRARY_PATH` must contain both `pkg-linux/lib` (for
   `libggml-htp-v73.so`) and `/etc/qcom/dsp/cdsp` (for Acer's
   `fastrpc_shell_unsigned_3`).
3. The Nix glibc must be new enough: nixpkgs 26.11's glibc 2.42 loads the
   Ubuntu-built objects fine.

Wrapped as `tools/npu-gemma/run-on-botsnap.sh`.

## 4. Proof it is on the NPU

```text
ggml-hex: HTP0 new session : session-id 0 domain-id 100000
  uri file:////tmp/llm/pkg-linux/lib/libggml-htp-v73.so?htp_iface_skel_handle_invoke&_dom=nsp1000
ggml-hex: HTP0 hwinfo: threads 6, hvx 4, hmx 1, vtcm 8 MB
ggml-hex: HTP0 op batching: n-bufs 64 n-tensors 8206 n-ops 2048 vmem 3137380352
load_tensors: offloaded 19/19 layers to GPU
llama_kv_cache: layer 5/11/17 dev = HTP0
```

The session opens an **unsigned** PD (`file://` + unsigned shell, no
`-secure` node), the skel is `libggml-htp-v73.so`, and all 19 layers plus KV
cache are on HTP0. After all runs the CDSP is still `running` and dmesg has no
SSR/crash (`dmesg | grep -icE 'cdsp.*(crash|fatal)|ssr'` → `0`). **[V]**

Generation is coherent, e.g. Q4_0, `-n 48`:

```text
> Write one sentence about the Hexagon NPU.
The Hexagon NPU is a powerful multi-purpose research device that leverages its
combination of quantum computing and advanced materials science to tackle
challenging problems.
[ Prompt: 768.5 t/s | Generation: 166.2 t/s ]
```

(Factual nonsense is the 270M model, not the backend.)

## 5. Numbers

`llama-bench`, same model and boot, `-p 512 -n 512 -r 5` unless noted.
CPU% and RSS from `tools/npu-gemma/measure.sh` (samples `/proc/<pid>/stat` and
status every 0.5 s). CPU = installed `llama-cpp-oryon` (nixpkgs b29c606,
i8mm build), `-ngl 0 -t 8`; Vulkan = same binary `-ngl 99` (turnip).

### Q8_0 (291.5 MB)

| Backend | pp512 (t/s) | tg512 (t/s) | CPU % | Peak RSS | wall |
|---|---:|---:|---:|---:|---:|
| **NPU HTP0** (default poll) | **11,156 ± 17** | 157.4 ± 2.8 | 93 % | 61 MB | 34.2 s (r=10) |
| **NPU HTP0** (`OPPOLL=0`) | 10,963 ± 113 | 142.5 ± 1.1 | **9 %** | 61 MB | 19.2 s |
| CPU (8 thr) | 891 ± 28 | **231.8 ± 8.2** | 545 % | 482 MB | 15.9 s |
| Vulkan (turnip) | 1,009 ± 2 | 65.1 ± 0.7 | 101 % | 520 MB | 44.8 s |

### Q4_0 (241.6 MB)

| Backend | pp512 (t/s) | tg512 (t/s) | CPU % | Peak RSS |
|---|---:|---:|---:|---:|
| **NPU HTP0** (default poll) | **11,254 ± 23** | 168.5 ± 0.1 | — | — |
| **NPU HTP0** (`OPPOLL=0`) | 10,967 ± 137 | 145.6 ± 0.4 | 11 % | 61 MB |
| CPU (8 thr) | 983 ± 4 | **285.5 ± 13.1** | — | — |

Ratios (Q4_0): NPU prompt **11.5×** CPU, NPU decode **0.59×** CPU. Q8_0:
**12.5×** prompt, **0.68×** decode. NPU prefill also beats Vulkan by ~11×.

Interpretation **[I]**:

* The v73 HTP has HVX but the backend is tuned for HMX (v79+/8 Elite); decode
  of a 270M model is dominated by per-token dispatch and is slower than eight
  Oryon cores. Prefill is a batched matmul and wins big.
* `GGML_HEXAGON_OPPOLL` defaults to a 50 ms hybrid poll; it buys ~10 % decode
  speed for ~0.9 of a CPU core. `OPPOLL=0` blocks instead (CPU 93 % → 9 %,
  decode 157 → 142 t/s). Use `OPPOLL=0` when the CPU is needed for anything
  else; for pure batch prefill the polling default is fine.
* Peak RSS is only 61 MB because weights and KV live in DSP/SMMU memory; the
  CPU backend needs 482 MB and Vulkan 520 MB.

### Power

`power_now` could **not** be measured: the laptop is on USB-C power at 100 %
and reports `POWER_SUPPLY_POWER_NOW=0`, `STATUS=Not charging` (upower shows no
battery power either). Unplugging needs physical access, which this session did
not have. The value above is therefore *not* a power comparison; it is the
exact blocker. `power_now` is 0 µW before, during and after all runs **[V]**.

No thermal throttling was seen (runtime < 45 s per run); NSP zones sat at
~38–39 °C before the runs.

## 6. Order of attempts / what was not needed

* **(a) ggml-hexagon — PASS.** Built and run as above.
* **(b) QNN/QAIRT + ONNX Runtime QNN EP — not attempted.** Path (a) works, and
  the plan says stop at the first working backend. No 2.35 GB SDK download was
  made.
* **(c) `HAP_mmap` 0x4e — not hit.** Confirmed: `libhap_example` still fails
  0x4e (DSP-side), while ggml-hexagon maps its
  buffers via FastRPC `MEM_MAP`; all sessions opened and ran. The 0x4e blocker
  does **not** apply to this backend. **[V]**

`cdsprpcd` was never started. No EL2 boot, no reboot, no qrtr_mhi unload, no
pinctrl read.

## 7. Remaining / next queries

1. Power comparison needs the laptop on battery: repeat the two bench commands
   and sample `qcom-battmgr-bat/power_now` (script already prints it).
2. QNN path for a like-for-like number (`qnn-net-run` + ONNX Gemma) — only
   worth it if a v73-tuned graph is expected to fix the decode gap.
3. A v79+/v81 device (8 Elite/X2) is where ggml-hexagon's HMX path should
   actually beat the CPU; v73 is the wrong generation for decode speed.
4. Prefill offload is already useful: prompt processing 11–12× CPU with the
   CPU left free (`OPPOLL=0`). A hybrid split (prefill HTP, decode CPU) is the
   obvious product shape, but llama.cpp has no such per-phase device switch.

## 8. Artifacts

| Path | Content |
|---|---|
| `tools/npu-gemma/README.md` | how to reproduce |
| `tools/npu-gemma/fetch-model.sh` | model download + sha256 |
| `tools/npu-gemma/build-hexagon.sh` | container build, pinned `ee46715` |
| `tools/npu-gemma/run-on-botsnap.sh` | loader/env wrapper (HTP0 / OPPOLL) |
| `tools/npu-gemma/measure.sh` | CPU%, peak RSS, battery power sampler |

Build/run logs from this session (not committed): `/tmp/opencode/t3/build.log`,
`/tmp/opencode/t3/llama.cpp/pkg-linux/`, `/tmp/llm/` and the two GGUFs on the
laptop (wiped by reboot).
