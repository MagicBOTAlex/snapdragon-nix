#!/usr/bin/env python3
# Rewrite a dispcc MND RCG and latch it (root, iomem=relaxed):
#   rcgset.py CMD_OFF M N_REG D_REG [CFG]     e.g. rcgset.py 0x82a0 0x0d1b 0x9e59 0x913e
# Register layout from clk-rcg2: CMD (+0, bit 0 = UPDATE), CFG (+4), M (+8), N (+0xc), D (+0x10).
# Values are written raw (N and D already in the hardware's inverted form), so they can be
# copied from a healthy dump. Used to prove that a restored kernel's cached clock rate no
# longer matches the hardware after the cold boot.
import mmap, os, sys, time

DISPCC = 0x0AF00000
cmd = int(sys.argv[1], 0)
m_val, n_val, d_val = (int(x, 0) for x in sys.argv[2:5])
cfg_val = int(sys.argv[5], 0) if len(sys.argv) > 5 else None

fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
mm = mmap.mmap(fd, 0x10000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=DISPCC)
w = memoryview(mm).cast("I")
r = lambda o: w[o // 4]
show = lambda tag: print(f"{tag}: CMD={r(cmd):#x} CFG={r(cmd + 4):#x} M={r(cmd + 8):#x} N={r(cmd + 0xc):#x} D={r(cmd + 0x10):#x}")
show("before")
w[(cmd + 8) // 4] = m_val
w[(cmd + 0xc) // 4] = n_val
w[(cmd + 0x10) // 4] = d_val
if cfg_val is not None:
    w[(cmd + 4) // 4] = cfg_val
w[cmd // 4] = r(cmd) | 1                     # UPDATE
for _ in range(500):
    if not r(cmd) & 1:
        break
    time.sleep(0.001)
show("after ")
print("update", "done" if not r(cmd) & 1 else "STUCK")
w.release(); mm.close(); os.close(fd)
