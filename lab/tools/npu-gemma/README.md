# Gemma 3 270M on the Hexagon NPU (CDSP) — reproducer

Built and measured 2026-12-03 on `botsnap` (Acer Aspire 14 AI, x1p42100), default
EL1/Gunyah boot gen 21. Full results: `notes/test-npu-gemma.md`.

Three scripts, all run from a checkout of this repo:

| Script | Where | What |
|---|---|---|
| `fetch-model.sh` | dev host | downloads the GGUF from Hugging Face and checks sha256 |
| `build-hexagon.sh` | dev host | builds llama.cpp + `libggml-htp-v73.so` inside `ghcr.io/snapdragon-toolchain/arm64-linux:v0.8` (Hexagon SDK 6.7), creates a tarball |
| `run-on-botsnap.sh` | laptop | runs the package with the NPU backend (`HTP0`) under the Nix glibc loader |
| `measure.sh` | laptop | samples wall time, CPU%, peak RSS and battery power around a command |

No proprietary Qualcomm binary is stored in git. The build output (SDK-licensed
Hexagon skel + host libs) goes to `/tmp/opencode/npu-gemma/` or another
gitignored directory. Nothing here needs a reboot and nothing runs at EL2.

## 1. Model

```sh
./tools/npu-gemma/fetch-model.sh /tmp/opencode/npu-gemma/models
```

* `gemma-3-270m-it-Q8_0.gguf` — 291,545,600 B, sha256
  `0ef57d2c838458a1952664260dcba38e5bdda37494f3af732f06e4add24068e3`,
  from `ggml-org/gemma-3-270m-it-GGUF`.
* Optional 4-bit (`Q4_0`, 241,574,944 B, sha256
  `e479ea2962bdcdc7e6321b91148b9ac2f516f649e0921412561d4936aadef158`,
  `unsloth/gemma-3-270m-it-GGUF`); a little faster on the NPU decode path.

Licence: **Gemma Terms of Use** (model card `license: gemma`; not OSI, but use
and redistribution of the model are allowed under those terms). The scripts
only download it; do not commit the weights.

## 2. Build (dev host, needs Docker)

```sh
./tools/npu-gemma/build-hexagon.sh \
  --llama-src /tmp/opencode/t3/llama.cpp \
  --out /tmp/opencode/npu-gemma
```

Pinned upstream commit: `ee4671584cbb7da8a281e7ee846c61083fb63f58` (2026-12-02),
llama.cpp `1.1.0-dev`. It produces
`/tmp/opencode/npu-gemma/llama-hexagon-ee46715.tar.gz` (~21 MB) containing
`bin/llama-cli`, `bin/llama-bench`, the host libs and `libggml-htp-v73.so`.
The container image is public and already pulled on the dev host (5.2 GB).

## 3. Run (laptop)

Copy the tarball + model over, then:

```sh
tar -C /tmp/llm -xzf /tmp/llama-hexagon-ee46715.tar.gz
./tools/npu-gemma/run-on-botsnap.sh \
  --pkg /tmp/llm/pkg-linux \
  --model /tmp/gemma-3-270m-it-Q4_0.gguf \
  --bench -p 512 -n 512 -r 5
```

What the wrapper does (all of it is needed on NixOS):

* runs the Ubuntu-built aarch64 binaries through the Nix glibc loader
  (`nix build nixpkgs#glibc.out`; no patchelf, no FHS env, no rebuild);
* puts `pkg/lib`, the Nix glibc, Nix gcc's `libstdc++` and
  `/run/current-system/sw/lib` (our `fastrpc` 1.0.10 `libcdsprpc.so`) on the
  library path;
* `ADSP_LIBRARY_PATH=pkg/lib:/etc/qcom/dsp/cdsp` so FastRPC finds both
  `libggml-htp-v73.so` and Acer's `fastrpc_shell_unsigned_3`;
* `GGML_HEXAGON_DEVICES=HTP0` and `--device HTP0 -ngl 99`.

`GGML_HEXAGON_OPPOLL=0` switches the completion wait from the default 50 ms
hybrid poll to a blocking wait: decode ~10 % slower, CPU 93 % → 9 %. Set it
with `--oppoll 0` (or `--oppoll 50` for the default).

For CPU/Vulkan comparison use the installed `llama-bench` (llama-cpp-oryon):
`llama-bench -m MODEL -ngl 0 -t 8 …` (CPU) and `-ngl 99 …` (Vulkan).

## 4. Known pitfalls

* `failed to load libcdsprpc.so` → add `/run/current-system/sw/lib` (done by
  the wrapper).
* `Available devices: (none)` → `ADSP_LIBRARY_PATH` lacks `pkg/lib`, or the
  CDSP is not running (`fastrpc-healthcheck`).
* The 0x4e failure of `fastrpc_test`'s `libhap_example` (a DSP-side
  `HAP_mmap` limitation) does **not** affect this backend: ggml-hexagon maps
  its buffers through FastRPC `MEM_MAP`, not `HAP_mmap(fd)`.
* Do not run `cdsprpcd` at EL2, and do not `modprobe -r qrtr_mhi`.
