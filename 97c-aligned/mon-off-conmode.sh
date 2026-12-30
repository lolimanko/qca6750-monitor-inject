#!/system/bin/sh
# mon-off-conmode.sh — return MONITOR -> normal STA wifi via the runtime con_mode
# switch. No rmmod, and crucially NO zygote restart.
#
# WHY no zygote (unlike the old rmmod-based mon-off):
#   The old path rmmod'd cfg80211, destroying the wiphy; wificond (inside
#   system_server) then held a stale, invalid netlink/wiphy binding and could
#   not scan (-1) until system_server was restarted. The con_mode handler never
#   tears the wiphy down, so wificond's binding stays valid and STA simply
#   re-associates. Confirmed: iw-scan and wificond both work, reconnects to the
#   AP with the framework alone. See MONITOR-NOZYGOTE.md.
P=/sys/module/qca_cld3_qca6750/parameters
[ -w "$P/con_mode" ] || { echo "[mon-off] con_mode node missing"; exit 1; }

# MONITOR(4) -> MISSION(0); wiphy stays registered across the switch.
echo 0 > $P/con_mode || { echo "[mon-off] con_mode=0 write failed"; exit 1; }
sleep 5

cmd wifi set-wifi-enabled enabled 2>/dev/null
sleep 10
echo "[mon-off] $(cmd wifi status 2>/dev/null | grep -i 'connected to' | head -1 || echo 'STA up (associating…)')"
