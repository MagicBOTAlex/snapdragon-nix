#!/usr/bin/env bash
# Build llama.cpp with the ggml-hexagon backend (HTP v73) in Qualcomm's public
# container. Output goes outside git: it contains Hexagon SDK-built skels whose
# licence does not allow redistribution in this repository.
#
# Verified 2026-12-03: llama.cpp ee46715, image
# ghcr.io/snapdragon-toolchain/arm64-linux:v0.8 (Hexagon SDK 6.7.0.0),
# gave pkg-linux with libggml-htp-v73.so.
set -euo pipefail

IMAGE=${IMAGE:-ghcr.io/snapdragon-toolchain/arm64-linux:v0.8}
COMMIT=${COMMIT:-ee4671584cbb7da8a281e7ee846c61083fb63f58}
OUT=${OUT:-/tmp/opencode/npu-gemma}
SRC=

while [ $# -gt 0 ]; do
  case "$1" in
    --llama-src) SRC=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --commit) COMMIT=$2; shift 2 ;;
    *) echo "usage: $0 [--llama-src DIR] [--out DIR] [--commit SHA]" >&2; exit 2 ;;
  esac
done

mkdir -p "$OUT"
if [ -z "$SRC" ]; then
  SRC=$OUT/llama.cpp
  if [ ! -d "$SRC/.git" ]; then
    git clone https://github.com/ggml-org/llama.cpp.git "$SRC"
  fi
fi

if [ -d "$SRC/.git" ]; then
  if git -C "$SRC" cat-file -e "$COMMIT^{commit}" 2>/dev/null; then
    git -C "$SRC" checkout --detach "$COMMIT"
  else
    echo "warning: $COMMIT not in clone; using $(git -C "$SRC" rev-parse --short HEAD)" >&2
    COMMIT=$(git -C "$SRC" rev-parse --short HEAD)
  fi
fi

# The preset expects this file at the source root.
cp "$SRC/docs/backend/snapdragon/CMakeUserPresets.json" "$SRC/CMakeUserPresets.json"

docker run --rm -u "$(id -u):$(id -g)" -v "$SRC:/workspace" --platform linux/amd64 "$IMAGE" \
  bash -lc 'cd /workspace && cmake --preset arm64-linux-snapdragon-release -B build-snapdragon \
            && cmake --build build-snapdragon -j "$(nproc)" \
            && cmake --install build-snapdragon --prefix pkg-linux'

SHORT=${COMMIT:0:7}
TGZ=$OUT/llama-hexagon-$SHORT.tar.gz
tar -C "$SRC" -czf "$TGZ" pkg-linux
sha256sum "$TGZ" | tee "$TGZ.sha256"
echo "package: $TGZ"
