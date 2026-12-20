#!/usr/bin/env python3
# Real refresh rate of the eDP interface (DPU INTF5), from its hardware frame counter.
#   intffps.py [SECS=2]      (root, iomem=relaxed)
# The clock framework only reports cached rates; this shows what the hardware does.
# 120 Hz panel: ~120 fps. After a hibernation restore with a stale pixel clock RCG it
# read 240 fps (interface clocked at twice its rate, underrun, black panel).
import mmap, os, sys, time

INTF5 = 0x0AE01000 + 0x39000
secs = float(sys.argv[1]) if len(sys.argv) > 1 else 2.0
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=INTF5)
w = memoryview(m).cast("I")
a, t0 = w[0xAC // 4], time.monotonic()
time.sleep(secs)
b, t1 = w[0xAC // 4], time.monotonic()
print(f"INTF5 {(b - a) & 0xFFFFFFFF} frames in {t1 - t0:.2f} s = {((b - a) & 0xFFFFFFFF) / (t1 - t0):.2f} fps "
      f"(engine_en={w[0]:#x} vsync_period={w[0xC // 4]} hsync_ctl={w[0x8 // 4]:#x})")
w.release(); m.close(); os.close(fd)
