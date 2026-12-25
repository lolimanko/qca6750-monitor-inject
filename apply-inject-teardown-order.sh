#!/usr/bin/env bash
# apply-inject-teardown-order.sh  (apply AFTER chanlock + drop-before-switch + retune-start)
#
# Pinned cause: the reboot is NOT the monitor channel switch. The monitor
# deinit/init/START retune ran cleanly on the first hop (no helper present).
# The assert fires when the injection helper STA vdev is TORN DOWN
# (VDEV_STOP/VDEV_DELETE) while the monitor vdev is still active: FW recomputes
# the virtual channel for the remaining context and sends a cts2s it cannot
# source from a passive monitor vdev -> assert. Single-channel never tears the
# helper down, hence stable.
#
# Fix: reorder the retune so the helper is dropped while the radio is IDLE.
# Per hop: stop the monitor PE session FIRST (sme_delete_pe_session, wait stop)
# -> THEN drop the helper (now the only remaining context, no cts2s) -> THEN
# re-init the monitor PE session (sme_create_pe_session) so the channel change
# runs as a fresh START. First set (g_mon_ch_valid false): just drop any stray
# helper, no monitor session cycle.
#
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-teardown-order.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
[ -f "$C" ] || { echo "ERR: $C not found"; exit 1; }
cp -n "$C" "$C.bak-tdorder" 2>/dev/null || true

python3 - "$C" <<'PY'
import sys
C = sys.argv[1]
s = open(C, encoding="utf-8", errors="surrogateescape").read()

if "monitor idle now -> safe to tear the helper down" in s:
    print("already applied"); sys.exit(0)

anchor = (
"\twma_inj_chan_op_acquire(); /* block helper-vdev recreate during switch */\n"
"\t/* drop helper so the switch runs with only the monitor vdev up (no MCC) */\n"
"\t{\n"
"\t\tvoid *__wma = cds_get_context(QDF_MODULE_ID_WMA);\n"
"\t\tif (__wma)\n"
"\t\t\twma_injection_drop_tx_vdev(__wma);\n"
"\t}\n"
"\t/* qca6750: a retune (monitor vdev already up from a prior set) done\n"
"\t * as an in-place channel change becomes a CSA restart, and FW asserts\n"
"\t * in virtual_channel cts2s on this single-channel radio. Bring the\n"
"\t * monitor PE/LIM session down (MON_DEINIT) then re-init it (MON_INIT)\n"
"\t * so the channel change below runs as a fresh START (like boot), not a\n"
"\t * restart. Gated on g_mon_ch_valid: the first set after load stays a\n"
"\t * plain start. objmgr vdev is untouched by the PE session cycle. */\n"
"\tif (g_mon_ch_valid) {\n"
"\t\tQDF_STATUS __st;\n"
"\n"
"\t\tqdf_event_reset(&adapter->qdf_monitor_mode_vdev_stop_event);\n"
"\t\tsme_delete_pe_session(mac_handle, adapter->deflink->vdev_id,\n"
"\t\t\t\t      QDF_MONITOR_MODE);\n"
"\t\t__st = qdf_wait_for_event_completion(\n"
"\t\t\t\t&adapter->qdf_monitor_mode_vdev_stop_event, 200);\n"
"\t\tif (QDF_IS_STATUS_ERROR(__st))\n"
"\t\t\thdd_err_rl(\"qca6750: mon PE deinit stop wait: %d\", __st);\n"
"\t\tsme_create_pe_session(mac_handle, bssid.bytes,\n"
"\t\t\t\t      adapter->deflink->vdev_id,\n"
"\t\t\t\t      QDF_MONITOR_MODE);\n"
"\t\thdd_err(\"qca6750: mon PE re-init -> START-style retune (freq %d)\",\n"
"\t\t\tchandef->chan->center_freq);\n"
"\t}\n")

new = (
"\twma_inj_chan_op_acquire(); /* block helper-vdev recreate during switch */\n"
"\t/* qca6750: tearing down the injection helper STA vdev while the monitor\n"
"\t * vdev is still active makes FW recompute the virtual channel and assert\n"
"\t * in cts2s. So on a retune, stop the monitor PE session FIRST (radio goes\n"
"\t * idle), THEN drop the helper (now the only context left), then re-init\n"
"\t * the monitor session so the channel change below runs as a fresh START.\n"
"\t * First set (g_mon_ch_valid false): no monitor session up yet, just drop\n"
"\t * any stray helper. objmgr vdev is untouched by the PE session cycle. */\n"
"\tif (g_mon_ch_valid) {\n"
"\t\tQDF_STATUS __st;\n"
"\t\tvoid *__wma;\n"
"\n"
"\t\tqdf_event_reset(&adapter->qdf_monitor_mode_vdev_stop_event);\n"
"\t\tsme_delete_pe_session(mac_handle, adapter->deflink->vdev_id,\n"
"\t\t\t\t      QDF_MONITOR_MODE);\n"
"\t\t__st = qdf_wait_for_event_completion(\n"
"\t\t\t\t&adapter->qdf_monitor_mode_vdev_stop_event, 200);\n"
"\t\tif (QDF_IS_STATUS_ERROR(__st))\n"
"\t\t\thdd_err_rl(\"qca6750: mon PE deinit stop wait: %d\", __st);\n"
"\n"
"\t\t/* monitor idle now -> safe to tear the helper down (no cts2s) */\n"
"\t\t__wma = cds_get_context(QDF_MODULE_ID_WMA);\n"
"\t\tif (__wma)\n"
"\t\t\twma_injection_drop_tx_vdev(__wma);\n"
"\n"
"\t\tsme_create_pe_session(mac_handle, bssid.bytes,\n"
"\t\t\t\t      adapter->deflink->vdev_id,\n"
"\t\t\t\t      QDF_MONITOR_MODE);\n"
"\t\thdd_err(\"qca6750: mon PE re-init -> START-style retune (freq %d)\",\n"
"\t\t\tchandef->chan->center_freq);\n"
"\t} else {\n"
"\t\tvoid *__wma = cds_get_context(QDF_MODULE_ID_WMA);\n"
"\n"
"\t\tif (__wma)\n"
"\t\t\twma_injection_drop_tx_vdev(__wma);\n"
"\t}\n")

if s.count(anchor) != 1:
    print("ERR: drop+retune region anchor not unique (%d)" % s.count(anchor)); sys.exit(1)
s = s.replace(anchor, new, 1)
open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: reordered -> monitor stop, then helper drop, then monitor re-init")
PY
echo "done."
