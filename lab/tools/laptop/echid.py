#!/usr/bin/env python3
# Query the EC's vendor HID interface (I2C 2-0071, VID:PID 1025:174B, usage page FF05,
# feature report 0xA0, 65 bytes) - the interface AcerSense uses on Windows. Root.
#
# Frame (report ID first): A0 | 00 A0 grp 00 cmd a b idx 00..   -> SetFeature
#                          then GetFeature(A0): A0 00 E0 grp ... (00 E0 = ok)
# In every documented group cmd 01 is a Set and cmd 02 a Get (index in byte 8);
# group 0 has the two queries cmd 00 (HID spec version) and 03 (AC status).
# This tool sends ONLY those queries, plus one write: the keyboard-backlight Set
# (group 5 cmd 01, byte 6 = 0/1). Anything else is refused.
#
#   echid.py kbd [on|off]      keyboard backlight: show state, or set it (and read back)
#
#   echid.py q GRP IDX [A B]   one Get (cmd 02) in group GRP, index IDX
#   echid.py info              group 0 queries (version, AC status)
#   echid.py scan [G1 G2 N]    cmd-02 Gets for groups G1..G2 (default 1..15), idx 0..N-1 (16)
import fcntl, glob, os, sys, time

def ioc(dirn, nr, size):
    return (dirn << 30) | (size << 16) | (ord("H") << 8) | nr
HIDIOCSFEATURE = lambda n: ioc(3, 0x06, n)
HIDIOCGFEATURE = lambda n: ioc(3, 0x07, n)
LEN = 65

def find_dev():
    for h in sorted(glob.glob("/sys/class/hidraw/hidraw*")):
        ue = open(f"{h}/device/uevent").read()
        if "1025:0000174B" in ue.upper().replace("0000174B", "0000174B") and "2-0071" in os.path.realpath(f"{h}/device"):
            return "/dev/" + os.path.basename(h)
    for h in sorted(glob.glob("/sys/class/hidraw/hidraw*")):
        if "2-0071" in os.path.realpath(f"{h}/device"):
            return "/dev/" + os.path.basename(h)
    sys.exit("no hidraw for 2-0071")

def query(fd, grp, cmd, a=0, b=0, idx=0):
    kbd_set = grp == 5 and cmd == 1 and a in (0, 1) and b == 0 and idx == 0
    if not (cmd == 2 or (grp == 0 and cmd in (0, 3)) or kbd_set):
        raise ValueError(f"refusing grp {grp} cmd {cmd}: not a documented query")
    buf = bytearray(LEN)
    buf[0:9] = bytes([0xA0, 0x00, 0xA0, grp, 0x00, cmd, a, b, idx])
    fcntl.ioctl(fd, HIDIOCSFEATURE(LEN), bytes(buf))
    time.sleep(0.03)
    rep = bytearray(LEN); rep[0] = 0xA0
    fcntl.ioctl(fd, HIDIOCGFEATURE(LEN), rep)
    return bytes(rep)

def fmt(r):
    rc = (r[1] << 8) | r[2]
    return f"rc={rc:04x} {'ok ' if rc == 0x00E0 else 'ERR'} " + " ".join(f"{x:02x}" for x in r[:16])

def main():
    dev = find_dev()
    fd = os.open(dev, os.O_RDWR)
    a = sys.argv[1:] or ["info"]
    if a[0] == "info":
        print(f"{dev}")
        print("version   ", fmt(query(fd, 0, 0)))
        print("AC status ", fmt(query(fd, 0, 3)))
    elif a[0] == "kbd":
        if len(a) > 1:
            r = query(fd, 5, 1, {"off": 0, "on": 1}[a[1]])
            print("set       ", fmt(r))
        r = query(fd, 5, 2)
        print("get       ", fmt(r), "->", "on" if r[6] else "off")
    elif a[0] == "q":
        g, i = int(a[1], 0), int(a[2], 0)
        x = int(a[3], 0) if len(a) > 3 else 0
        y = int(a[4], 0) if len(a) > 4 else 0
        print(f"grp {g:2} idx {i:2}", fmt(query(fd, g, 2, x, y, i)))
    elif a[0] == "scan":
        g1, g2 = (int(a[1], 0), int(a[2], 0)) if len(a) > 2 else (1, 15)
        n = int(a[3], 0) if len(a) > 3 else 16
        for g in range(g1, g2 + 1):
            for i in range(n):
                r = query(fd, g, 2, 0, 0, i)
                rc = (r[1] << 8) | r[2]
                if rc == 0x00E0:
                    print(f"grp {g:2} idx {i:2}", fmt(r))
                elif i == 0:
                    print(f"grp {g:2} idx  0", fmt(r))
                    break        # group not supported: no point trying more indices
    os.close(fd)

main()
