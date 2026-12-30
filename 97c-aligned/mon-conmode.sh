#!/system/bin/sh
# mon-conmode.sh — enter MONITOR + injection via the runtime con_mode switch.
# No rmmod, no module reload: the cfg80211 wiphy stays alive, so returning to
# STA (mon-off-conmode.sh) needs NO zygote restart.
#
# Prereq: custom .ko already loaded once this boot (wifi-custom-load.sh).
# Usage: mon-conmode.sh [channel]   (default channel 1)
P=/sys/module/qca_cld3_qca6750/parameters
CH=${1:-1}
[ -w "$P/con_mode" ] || { echo "[mon] con_mode node missing — run wifi-custom-load.sh first"; exit 1; }

setenforce 0 2>/dev/null
echo enabled > /sys/class/remoteproc/remoteproc0/recovery 2>/dev/null

# Let the framework release wlan0 so the con_mode handler has a clean slate.
cmd wifi set-wifi-enabled disabled 2>/dev/null
sleep 2

# Runtime mode switch MISSION(0) -> MONITOR(4). hdd_set_con_mode_cb does
# stop_modules -> set conparam -> start_modules, keeping the wiphy registered.
echo 4 > $P/con_mode || { echo "[mon] con_mode=4 write failed"; exit 1; }
sleep 8

# The con_mode handler leaves wlan0 DOWN; bringing it up runs __hdd_mon_open,
# which (with the moninit patch) initializes frame injection.
ip link set wlan0 up
sleep 2
iw dev wlan0 set channel "$CH" || echo "[mon] WARN: set channel $CH failed"

# full-speed injection (throttle off; stable since the mon-xmit fix)
echo 0 > $P/inj_pace_ms  2>/dev/null
echo 0 > $P/inj_rate_pps 2>/dev/null

if iw dev wlan0 info 2>/dev/null | grep -q 'type monitor'; then
  echo "[mon] monitor on ch$CH, RX + injection ready."
  echo "[mon] return to normal wifi: mon-off-conmode.sh   (no rmmod, no zygote)"
else
  echo "[mon] FAILED — not monitor. Last dmesg:"; dmesg | tail -15
fi
