# Qwen4-35B-A3B on botsnap: CPU / GPU / NPU (llama.cpp)

_2026-12-07, Acer Aspire 14 AI (x1p42100, 8 Oryon cores, 32 GB), Adreno X1-45 (turnip, Mesa
26.2.3), Hexagon v73 CDSP. Kernel 7.3.3._

**Verdict:** the CPU is the way to run this model here, at about 15–20 t/s generating at
either size. The GPU (Vulkan) generates about 3× slower. The NPU cannot hold more than 4 of the
41 layers and adds nothing over the CPU.

## Why not Strata

The request was Strata's packs (`strata-engine/Qwen4-35B-A3B-Strata`, Compact and Balanced).
Strata (github.com/Niko1221/Strata) supports NVIDIA, AMD, Intel Arc and Apple GPUs only. Its
only Linux aarch64 engine is CUDA (for the DGX Spark), and `.strata` is its own container
format, not GGUF. The packs also mix per-expert precisions inside one layer, which a GGUF
tensor cannot represent. Strata has no Adreno or Hexagon code: a Vulkan backend was declined
(#1214), a draft Vulkan path for Intel's Arc B390 is waiting on a scope decision (#6317,
PR #6319), and Hexagon support is an open feature request (#6917). Basalt
(github.com/jesdga95/basalt) is NVIDIA Blackwell only.

So the benchmark uses the same model in llama.cpp, with Unsloth GGUFs sized like the packs.

## Models

`huggingface.co/unsloth/Qwen4-35B-A3B-GGUF`, sha256 from the Hugging Face LFS metadata,
verified after download.

| File | Bytes | sha256 |
|---|---:|---|
| `Qwen4-35B-A3B-UD-IQ2_XXS-00001-of-00002.gguf` (like Compact, 11.49 GB) | 11,876,524,128 | `514843cfeff9b3d621db01b91ede4607b8796b2a3ad84a22120914bbc1cfa295` |
| `Qwen4-35B-A3B-UD-Q4_K_S-00001-of-00002.gguf` (like Balanced, 22.64 GB) | 22,655,508,576 | `2c7ff82385a3c49321cc38c45f9f69b637d896237ee9d8111c3dbe7b6c5e79df` |
| `…-00002-of-00002.gguf` (per-layer embedding table, the same file for both) | 11,520,258,240 | `419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4` |

Architecture `qwen4exp`, 41 blocks (the last one is the MTP head, unused by llama.cpp), 256
experts with 8 active, n_embd 2048. Both answered "The capital of Denmark is" with Copenhagen
at temperature 0.

## Builds

The system's `llama-cpp-oryon` (llama.cpp `b29c606`, September) knows the `qwen4exp`
architecture but fails with `unknown pre-tokenizer type: 'qwen4'`. Qwen4 support landed in
`74e7f44` (2026-12-03, #33626); v1.1.1 (`1579b02`, 2026-12-04) is the first release with it.
nixpkgs-unstable had 1.1.0.

| Role | Build |
|---|---|
| CPU + Vulkan | nixpkgs-unstable `llama-cpp` with the source at v1.1.1, `vulkanSupport`, no dynamic dispatch, `GGML_CPU_ARM_ARCH=armv8.6-a+fp16+dotprod+i8mm+bf16` (as `pkgs/llama-cpp-oryon.nix`). Its build info shows `1715275` (v1.1.0) because nixpkgs bakes the old tag in; the source is v1.1.1. |
| NPU (and "Qualcomm toolchain" CPU) | `lab/tools/npu-gemma/build-hexagon.sh` with `COMMIT=1579b02…` (v1.1.1) in `ghcr.io/snapdragon-toolchain/arm64-linux:v0.8` |

## Results

`llama-bench -p 512 -n 128 -r 3`, 8 threads, `--repack 0` (see below), tokens per second.

| Backend | IQ2_XXS pp512 | IQ2_XXS tg128 | Q4_K_S pp512 | Q4_K_S tg128 |
|---|---:|---:|---:|---:|
| CPU, nixpkgs v1.1.1 (`--device none` for Q4_K_S) | 24.98 ± 0.22 | 15.53 ± 0.85 | 57.88 ± 0.01 | 15.52 ± 0.51 |
| CPU, Qualcomm toolchain v1.1.1 (`--device none`) | 38.57 ± 0.06 | 20.03 ± 0.11 | 52.72 ± 0.17 | 18.65 ± 0.04 |
| GPU, Vulkan, `-ngl 99` | 25.80 ± 0.22 | 5.45 ± 0.01 | OOM | OOM |
| GPU, Vulkan, `-ngl 99 --no-host 1` | 25.83 ± 0.26 | 5.30 ± 0.01 | OOM | OOM |
| NPU, `-ngl 2 --no-host 1` | 38.92 ± 0.04 | 19.55 ± 0.05 | OOM | – |
| NPU, `-ngl 4 --no-host 1` | 39.92 ± 0.11 | 18.92 ± 0.04 | – | – |

The CPU-only IQ2_XXS row of the nixpkgs build ran without `--device none` or `--repack 0`.
IQ2 types are not repacked, and the weights stayed memory-mapped.

## Failures and limits

- **CPU repack and Vulkan host buffers exhaust RAM with Q4_K_S.** With the Vulkan build, the
  CPU weights of the 22.7 GB model end up in anonymous memory (Q4_K repack and/or Vulkan host
  buffers). The first attempt grew to 25+ GB, thrashed zram, and the hardware watchdog
  (`sbsa-gwdt`, 10 s) reset the laptop. `--device none` keeps the weights memory-mapped. All later runs were
  in `systemd-run --scope -p MemoryMax=24G -p MemorySwapMax=0` plus a guard that kills
  llama.cpp below 2 GiB `MemAvailable`; those turned the remaining failures into clean
  OOM kills.
- **GPU with Q4_K_S:** OOM even with `--n-cpu-moe 20/30` and `--no-host 1`, so the weights are
  still copied in.
- **NPU address space:** full offload fails with `HTP0 buffer mapping failed … possibly out
  of IOVA space` (a 1 GB buffer). `-ngl 8` fails with `fastrpc_mmap failed`, and 4 layers is
  the most that maps. With `--no-host 0`, generation hits
  `ggml-cpu/ops.cpp:5673 GGML_ASSERT(i1 >= 0 && i1 < ne1)`. With `-ngl 0` on HTP0, it hits
  `ops.cpp:5547 GGML_ASSERT(i01 >= 0 && i01 < ne01)`. The NPU build with Q4_K_S copies the
  weights into RAM (25 GB anon) and is OOM-killed.
- **The Qualcomm toolchain build's CPU backend is faster than our i8mm nixpkgs build** for
  generation (+29 % IQ2_XXS, +20 % Q4_K_S) and for IQ2 prompt processing (+54 %). Not
  investigated yet; worth comparing compiler and flags with `pkgs/llama-cpp-oryon.nix`.

## Commands

```sh
L=~/llm/llama-1.1.1/bin                         # nix build of the v1.1.1 override
HB=~/llm/hexagon-1.1.1/pkg-linux/bin/llama-bench
hx=~/llm/qwen4/hx   # runs $HB through the Nix glibc loader with ADSP_LIBRARY_PATH (as test-llamacpp-matrix.md)
cap="systemd-run --user --scope --quiet -p MemoryMax=24G -p MemorySwapMax=0"

$cap $L/llama-bench -m $M --device none -ngl 0 -t 8 --repack 0 -p 512 -n 128 -r 3        # CPU
$cap $L/llama-bench -m $M --device Vulkan0 -ngl 99 -t 8 -p 512 -n 128 -r 3              # GPU
$cap $hx $HB -m $M --device HTP0 -ngl 4 --no-host 1 -t 8 --repack 0 -p 512 -n 128 -r 3  # NPU
$cap $hx $HB -m $M --device none -ngl 0 -t 8 --repack 0 -p 512 -n 128 -r 3              # CPU, Qualcomm build
```

Logs: `~/llm/qwen4/results/` on the laptop (not committed).
