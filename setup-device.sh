#!/system/bin/sh
# setup-device.sh — one-time on-device setup for the qca6750 monitor tools.
# Run as root:  adb shell su -c 'sh /data/local/tmp/setup-device.sh'
# Expects the release files already copied into /data/local/tmp/:
#   qca_cld3_qca6750.ko  cfg80211.ko  mon  mon-off  monitor-up.sh  inj-stress.sh  airmon-ng
TMP=/data/local/tmp
VSRC=/vendor/firmware_mnt/image/wlan/qca_cld/qca_cld3_qca6750
FWD=$TMP/fw/wlan/qca_cld/qca_cld3_qca6750

echo "[setup] copying firmware INI to a kernel-readable path ($FWD)"
mkdir -p "$FWD"
if cp -f "$VSRC"/WCNSS_qcom_cfg.ini "$FWD"/ 2>/dev/null; then
  echo "  + WCNSS_qcom_cfg.ini"
else
  echo "  ! WCNSS_qcom_cfg.ini not found at $VSRC"
  echo "    find yours with:  find /vendor -name WCNSS_qcom_cfg.ini 2>/dev/null"
fi
cp -f "$VSRC"/wlan_mac.bin "$FWD"/ 2>/dev/null && echo "  + wlan_mac.bin (optional)"

chmod +x $TMP/mon $TMP/mon-off $TMP/monitor-up.sh $TMP/inj-stress.sh $TMP/airmon-ng 2>/dev/null

echo "[setup] modules present?"
ls -l $TMP/qca_cld3_qca6750.ko $TMP/cfg80211.ko 2>/dev/null || echo "  ! put qca_cld3_qca6750.ko + cfg80211.ko in $TMP first"

echo
echo "[setup] done."
echo "  Enter monitor:  sh $TMP/monitor-up.sh    (then run wifite/airodump/aireplay)"
echo "  For a 'mon' command inside NetHunter chroot:"
echo "    cp $TMP/mon $TMP/mon-off $TMP/airmon-ng /usr/local/bin/ && chmod +x /usr/local/bin/mon /usr/local/bin/mon-off /usr/local/bin/airmon-ng"
