#!/usr/bin/env bash
# Download the smallest Gemma (Gemma 3 270M IT) GGUF and verify its hash.
# Model licence: Gemma Terms of Use. Do not commit the weights.
set -euo pipefail

DEST=${1:-/tmp/opencode/npu-gemma/models}
mkdir -p "$DEST"

fetch() {
  local name=$1 url=$2 sha=$3
  if [ -f "$DEST/$name" ] && echo "$sha  $DEST/$name" | sha256sum -c --status; then
    echo "ok (cached) $name"
    return
  fi
  echo "downloading $name"
  curl -fL --retry 3 -o "$DEST/$name.tmp" "$url"
  echo "$sha  $DEST/$name.tmp" | sha256sum -c -
  mv "$DEST/$name.tmp" "$DEST/$name"
}

# Q8_0: official ggml-org quantisation, 291,545,600 B.
fetch gemma-3-270m-it-Q8_0.gguf \
  https://huggingface.co/ggml-org/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf \
  0ef57d2c838458a1952664260dcba38e5bdda37494f3af732f06e4add24068e3

# Q4_0: optional 4-bit variant, 241,574,944 B, slightly faster decode on v73.
if [ "${WITH_Q4_0:-0}" = 1 ]; then
  fetch gemma-3-270m-it-Q4_0.gguf \
    https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q4_0.gguf \
    e479ea2962bdcdc7e6321b91148b9ac2f516f649e0921412561d4936aadef158
fi

echo "models in $DEST"
ls -l "$DEST"
