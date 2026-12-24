#!/bin/sh
# Build the clean-room Acer SP/SP_VI topology (public topology m4 + our measured config).
# usage: build.sh OUT.bin [measured.json]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(realpath -m "$1"); shift
measured=${1:-$here/measured.example.json}
M4=${M4:-m4}
ALSATPLG=${ALSATPLG:-/nix/store/d095w3xq75hawil21iiiwj4aypyhkchk-alsa-utils-1.2.16/bin/alsatplg}
tmp_ar=
if [ -z "${AR:-}" ]; then
  tmp_ar=$(mktemp -d)
  trap 'rm -rf "$tmp_ar"' EXIT
  git clone -q https://github.com/linux-msm/audioreach-topology "$tmp_ar/audioreach-topology"
  git -C "$tmp_ar/audioreach-topology" checkout -q d6bb205
  ar="$tmp_ar/audioreach-topology"
else
  ar=$AR
fi
[ "$(git -C "$ar" rev-parse HEAD)" = d6bb205aca5f4b8fa6b2f44cf8b5f6a081cbf037 ]
tmp=$(mktemp -d); trap 'rm -rf "$tmp" ${tmp_ar:+$tmp_ar}' EXIT
cp -r "$ar/." "$tmp/"; cp -r "$here/src/sp" "$tmp/sp"
python3 -I "$here/sp_cleanroom.py" "$measured" 0x6053 0x61a3 > "$tmp/sp/sp_cfg.m4"
(cd "$tmp" && "$M4" -I . "$here/src/X1E80100-ACER-Aspire-14-AI-SP.m4" > tplg.conf)
cp "$tmp/tplg.conf" "${out%.bin}.conf"
"$ALSATPLG" -c "$tmp/tplg.conf" -o "$out" 2>&1 | grep -v "undefined s" || true
ls -la "$out"
