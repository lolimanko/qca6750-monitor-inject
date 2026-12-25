#!/usr/bin/env bash
# apply-inject-retune-start.sh  (apply AFTER chanlock AND drop-before-switch)
#
# Confirmed root cause of the hcxdumptool-hopping reboot: a SINGLE monitor vdev
# (helper dropped, no p2p0/nan present) still asserts in
# virtual_channel.c:wlan_virtual_chan_send_cts2s on a channel hop. The monitor
# channel change goes through sme_send_channel_change_req, which on an already-
# UP vdev becomes an in-place CSA restart; FW then tries to send a protective
# CTS2S for the switch, which is invalid for a passive monitor vdev -> assert.
# The boot-time first channel set does NOT crash because the vdev is freshly
# created (a START, not a restart).
#
# Fix: on a retune (g_mon_ch_valid already true), bring the monitor PE/LIM
# session DOWN (sme_delete_pe_session -> MON_DEINIT_SESSION, drives MLME stop,
# sets qdf_monitor_mode_vdev_stop_event; objmgr vdev survives) then re-init it
# (sme_create_pe_session -> MON_INIT_SESSION). The sme_send_channel_change_req
# that follows then runs as a fresh START, exactly like boot -- no CSA, no
# CTS2S. The first set after load (g_mon_ch_valid false) is left as a plain
# start.
#
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-retune-start.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
[ -f "$C" ] || { echo "ERR: $C not found"; exit 1; }
cp -n "$C" "$C.bak-retune" 2>/dev/null || true

python3 - "$C" <<'PY'
import sys
C = sys.argv[1]
s = open(C, encoding="utf-8", errors="surrogateescape").read()

# preconditions: chanlock + drop-before-switch already applied
if "wma_inj_chan_op_acquire(); /* block" not in s:
    print("ERR: chanlock not applied first"); sys.exit(1)
if "wma_injection_drop_tx_vdev(__wma);" not in s:
    print("ERR: drop-before-switch not applied first"); sys.exit(1)

anchor = ("\t\t\twma_injection_drop_tx_vdev(__wma);\n"
          "\t}\n"
          "#endif\n"
          "\tstatus = sme_send_channel_change_req(mac_handle, req);\n")
new = ("\t\t\twma_injection_drop_tx_vdev(__wma);\n"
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
       "\t}\n"
       "#endif\n"
       "\tstatus = sme_send_channel_change_req(mac_handle, req);\n")

if "START-style retune" not in s:
    if s.count(anchor) != 1:
        print("ERR: send anchor not unique (%d)" % s.count(anchor)); sys.exit(1)
    s = s.replace(anchor, new, 1)
open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: cfg80211.c retune-as-START (PE deinit+init before channel change)")
PY
echo "done."
