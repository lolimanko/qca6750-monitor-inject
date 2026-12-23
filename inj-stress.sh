#!/system/bin/sh
# inj-stress.sh — hammer injection for N seconds at the CURRENT param settings,
# to find the rate at which the qca6750 firmware SSRs. Uses inj_fire (bypasses
# the token bucket, so inj_pace_ms is the pure throttle under test).
# usage: sh inj-stress.sh [seconds]   (default 15)
P=/sys/module/qca_cld3_qca6750/parameters
SECS="${1:-15}"
echo "=== settings ==="
printf 'inj_pace_ms=%s  inj_rate_pps=%s  inj_burst=%s\n' \
  "$(cat $P/inj_pace_ms)" "$(cat $P/inj_rate_pps)" "$(cat $P/inj_burst)"
echo "=== hammering ${SECS}s (inj_fire = 32 frames/trigger) ==="
end=$(( $(date +%s) + SECS ))
n=0
while [ "$(date +%s)" -lt "$end" ]; do
  echo 1 > $P/inj_fire 2>/dev/null
  n=$((n+1))
done
echo "triggers_sent=$n  (~$((n*32)) frames queued)"
echo "=== survived? uptime: ==="
uptime
