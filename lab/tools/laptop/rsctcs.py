#!/usr/bin/env python3
# Contents of the apps RSC's TCSes (what RPMh applies on its own when the CPU
# subsystem enters/leaves sleep), with cmd-db names. Root + iomem=relaxed.
#   rsctcs.py [TAG]   -> stdout, and /var/tmp/tcs-TAG.txt with TAG
# Layout from hamoa.dtsi: drv-2 at 0x17520000, tcs-offset 0xd00,
# tcs-config ACTIVE 3, SLEEP 2, WAKE 2 (TCS 0-2 active, 3-4 sleep, 5-6 wake).
import mmap, os, re, sys

BASE, TCS_OFF = 0x17520000, 0xD00
KINDS = ["active"] * 3 + ["sleep"] * 2 + ["wake"] * 2

names = {}
try:
    for l in open("/sys/kernel/debug/qcom_cmd_db"):
        m = re.match(r"\s*(\S+)\s*:\s*(0x[0-9a-fA-F]+)", l)
        if m:
            names[int(m.group(2), 16)] = m.group(1)
except OSError:
    pass

fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x4000, mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
w = memoryview(m).cast("I")
rd = lambda off: w[off // 4]
rsc_id = rd(0)
v3 = ((rsc_id >> 16) & 0xFF) >= 3          # major version
tcs_stride, cmd_stride = 672, (24 if v3 else 20)
en_off, addr_off, data_off = (0x2C, 0x38, 0x3C) if v3 else (0x1C, 0x34, 0x38)
out = [f"RSC_DRV_ID={rsc_id:#x} ({'v3' if v3 else 'v2'})"]
for t, kind in enumerate(KINDS):
    tb = TCS_OFF + tcs_stride * t
    en = rd(tb + en_off)
    for c in range(16):
        if not en >> c & 1:
            continue
        a, d = rd(tb + addr_off + cmd_stride * c), rd(tb + data_off + cmd_stride * c)
        out.append(f"tcs{t} {kind:6} cmd{c:2} {a:#07x} {names.get(a & ~0xF, names.get(a, '?')):18} {d:#010x}")
w.release(); m.close(); os.close(fd)
print("\n".join(out))
if len(sys.argv) > 1:
    open(f"/var/tmp/tcs-{sys.argv[1]}.txt", "w").write("\n".join(out) + "\n")
