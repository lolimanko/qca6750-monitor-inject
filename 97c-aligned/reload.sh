#!/system/bin/sh
# reload.sh — hot-reload the monitor driver with NO kernel reboot.
# Safe because (1) WPSS remoteproc recovery is enabled so a subsystem dip
# recovers instead of crashing the AP, and (2) the driver is re-inserted
# immediately, before the Android wifi stack thrashes on a vanished driver
# (that thrash is what reboots the device a few seconds after a bare rmmod).
TMP=/data/local/tmp
echo enabled > /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null
setenforce 0 2>/dev/null
echo $TMP/fw > /sys/module/firmware_class/parameters/path 2>/dev/null
echo "[reload] before uptime=$(cut -d. -f1 /proc/uptime)s"
rmmod qca_cld3_qca6750
insmod $TMP/qca_cld3_qca6750.ko con_mode=4
echo "[reload] insmod rc=$? uptime=$(cut -d. -f1 /proc/uptime)s"
sleep 2
ip link set wlan0 up 2>/dev/null
iw dev wlan0 set channel 1 2>/dev/null
echo "[reload] $(iw dev wlan0 info 2>/dev/null | grep -o 'type [a-z]*') uptime=$(cut -d. -f1 /proc/uptime)s"
