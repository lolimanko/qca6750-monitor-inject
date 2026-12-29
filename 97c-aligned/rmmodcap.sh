#!/system/bin/sh
# rmmodcap.sh — capture what reboots the device a few seconds after a
# monitor-mode rmmod (with WPSS remoteproc recovery enabled, the reboot is
# delayed enough to capture). Run AFTER `mon` is up. Streams kernel (/dev/kmsg)
# and userspace (logcat) to /data with frequent sync, then rmmods and keeps
# capturing for 12s so the delayed reboot trigger is recorded.
echo enabled > /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null
echo "recovery=$(cat /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null)"
rm -f /data/local/tmp/k.log /data/local/tmp/u.log
cat /dev/kmsg > /data/local/tmp/k.log 2>/dev/null &
KPID=$!
logcat -c 2>/dev/null
logcat -b all -v threadtime > /data/local/tmp/u.log 2>/dev/null &
LPID=$!
( while true; do sync; sleep 0.1; done ) &
SPID=$!
sleep 0.5
echo "=== RMMOD NOW $(cut -d. -f1 /proc/uptime)s ===" > /dev/kmsg
rmmod qca_cld3_qca6750
echo "rmmod returned rc=$? uptime=$(cut -d. -f1 /proc/uptime)s"
# keep capturing through the delayed reboot
sleep 12
kill $KPID $LPID $SPID 2>/dev/null
echo "survived 12s, no reboot: uptime=$(cut -d. -f1 /proc/uptime)s"
