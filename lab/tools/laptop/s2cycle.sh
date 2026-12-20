#!/usr/bin/env bash
export PATH=/run/current-system/sw/bin:/run/wrappers/bin
# one instrumented s2idle cycle; results in /var/tmp/s2-<time>/
O=/var/tmp/s2-$(date +%H%M%S); mkdir -p $O
snap() { for f in /sys/kernel/debug/qcom_stats/*; do printf "%s: " $(basename $f); tr "\n" " " < $f; echo; done > $O/qcom_stats-$1.txt
  cat /sys/kernel/debug/pm_genpd/pm_genpd_summary > $O/genpd-$1.txt 2>&1
  for d in /sys/kernel/debug/pm_genpd/power-domain-*; do echo "== $d"; cat $d/idle_states 2>/dev/null; done > $O/genpd-idle-$1.txt
  cat /sys/kernel/debug/wakeup_sources > $O/wakeup_sources-$1.txt; cat /proc/interrupts > $O/interrupts-$1.txt
  cat /sys/power/suspend_stats/* > $O/suspend_stats-$1.txt 2>/dev/null; cat /sys/kernel/debug/suspend_stats > $O/dbg_suspend_stats-$1.txt 2>/dev/null; }
echo 1 > /sys/power/pm_debug_messages; echo 1 > /sys/power/pm_print_times
snap before; dmesg -c > /dev/null
date +%s.%N > $O/t-enter; echo mem > /sys/power/state; echo "rc=$?" > $O/rc; date +%s.%N > $O/t-exit
snap after; dmesg > $O/dmesg.txt
echo 0 > /sys/power/pm_debug_messages; echo 0 > /sys/power/pm_print_times
echo $O > /var/tmp/s2-last
