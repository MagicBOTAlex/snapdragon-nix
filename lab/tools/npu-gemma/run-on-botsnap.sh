#!/usr/bin/env bash
# Run llama.cpp with the Hexagon NPU backend on botsnap (EL1).
#
#   run-on-botsnap.sh --pkg /tmp/llm/pkg-linux --model MODEL.gguf --bench -p 512 -n 512
#   run-on-botsnap.sh --pkg ... --model ... --cli -p "Hello" -n 32
#
# CPU/Vulkan comparison (same model, installed llama-cpp-oryon):
#   llama-bench -m MODEL -ngl 0 -t 8 -p 512 -n 512    # CPU
#   llama-bench -m MODEL -ngl 99 -p 512 -n 512        # Vulkan
set -euo pipefail

PKG= MODEL= MODE=bench OPPOLL= DEVICE=HTP0
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --pkg) PKG=$2; shift 2 ;;
    --model) MODEL=$2; shift 2 ;;
    --bench) MODE=bench; shift ;;
    --cli) MODE=cli; shift ;;
    --device) DEVICE=$2; shift 2 ;;
    --oppoll) OPPOLL=$2; shift 2 ;;
    --) shift; ARGS=("$@"); break ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

[ -d "$PKG/lib" ] || { echo "--pkg must point at pkg-linux (has lib/ and bin/)" >&2; exit 2; }
[ -f "$MODEL" ] || { echo "--model not found: $MODEL" >&2; exit 2; }

# Nix glibc + libstdc++ for the Ubuntu-built aarch64 binaries. No patchelf and
# no FHS env; run them through the store loader directly.
GLIBC=$(nix build --no-link --print-out-paths "nixpkgs#glibc.out")
GCCLIB=$(nix build --no-link --print-out-paths "nixpkgs#gcc-unwrapped.lib")
LOADER=$GLIBC/lib/ld-linux-aarch64.so.1
LP=$PKG/lib:$GLIBC/lib:$GCCLIB/lib:/run/current-system/sw/lib

export ADSP_LIBRARY_PATH=$PKG/lib:/etc/qcom/dsp/cdsp
export GGML_HEXAGON_DEVICES=$DEVICE
[ -n "$OPPOLL" ] && export GGML_HEXAGON_OPPOLL=$OPPOLL

TOOL=$([ "$MODE" = cli ] && echo llama-cli || echo llama-bench)
exec "$LOADER" --library-path "$LP" "$PKG/bin/$TOOL" \
  -m "$MODEL" --device "$DEVICE" -ngl 99 "${ARGS[@]}"
