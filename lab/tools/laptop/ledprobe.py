#!/usr/bin/env python3
# Blink the keyboard's report-8 LED (mic-mute) via several transports/values, in
# numbered groups (5 blinks each, 3 s pause), so a person can say which group lit. Root.
#   ledprobe.py [GROUPS]   e.g. "1234"
import fcntl, glob, os, sys, time
def ioc(d, nr, size): return (d << 30) | (size << 16) | (ord("H") << 8) | nr
HIDIOCSOUTPUT = lambda n: ioc(3, 0x0B, n)
def node():
    for h in glob.glob("/sys/class/hidraw/hidraw*"):
        if "0-003a" in os.path.realpath(f"{h}/device"): return "/dev/" + os.path.basename(h)
    sys.exit("no hidraw for 0-003a")
fd = os.open(node(), os.O_RDWR)
def w(v):  os.write(fd, bytes([8, v]))                                 # output register
def s(v):  fcntl.ioctl(fd, HIDIOCSOUTPUT(2), bytes([8, v]))            # SET_REPORT(Output)
G = {"1": ("write 08 01", w, 1), "2": ("SET_REPORT 08 01", s, 1),
     "3": ("write 08 08", w, 8), "4": ("write 08 ff", w, 0xff)}
for g in (sys.argv[1] if len(sys.argv) > 1 else "1234"):
    name, f, on = G[g]
    print(f"{time.strftime('%T')} group {g}: {name}", flush=True)
    try:
        for _ in range(5): f(on); time.sleep(0.4); f(0); time.sleep(0.4)
    except OSError as e: print("   error", e, flush=True)
    time.sleep(3)
