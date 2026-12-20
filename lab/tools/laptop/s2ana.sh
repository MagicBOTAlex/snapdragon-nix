#!/usr/bin/env bash
# s2ana.sh - deltas of the last s2cycle.sh run (/var/tmp/s2-last): DRIPS entries/seconds, wake IRQ
O=$(cat /var/tmp/s2-last); echo "$O $(cat $O/rc)"
grep -o 'Timekeeping suspended for [0-9.]* seconds' $O/dmesg.txt; grep -o 'Triggering wakeup from IRQ [0-9]*' $O/dmesg.txt | tr '\n' ' '; echo
for k in cxsd aosd ddr apss; do b=$(grep "^$k:" $O/qcom_stats-before.txt); a=$(grep "^$k:" $O/qcom_stats-after.txt)
 python3 -I -c "
import re,sys
f=lambda s:[int(x) for x in re.findall(r'(?:Count|Accumulated Duration): (\d+)',s)]
b,a=f(sys.argv[2]),f(sys.argv[3]); print(f'{sys.argv[1]}: +{a[0]-b[0]} entries, {(a[1]-b[1])/19.2e6:.3f} s')" $k "$b" "$a"; done
