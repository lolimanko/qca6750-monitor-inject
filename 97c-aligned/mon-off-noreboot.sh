#!/system/bin/sh
# mon-off-noreboot.sh — return monitor -> normal STA wifi WITHOUT a kernel reboot.
#
# Key pieces learned this session:
#  1. WPSS remoteproc recovery is disabled by default; with it enabled, tearing
#     the WLAN subsystem down recovers instead of crashing the AP.
#  2. A bare rmmod-and-leave reboots because the Android wifi stack thrashes on a
#     vanished driver. rmmod + an immediate insmod (like `mon`) survives.
#  3. After swapping back to STA, wificond (inside system_server) has a stale,
#     empty channel list, so it can't scan/associate until system_server is
#     restarted (WIFICOND-CHANNEL-CACHE.md). ctl.restart zygote is a userspace
#     soft restart (no kernel reboot; uptime stays continuous).
TMP=/data/local/tmp
echo enabled > /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null
setenforce 0 2>/dev/null
echo $TMP/fw > /sys/module/firmware_class/parameters/path 2>/dev/null
echo "[mon-off] before uptime=$(cut -d. -f1 /proc/uptime)s recovery=$(cat /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null)"

# monitor driver -> STA driver, fast (no gap) so the framework can't thrash-reboot
rmmod qca_cld3_qca6750
insmod $TMP/qca_cld3_qca6750.ko con_mode=0
echo "[mon-off] insmod con_mode=0 rc=$? uptime=$(cut -d. -f1 /proc/uptime)s"
sleep 4
echo "[mon-off] iface now: $(iw dev wlan0 info 2>/dev/null | grep -o 'type [a-z]*')"

# refresh system_server so wificond re-reads the STA wiphy channel list
setprop ctl.restart zygote
echo "[mon-off] zygote restarted (userspace soft restart); waiting for wifi..."
sleep 12
cmd wifi set-wifi-enabled enabled 2>/dev/null
sleep 3

echo "[mon-off] DONE uptime=$(cut -d. -f1 /proc/uptime)s"
iw dev wlan0 info 2>/dev/null | grep -E "type|ssid|channel"
cmd wifi status 2>/dev/null | head -4
