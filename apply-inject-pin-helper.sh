#!/usr/bin/env bash
# apply-inject-pin-helper.sh  (apply AFTER chanlock + drop-before-switch + retune-start + teardown-order)
#
# Pinned cause, final: EVERY cts2s reboot is the injection helper STA vdev being
# TORN DOWN (VDEV_STOP/VDEV_DELETE). It asserts even after the monitor PE session
# is deinited first, because the qca6750 DP monitor keeps the pdev's FW channel
# context alive regardless of the host PE/LIM session -- so FW still sees two
# channel contexts when the helper is deleted and asserts in virtual_channel
# cts2s. The monitor retune (deinit/init/START) itself is fine.
#
# The helper exists only because FW rejects mgmt TX on a MONITOR-type vdev; it is
# a shell. The real TX channel is carried per-frame in mgmt_params.chanfreq. So
# the helper does NOT need to follow channel hops: create it once and keep it.
# This removes the teardown entirely -> the asserting operation never happens.
#
# Two changes:
#   1. WMA ensure_tx_vdev_locked: if the helper exists, return success WITHOUT
#      destroy+recreate (pin it to its first channel).
#   2. cfg80211 set_mon_ch: drop the wma_injection_drop_tx_vdev calls (keep the
#      monitor deinit/init/START retune and the chanlock lock).
#
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-pin-helper.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
W="$Q/core/wma/src/wma_frame_inject.c"
for f in "$C" "$W"; do [ -f "$f" ] || { echo "ERR: $f not found"; exit 1; }; done
cp -n "$C" "$C.bak-pin" 2>/dev/null || true
cp -n "$W" "$W.bak-pin" 2>/dev/null || true

python3 - "$C" "$W" <<'PY'
import sys
C, W = sys.argv[1], sys.argv[2]

# ---------- WMA: pin helper (no destroy/recreate on channel change) ----------
s = open(W, encoding="utf-8", errors="surrogateescape").read()
w_old = (
"\tif (g_inj_tx_vdev.created) {\n"
"\t\tif (g_inj_tx_vdev.chanfreq == chanfreq)\n"
"\t\t\treturn QDF_STATUS_SUCCESS;\n"
"\t\t/* Channel changed \u2013 tear down and recreate */\n"
"\t\twma_injection_destroy_tx_vdev(wma);\n"
"\t}\n")
w_new = (
"\tif (g_inj_tx_vdev.created) {\n"
"\t\t/* qca6750: do NOT tear the helper down / recreate on a channel\n"
"\t\t * change. Stopping/deleting this second started vdev while the\n"
"\t\t * monitor pdev still holds a FW channel context makes FW assert\n"
"\t\t * in virtual_channel cts2s. The helper is only a shell so FW\n"
"\t\t * accepts mgmt TX; the real TX channel is carried per-frame in\n"
"\t\t * mgmt_params.chanfreq, so a fixed-channel helper is fine. */\n"
"\t\treturn QDF_STATUS_SUCCESS;\n"
"\t}\n")
if "do NOT tear the helper down / recreate" not in s:
    if s.count(w_old) != 1:
        print("ERR: WMA created-block anchor not unique (%d)" % s.count(w_old)); sys.exit(1)
    s = s.replace(w_old, w_new, 1)
    open(W, "w", encoding="utf-8", errors="surrogateescape").write(s)
    print("OK: WMA helper pinned (no recreate on channel change)")
else:
    print("WMA already pinned")

# ---------- cfg80211: remove helper drop from set_mon_ch ----------
s = open(C, encoding="utf-8", errors="surrogateescape").read()
c_old = (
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
c_new = (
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
if "safe to tear the helper down" in s:
    if s.count(c_old) != 1:
        print("ERR: cfg80211 teardown-order block anchor not unique (%d)" % s.count(c_old)); sys.exit(1)
    s = s.replace(c_old, c_new, 1)
    open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
    print("OK: cfg80211 helper drop removed (retune kept)")
else:
    print("cfg80211 drop already removed")
PY
echo "done."
