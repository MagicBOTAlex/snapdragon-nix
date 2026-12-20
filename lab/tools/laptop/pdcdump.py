#!/usr/bin/env python3
# PDC (wake-up interrupt controller, 0xb220000) state: enable banks and the per-pin
# configuration, to compare a normal boot with a hibernation restore.
#   pdcdump.py TAG        -> /var/tmp/pdc-TAG.txt      (root, iomem=relaxed)
#   pdcdump.py diff A B   -> lines that differ
# Layout from drivers/irqchip/qcom-pdc.c: IRQ_ENABLE_BANK at 0x10 (8 banks),
# IRQ_CFG[pin] at 0x110 (256 pins), version at 0x1000. Only these are read.
import mmap, os, sys

BASE = 0x0B220000

def dump():
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(fd, 0x2000, mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
    w = memoryview(m).cast("I")
    out = [f"version {w[0x1000 // 4]:#x}"]
    out += [f"enable_bank{b} {w[(0x10 + 4 * b) // 4]:#010x}" for b in range(8)]
    out += [f"cfg{p:3} {w[(0x110 + 4 * p) // 4]:#x}" for p in range(256)]
    w.release(); m.close(); os.close(fd)
    return out

if sys.argv[1] == "diff":
    a, b = (open(f"/var/tmp/pdc-{t}.txt").read().split("\n") for t in sys.argv[2:4])
    for x, y in zip(a, b):
        if x != y:
            print(f"{sys.argv[2]}: {x:28} {sys.argv[3]}: {y}")
else:
    lines = dump()
    open(f"/var/tmp/pdc-{sys.argv[1]}.txt", "w").write("\n".join(lines) + "\n")
    print("\n".join(l for l in lines if not l.startswith("cfg") or not l.endswith(" 0x0")))
