#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""List the PCM (front end) elements of an ALSA SoC topology binary.

pcm_id is the ALSA PCM device number on q6apm (q6apm-dai sets use_dai_pcm_id, so
soc-core uses dai_link->id = pcm_id as the device number).
Own helper for the Acer port; parses struct snd_soc_tplg_hdr / snd_soc_tplg_pcm
(include/uapi/sound/asoc.h). Usage: python3 -I tplg_pcms.py file-tplg.bin
"""
import struct
import sys

MAGIC = 0x41536F43  # "CoSA"
TYPE_PCM = 7

d = open(sys.argv[1], 'rb').read()
o = 0
while o + 36 <= len(d):
    magic, abi, ver, typ, size, vtype, psize, idx, count = struct.unpack_from('<9I', d, o)
    if magic != MAGIC:
        sys.exit('bad magic at %d' % o)
    if typ == TYPE_PCM:
        q = o + size
        for _ in range(count):
            esize, = struct.unpack_from('<I', d, q)
            name = d[q + 4:q + 48].split(b'\0')[0].decode()
            pcm_id, dai_id, pb, cap = struct.unpack_from('<4I', d, q + 92)
            priv, = struct.unpack_from('<I', d, q + esize - 4)
            print('hw:N,%d  dai_id=%d playback=%d capture=%d  %s' % (pcm_id, dai_id, pb, cap, name))
            q += esize + priv
    o += size + psize
