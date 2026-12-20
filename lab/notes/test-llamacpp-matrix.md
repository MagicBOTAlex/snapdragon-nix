# T10 — llama.cpp backend matrix on `botsnap` (CPU / Vulkan / HTP0 / hybrids)

_2026-12-03, 04:52–04:58 CET. Acer Aspire 14 AI (A14-11M), Snapdragon X X1-26-100
(`x1p42100`), 8 Oryon cores, Adreno X1-45 (turnip/Mesa 26.2.3), Hexagon v73 CDSP.
Boot: **generation 31**, `/nix/store/z9xwd11pqbwcxa0s98yl69yb621akksq-nixos-system-botsnap-…`,
kernel 7.3.3, entry `nixos-3a432946…`. No reboot during the run._

Markers: **[V]** verified on the laptop, **[I]** inferred.

**Verdict in one paragraph (details §8): full HTP0 offload is the best prefill path
(11.2–11.4 k t/s, 12× the CPU and 11× Vulkan) and CPU is the best decode path
(234 t/s Q8_0, 263 t/s Q4_0; the NPU is 0.6–0.7× CPU, Vulkan 0.25–0.29×).
The hybrid splits are strictly worse than both pure modes at both phases, and
Vulkan+NPU cannot be combined at all. So the useful shape is "prefill on the
NPU, decode on 4–8 CPU threads" — which llama.cpp cannot switch per phase.**

---

## 1. Builds (exact, verified)

| Role | Build | Binary | Notes |
|---|---|---|---|
| CPU + Vulkan | `llama-cpp-oryon 0.4.1`, llama.cpp `b29c606 (10964)`, ggml `0.24.0` | `/run/current-system/sw/bin/llama-bench` → `/nix/store/in9q6mpy71iv400hi4rh6qh3gdcjks87-llama-cpp-oryon-0.4.1/bin/llama-bench` | nixpkgs `llama-cpp` + `vulkanSupport = true`, `cpuArchDynamicDispatch = false`, `GGML_CPU_ARM_ARCH=armv8.6-a+fp16+dotprod+i8mm+bf16` (`pkgs/llama-cpp-oryon.nix`); Vulkan backend `libggml-vulkan.so.0.24.0` |
| HTP0 (NPU) | `ggml-hexagon`, llama.cpp `ee46715 (1)`, ggml `1.1.1` | `/tmp/llm/pkg-linux/bin/llama-bench` | built in `ghcr.io/snapdragon-toolchain/arm64-linux:v0.8` (Hexagon SDK 6.7), skel `libggml-htp-v73.so`; Ubuntu aarch64 binary via the Nix glibc loader. **No Vulkan backend in this package** |

Two separate binaries, two different ggml ABIs (`0.24.0` vs `1.1.1`). This is why
configuration 5 cannot work (§5).

```
ggml_vulkan: 0 = Adreno X1-45 (turnip Mesa driver) | uma: 1 | fp16: 1 | ... | matrix cores: none
Available devices:  Vulkan0: Adreno X1-45 (23601 MiB, 23601 MiB free)
ggml-hex: Hexagon Arch version v73, DMA64 disabled
Available devices:  HTP0: Hexagon (0 MiB, 0 MiB free)
```

## 2. Models (verified on the laptop, sha256)

| File | Size (B) | sha256 |
|---|---:|---|
| `/tmp/llm/gemma-3-270m-it-Q8_0.gguf` | 291 545 600 | `0ef57d2c838458a1952664260dcba38e5bdda37494f3af732f06e4add24068e3` |
| `/tmp/llm/gemma-3-270m-it-Q4_0.gguf` | 241 574 944 | `e479ea2962cdc7e6321b91148b9ac2f516f649e0921412561d4936aadef158` |

llama.cpp reports **19** transformer blocks for this model. "50 %" / "75 %" HTP
splits are `-ngl 10` (10/19) and `-ngl 14` (14/19); the oryon build rejects a
fractional `-ngl` (`-ngl 0.5` → help + exit).

## 3. Protocol

* `llama-bench -p 512 -n 128`, other batch parameters at defaults
  (`-b 2048 -ub 512`), **3 process runs** per configuration, each with `-r 3`
  (9 samples). Reported: mean of the three run means ± sample stdev across runs.
* Sequential, one configuration at a time, 2 s pause between configurations,
  no other load, all on one boot.
* CPU time is exact (`bash times`, child rusage), so CPU% is percent of one core
  over the **whole process** (model load included) — 800 % would be all 8 cores.
  RSS is peak `VmHWM`. Power sampled from `qcom-battmgr-bat/power_now`.
* **Sampler caveat [V]:** a first pass used a 50 ms forking sampler
  (`awk`/`cat`/`pgrep` per sample, ~100 forks/s). It depressed 8-thread decode
  from 236 to 137 t/s (‑42 %) with 4 threads unaffected. All numbers below use a
  200 ms builtin-only sampler (`sleep` is the only fork). The same binary and
  arguments give 236.7 t/s bare and 236 ± 19 with the light sampler.
* NPU rows: `GGML_HEXAGON_OPPOLL` unset (50 ms hybrid poll) vs `0` (blocking).
  `/run/npu-load` sampled at 5 Hz. The `npu-load` monitor (T8) **must be stopped
  for partial offload** (§5).

## 4. Exact commands

```sh
GLIBC=/nix/store/m54cs0m994hc3n9lax7sg98sgy729qsa-glibc-2.42-84
GCCLIB=/nix/store/z4dhi8qqsc1jkwm90g0wxqzsbnp6xdy2-aarch64-unknown-linux-gnu-gcc-15.3.0-lib
PKG=/tmp/llm/pkg-linux
export ADSP_LIBRARY_PATH=$PKG/lib:/etc/qcom/dsp/cdsp
export GGML_HEXAGON_DEVICES=HTP0
hx() { $GLIBC/lib/ld-linux-aarch64.so.1 \
  --library-path "$PKG/lib:$GLIBC/lib:$GCCLIB/lib:/run/current-system/sw/lib" "$@"; }
B=/run/current-system/sw/bin/llama-bench; HB=$PKG/bin/llama-bench
M8=/tmp/llm/gemma-3-270m-it-Q8_0.gguf; M4=/tmp/llm/gemma-3-270m-it-Q4_0.gguf

$B  -m $M -ngl 0  -t 8 -p 512 -n 128 -r 3                       # CPU 8t
$B  -m $M -ngl 0  -t 4 -p 512 -n 128 -r 3                       # CPU 4t
$B  -m $M -ngl 99 -t 8 --device Vulkan0 -p 512 -n 128 -r 3      # GPU 100 %
$B  -m $M -ngl 10 -t 8 --device Vulkan0 -p 512 -n 128 -r 3      # CPU+GPU 50 %
hx $HB -m $M --device HTP0 -ngl 99 -p 512 -n 128 -r 3           # NPU, default poll
GGML_HEXAGON_OPPOLL=0 hx $HB -m $M --device HTP0 -ngl 99 -p 512 -n 128 -r 3
hx $HB -m $M --device HTP0 -ngl 10 -p 512 -n 128 -r 3           # NPU 50 % (+CPU)
hx $HB -m $M --device HTP0 -ngl 14 -p 512 -n 128 -r 3           # NPU 75 % (+CPU)
hx $HB -m $M --device Vulkan0,HTP0 -ngl 99 -ts 1,1 -p 512 -n 128 -r 3   # §5
```

Each was wrapped by `runmeas2.sh <label> -- <cmd>` (prints
`label,rc,wall_ms,cpu_ms,cpu_pct,peak_rss_kb,pw_avg_uw,pw_max_uw,load_max`).
Raw data: `/tmp/t10/results2.csv`, `/tmp/t10/bench2.csv`, `/tmp/t10/runs/`.

## 5. Can two offload backends be combined? **No — N/A, with proof**

**(a) Device name rejected.** The NPU binary has no Vulkan backend, so:

```text
$ hx $HB -m $M8 --device Vulkan0,HTP0 -ngl 99 -ts 1,1 -p 512 -n 128 -r 3
error: invalid device: Vulkan0
error: invalid parameter for argument: --device
rc=1
```

`--list-devices` on that binary lists only `HTP0`.

**(b) Cannot graft the Vulkan backend in.** `GGML_BACKEND_PATH` accepts a backend
`.so` file, not a directory; pointing it at the oryon Vulkan library gives:

```text
load_backend: failed to find ggml_backend_init in .../libggml-vulkan.so
Available devices:  HTP0: Hexagon (0 MiB, 0 MiB free)
rc=0
```

The symbol/ABI does not exist in the ggml `0.24.0` library that the ggml `1.1.1`
runtime expects. **Verdict: two offload backends cannot be combined; configuration
5 is N/A on this build.** A combined binary would need a single llama.cpp build
with both Vulkan and the Hexagon SDK backend enabled (not attempted: the
snapdragon container does not ship the Vulkan SDK, and this was a bounded probe).

### Partial HTP offload: works only with the `npu-load` monitor stopped

With `npu-load` active, every partial-offload process aborts (`rc=134`, SIGABRT):

```text
ggml-hex: HTP0 buffer mapping failed : domain_id 100000 size 536875008 fd 24 error 0x00000001
ggml-hex: HTP0 possibly out of IOVA space, try --no-host
terminate called after throwing an instance of 'std::runtime_error'
  what():  ggml-hex: fastrpc_mmap failed (see log for details)
```

Reproduced with `-ngl 1`, `-ngl 10`, `-ngl 18`, both GGUFs, `-p 8 -n 1` and
`-p 512 -n 128`, and with `--no-host 1` (same failure). With
`systemctl stop npu-load`, all 12 hybrid runs succeed. So the HTP split is
functional, but the T8 monitor's FastRPC session takes the mapper headroom the
partial-offload buffers need. Note: `q6` cannot be sampled in that mode for the
same reason — the monitor is the thing that must be off.

### FastRPC IOVA is not reclaimed between processes

Full offload also stops working after a number of *processes* on one CDSP boot:
a fresh CDSP ran 8 full-offload sessions, the 9th aborted with the same
`error 0x00000001` / `fastrpc_mmap failed`; `echo stop/start >
/sys/class/remoteproc/remoteproc1/state` restored it. Aborted partial runs appear
to consume the same budget: on the first boot, 6 full sessions plus 6 aborted
partial runs were enough to make the next full run fail. **[V] behaviour;
[I] "leak"** — the kernel only logs `fastrpc-cb … failed to map buffer, fd = N`. Practical consequence: a
process-per-run benchmark needs a CDSP restart every ~6–8 NPU runs. The numbers
below were taken in batches that started from a freshly restarted CDSP.

## 6. Results

Mean ± stdev over 3 process runs (`-r 3` each). CPU% = whole-process average;
RSS = peak `VmHWM`; wall = mean process wall time. Power `power_now` = 0 on AC.

| config | pp512 t/s | tg128 t/s | CPU% | RSS | notes |
|---|---:|---:|---:|---:|---|
| Q8_0 CPU 8t (`-ngl 0 -t 8`) | 905.2 ± 7.6 | 234.0 ± 19.7 | 310 | 470 MB | wall 5.2 s; decode is noisy (±8 %) |
| Q8_0 CPU 4t (`-ngl 0 -t 4`) | 907.3 ± 12.3 | 234.2 ± 23.3 | 192 | 470 MB | same decode as 8t, half the CPU |
| Q8_0 GPU Vulkan 100 % (`-ngl 99`) | 1008.6 ± 1.2 | 67.2 ± 0.9 | 89 | 463 MB | wall 9.0 s; decode 0.29× CPU |
| Q8_0 CPU+GPU 50 % (`-ngl 10`) | 946.7 ± 2.1 | 83.6 ± 1.5 | 229 | 470 MB | best GPU decode, still 0.36× CPU |
| Q8_0 NPU HTP0 100 % (`-ngl 99`) | **11229.1 ± 14.2** | 149.8 ± 0.2 | 101 | 233 MB | wall 3.4 s; default 50 ms poll |
| Q8_0 NPU HTP0 100 %, OPPOLL=0 | 10971.4 ± 29.6 | 129.6 ± 0.2 | 25 | 233 MB | blocking wait; −14 % decode, −¾ core |
| Q8_0 CPU+NPU 50 % (`-ngl 10`) | 5676.1 ± 111.4 | 73.3 ± 0.9 | 488 | 285 MB | **needs npu-load stopped**; wall 6.4 s |
| Q8_0 CPU+NPU 75 % (`-ngl 14`) | 7079.8 ± 136.1 | 89.6 ± 2.8 | 384 | 262 MB | needs npu-load stopped; wall 5.3 s |
| Q8_0 GPU+NPU (`Vulkan0,HTP0`) | N/A | N/A | — | — | `invalid device: Vulkan0` (§5) |
| Q4_0 CPU 8t (`-ngl 0 -t 8`) | 932.1 ± 12.8 | **262.8 ± 5.0** | 298 | 470 MB | wall 4.9 s |
| Q4_0 CPU 4t (`-ngl 0 -t 4`) | 946.6 ± 5.3 | 252.9 ± 16.2 | 192 | 470 MB | wall 4.8 s |
| Q4_0 GPU Vulkan 100 % (`-ngl 99`) | 1039.3 ± 2.7 | 62.8 ± 0.4 | 85 | 463 MB | wall 9.4 s |
| Q4_0 CPU+GPU 50 % (`-ngl 10`) | 983.0 ± 9.3 | 80.8 ± 3.2 | 228 | 470 MB | wall 8.0 s |
| Q4_0 NPU HTP0 100 % (`-ngl 99`) | **11354.0 ± 6.8** | 186.3 ± 0.5 | 98 | 233 MB | wall 3.0 s; default poll |
| Q4_0 NPU HTP0 100 %, OPPOLL=0 | 11124.6 ± 21.6 | 157.3 ± 1.3 | 27 | 233 MB | wall 3.4 s |
| Q4_0 CPU+NPU 50 % (`-ngl 10`) | 5762.8 ± 45.1 | 76.3 ± 0.1 | 508 | 259 MB | needs npu-load stopped; wall 6.1 s |
| Q4_0 CPU+NPU 75 % (`-ngl 14`) | 7111.7 ± 15.9 | 96.4 ± 1.9 | 399 | 247 MB | needs npu-load stopped; wall 4.9 s |
| Q4_0 GPU+NPU (`Vulkan0,HTP0`) | N/A | N/A | — | — | `invalid device: Vulkan0` (§5) |

### NPU utilization corroboration (`/run/npu-load`, q6 in %)

| config | q6 peak, run 1/2/3 | idle q6 | note |
|---|---|---|---|
| Q8_0 HTP0 100 % (poll) | 98.65 / 98.67 / 98.69 | 0.04 % | plateaus at the top of the range |
| Q8_0 HTP0 100 %, OPPOLL=0 | 91.92 / 92.58 / 92.66 | 0.04 % | blocking waits leave small gaps |
| Q4_0 HTP0 100 % (poll) | 98.33 / 98.34 / 98.34 | 0.04 % | |
| Q4_0 HTP0 100 %, OPPOLL=0 | 91.42 / 91.45 / 92.28 | 0.04 % | |

The metric moves from 0.04 % idle to ≥91 % during every full-offload run, so the
T8 counter is corroborated under a real known load. Peak is 98.7 % rather than
~87 %: the ~87 % figure would be a plateau average; the sampled peak is higher.
Hybrid rows have no q6 by construction (the monitor must be stopped, §5).

### Cross-checks

* CPU 8t/Q8_0 decode 234 t/s agrees with T3 (231.8 ± 8.2 on gen 21) — 1 %.
* NPU Q8_0 prefill 11229 vs T3's 11156 — 0.7 %. Decode 149.8 vs T3's 157.4
  (−5 %); the whole NPU batch in this run is ~5 % under an earlier batch on the
  same boot (159.7 t/s), with NSP at 35–36 °C (no thermal throttle). Reported
  numbers are the final uniform batch; the ± is within-batch.
* GPU prefill 1009 vs T3's 1009, decode 67.2 vs 65.1 — consistent.

## 7. Evidence log

| Time | Event |
|---|---|
| 04:36 | boot into gen 31 (`z9xwd11…`); default entry `nixos-3a432946…`; `npu-load` active |
| 04:38–04:43 | first matrix pass (48 runs) — later discarded: 8t CPU rows depressed by the heavy sampler and post-boot warm-up |
| 04:44 | partial-offload failures diagnosed; CDSP restarted to clear mappings |
| 04:52–04:56 | final uniform matrix: stage 1 (CPU/GPU/NPU) + stage 2 (hybrids, `npu-load` stopped) |
| 04:57–04:58 | NPU batches re-run after CDSP restarts (IOVA budget, §5) |
| 04:58 | CDSP restarted, final sanity run OK, `npu-load` active, no SSR in dmesg, no T10 processes left |

Temperatures: CPU 33.9–40.6 °C, NSP 33.1–38.2 °C, GPU 33.1–38.2 °C over the
session; no throttling observed. Power: `STATUS=Not charging`, `POWER_NOW=0`
(µW) before and after every run — **not measurable on AC**, reported as 0, not a
measured zero.

## 8. Verdict — what is actually useful

**Prefill: full HTP0 offload, unambiguously.** 11.2 k t/s (Q8_0) / 11.4 k t/s
(Q4_0) is 12.4× the CPU (905/932) and 11.1× Vulkan (1009/1039), at 101 % CPU
(one polling core) or 25 % with `OPPOLL=0`. If the CPU is needed during a long
prompt, `OPPOLL=0` costs 14 % of prefill and frees three quarters of a core.
The catch is operational, not performance: ~8 processes per CDSP boot before the
FastRPC mapper wedges, and `npu-load` must be off for any split.

**Decode: CPU, and only 4 threads.** 234 t/s (Q8_0) / 263 t/s (Q4_0) from four
Oryon cores; 8 threads give the same within noise, so `-t 4` is the better
choice (leaves four cores free for everything else). NPU decode is 0.6–0.7× CPU
(149.8/186.3), Vulkan 0.25–0.29× (67.2/62.8), and GPU+CPU 50 % reaches only
83.6/80.8 — the Vulkan split helps *relative to pure Vulkan* (+24–29 %) but is
still 2.8× below the CPU.

**Hybrids are not a substitute for a phase switch.** Putting 50 % or 75 % of the
layers on the HTP gives 5.7–7.1 k t/s prefill (51–63 % of full offload) and
73–96 t/s decode (31–37 % of CPU), with 4–5 cores busy. The linear prefill gain
with layer count (5676 → 7080 → 11229) shows the split behaves as expected, but
it loses on both axes simultaneously — the opposite of what a prefill/decode
hybrid is for. The useful product shape remains "prefill on HTP0, decode on
4 CPU threads", which llama.cpp has no per-phase device switch for; today that
means two processes (a prompt pass then a CPU continuation), not `-ngl` tinkering.

**GPU+NPU:** impossible in this build (§5). A single binary with both backends
is the only path, and it is not worth building for a 270 M model where Vulkan is
already slower than the CPU at decode and only +11 % at prefill.
