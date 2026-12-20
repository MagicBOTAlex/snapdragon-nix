#!/usr/bin/env python3
# Raw 32-bit register dump of display blocks via /dev/mem (needs iomem=relaxed, root).
#   mmiodump.py TAG [block ...]   -> /var/tmp/mmio-TAG.txt   ("block addr value" per line)
#   mmiodump.py diff TAG1 TAG2    -> registers that differ
# Only blocks that are powered while the eDP output is on. Reading an unclocked block
# or a hole resets the SoC: the DP P1 (second stream) block does, so it is not listed;
# the AUX block is left out because reading its data register pops the AUX FIFO.
import mmap, os, sys

BLOCKS = {
    "mdss":     (0x0ae00000, 0x1000),  # MDSS top: hw intr, UBWC static
    "mdp_top":  (0x0ae01000, 0x0500),  # DPU top
    "edp_ahb":  (0x0aea0000, 0x0200),  # eDP controller (mdss_dp3)
    "edp_link": (0x0aea0400, 0x0600),
    "edp_p0":   (0x0aea1000, 0x0400),
    "edp_phy":  (0x0aec2000, 0x0c00),  # eDP PHY: COM, TX0, TX1, PLL
}

def dump(names):
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    out = []
    for n in names:
        base, size = BLOCKS[n]
        pg = base & ~0xfff
        m = mmap.mmap(fd, (base - pg + size + 0xfff) & ~0xfff, mmap.MAP_SHARED, mmap.PROT_READ, offset=pg)
        w = memoryview(m).cast("I")
        for off in range(0, size, 4):
            out.append(f"{n} {base + off:08x} {w[(base - pg + off) // 4]:08x}")
        w.release(); m.close()
    os.close(fd)
    return out

def load(tag):
    return {l.split()[1]: l.split() for l in open(f"/var/tmp/mmio-{tag}.txt")}

if sys.argv[1] == "diff":
    a, b = load(sys.argv[2]), load(sys.argv[3])
    for k in sorted(a):
        if k in b and a[k][2] != b[k][2]:
            print(f"{a[k][0]:9} {k}  {sys.argv[2]}={a[k][2]}  {sys.argv[3]}={b[k][2]}")
else:
    lines = dump(sys.argv[2:] or list(BLOCKS))
    open(f"/var/tmp/mmio-{sys.argv[1]}.txt", "w").write("\n".join(lines) + "\n")
    print(f"/var/tmp/mmio-{sys.argv[1]}.txt: {len(lines)} registers")
