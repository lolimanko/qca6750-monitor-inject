#!/system/bin/sh
# monitor-up.sh — bring the qca6750 up in monitor mode after a reboot.
# Run as root:  adb push monitor-up.sh /data/local/tmp/ && adb shell su -c 'sh /data/local/tmp/monitor-up.sh'
# Needs these already in /data/local/tmp:
#   cfg80211.ko  (Theettam-built, matches this kernel)
#   qca_cld3_qca6750.ko  (our rate-limited monitor+inject build)
#   fw/wlan/qca_cld/qca_cld3_qca6750/WCNSS_qcom_cfg.ini (+ wlan_mac.bin)

# 1) SELinux permissive so the kernel can direct-read firmware from /data
setenforce 0

# 2) point firmware_class at our readable INI copy (reset on every reboot)
echo /data/local/tmp/fw > /sys/module/firmware_class/parameters/path

# 3) three-module swap: free cfg80211, load the matching one, then our driver
rmmod qca_cld3_qca6750 2>/dev/null
rmmod mac80211        2>/dev/null
rmmod cfg80211        2>/dev/null
insmod /data/local/tmp/cfg80211.ko
insmod /data/local/tmp/qca_cld3_qca6750.ko con_mode=4
sleep 3

# 4) bring the monitor netdev up
ip link set wlan0 up 2>/dev/null

echo "=== iw dev ==="
iw dev
echo "=== selinux ==="
getenforce
echo "=== rate-limiter params ==="
for p in inj_rate_pps inj_burst inj_pace_ms; do
  printf '%s = ' "$p"
  cat /sys/module/qca_cld3_qca6750/parameters/$p 2>/dev/null
done
