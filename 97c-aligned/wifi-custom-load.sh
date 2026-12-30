#!/system/bin/sh
# wifi-custom-load.sh — ONE-TIME per boot: load the custom qca6750 .ko in STA
# mode, replacing the stock driver. After this, switch monitor<->STA with
# mon-conmode.sh / mon-off-conmode.sh, which need NO rmmod and NO zygote.
#
# WHY the full stack swap (cfg80211 + mac80211) here:
#   Coming from the STOCK driver, inserting only qca_cld3_qca6750.ko against the
#   stock cfg80211 makes __hdd_soc_probe fail with -5 (icnss2 probe failed).
#   The stock -> custom transition needs the custom cfg80211.ko too. A later
#   custom -> custom reload would not, but we always do the full swap here so a
#   fresh boot is handled correctly.
#
# WHY the single zygote restart:
#   This swap tears down and recreates the cfg80211 wiphy, so wificond (compiled
#   into system_server on this ROM) must be refreshed once. This is the ONLY
#   zygote restart in the whole workflow; mon<->STA afterwards keep the wiphy
#   alive and need none. See MONITOR-NOZYGOTE.md.
#
# Requires in /data/local/tmp: cfg80211.ko, qca_cld3_qca6750.ko, fw/.
TMP=/data/local/tmp
for f in cfg80211.ko qca_cld3_qca6750.ko; do
  [ -f "$TMP/$f" ] || { echo "[load] missing $TMP/$f"; exit 1; }
done
echo enabled > /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null
setenforce 0 2>/dev/null
echo $TMP/fw > /sys/module/firmware_class/parameters/path 2>/dev/null

echo "[load] releasing framework wifi before swap..."
cmd wifi set-wifi-enabled disabled 2>/dev/null
sleep 4
rmmod qca_cld3_qca6750 2>/dev/null
rmmod mac80211 2>/dev/null
rmmod cfg80211 2>/dev/null
sleep 1
insmod $TMP/cfg80211.ko          || { echo "[load] cfg80211 insmod failed"; exit 1; }
insmod $TMP/qca_cld3_qca6750.ko con_mode=0 || { echo "[load] qca insmod failed (see dmesg)"; exit 1; }
sleep 6
if ! ip link show wlan0 >/dev/null 2>&1; then
  echo "[load] FAILED — wlan0 did not appear; last dmesg:"; dmesg | tail -15; exit 1
fi

echo "[load] custom STA loaded; one-time zygote to refresh wificond..."
setprop ctl.restart zygote
sleep 13
cmd wifi set-wifi-enabled enabled 2>/dev/null
sleep 8
echo "[load] $(cmd wifi status 2>/dev/null | grep -i 'connected to' | head -1 || echo 'STA up (associate from your wifi UI)')"
echo "[load] done. Now: mon-conmode.sh [ch]  /  mon-off-conmode.sh  (no zygote)"
