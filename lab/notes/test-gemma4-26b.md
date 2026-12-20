# Gemma 4 26B-A4B on botsnap (CPU)

_2026-12-03. Model: `google/gemma-4-26B-A4B-it-qat-q4_0-gguf` (`gemma-4-26B_q4_0-it.gguf`),
14.44 GB on disk, 13.43 GiB loaded, 25.23 B params (3.8 B active, MoE 8/128, 30 layers).

llama.cpp built from git master on the laptop (`8c447d5`), `-DGGML_NATIVE=ON`, CPU only, 8 threads.
30 GiB RAM: model fits with ~15 GiB in page cache; `free` showed 28 GiB available.

| test | threads | t/s |
|---|---:|---:|
| pp128 | 8 | **152.94 ± 9.20** |
| tg64 | 8 | **30.24 ± 0.53** |
| pp512 | 8 | **156.19 ± 0.32** |
| tg128 | 8 | **28.59 ± 0.55** |
| tg64 | 4 | 23.48 |

Read: prefill ~155 t/s and decode ~29–30 t/s on 8 Oryon cores — the 3.8 B active-parameter MoE
decodes an order of magnitude faster than a dense 26 B would. 8 threads is better than 4 for
decode (+29 %).

Not tested: Vulkan/GPU (build had `GGML_VULKAN=OFF`), NPU (the ggml-hexagon build is older than
gemma4 support; the 26 B weights cannot live in 8 MB VTCM anyway).

Repro:
```
scp gemma-4-26B_q4_0-it.gguf botmain@botsnap:/tmp/
/tmp/llama4/build/bin/llama-bench -m /tmp/gemma4-26b-q4_0.gguf -p 512 -n 128 -r 2 -t 8
```
