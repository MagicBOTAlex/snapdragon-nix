#!/usr/bin/env bash
# Power/bus state around the display, for diffing healthy vs restored (root):
#   pwrstate.sh TAG  -> /var/tmp/pwr-TAG.txt
# dispcc GDSCRs (bit 31 = PWR_ON), display PLLs and MDP RCG, genpd view, MDSS top UBWC/irq registers (only
# these offsets: a full MDSS/MDP-top read hits holes and resets the SoC), DPU top irq
# status, VBIF halt status, interconnect votes on the display paths.
O=/var/tmp/pwr-$1.txt
{
  f=/sys/kernel/debug/regmap/af00000.clock-controller/registers; w=$(head -1 $f | wc -c)
  # GDSCRs, PLL0/PLL1 (mode, opmode, state, status, L, alpha, user/config/test ctl),
  # MDP clock RCG (CMD/CFG), eDP pixel0 RCG (CMD/CFG/M/N/D), eDP link RCG, pixel0 CBCR
  for r in 0x9000 0x9004 0x9008 0x900c 0xb000 0xb004 0xb008 0xb00c \
           $(seq 0x0 4 0x38) $(seq $((0x1000)) 4 $((0x1038))) 0x80dc 0x80e0 \
           0x82a0 0x82a4 0x82a8 0x82ac 0x82b0 0x82b8 0x82bc 0x8094; do
    echo "dispcc $(dd if=$f bs=$w skip=$((r / 4)) count=1 2>/dev/null)"; done
  grep -E "^(mdss|mmcx|mxc|mx |cx )" /sys/kernel/debug/pm_genpd/pm_genpd_summary | sed 's/^/genpd /'
  for d in mmcx mxc cx mx; do echo "perf $d $(cat /sys/kernel/debug/pm_genpd/$d/perf_state 2>/dev/null)"; done
  python3 - <<'EOF'
import mmap, os
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
def rd(base, offs, name):
    m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
    w = memoryview(m).cast("I")
    for o in offs:
        print(f"{name} {base + o:08x} {w[o // 4]:08x}")
    w.release(); m.close()
rd(0x0ae00000, [0x0, 0x10, 0x14, 0x18, 0x58, 0x144, 0x150, 0x154], "mdss")
rd(0x0ae01000, [0x0, 0x4, 0x8, 0xc, 0x10, 0x14], "mdp_top")
rd(0x0aeb0000, [0x0, 0x4, 0x8, 0xc, 0x190, 0x194, 0x200, 0x204, 0x208, 0x20c], "vbif")
EOF
  grep -E -A3 "mdp|mdss|disp" /sys/kernel/debug/interconnect/interconnect_summary | grep -v "^--" | sed 's/^/icc /'
} > $O 2>&1
echo "$O: $(wc -l < $O) lines"
