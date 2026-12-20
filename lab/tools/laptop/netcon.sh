# start netconsole to the desktop on the USB NIC (kept unmanaged so NM doesn't take it down at sleep)
nmcli dev set enu2 managed no
modprobe netconsole netconsole="6666@192.168.50.84/enu2,6666@192.168.50.58/30:56:0f:13:9f:dc" 2>/dev/null
dmesg -n 8; echo 1 > /sys/power/pm_debug_messages; echo 1 > /sys/module/printk/parameters/ignore_loglevel
echo "netconsole up" > /dev/kmsg
echo N > /sys/module/printk/parameters/console_suspend
echo 1 > /sys/power/pm_print_times
