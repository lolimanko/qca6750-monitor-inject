#!/usr/bin/env bash
# apply-inject-hop.sh
# Make hcxdumptool in-driver channel hopping work on qca6750 without the
# virtual_channel cts2s SoC reset. Apply on top of apply-inject.sh + apply-mon-xmit.sh,
# then build-qca6750-monitor.sh. Idempotent and anchored.
#
# Net design (consolidated; no diagnostic dead-ends):
#  1. Serialize the monitor channel switch against the injection helper create
#     with an atomic gate (g_inj_chan_op) + a locking wrapper around ensure_tx_vdev.
#  2. Do the monitor hop as a fresh START (PE deinit -> create) instead of an
#     in-place CSA restart, which on an up monitor vdev also emits CTS2S.
#  3. PIN the injection helper STA vdev: create it once, NEVER tear it down /
#     recreate it on a channel change. Tearing a second started vdev down while
#     the pdev holds the monitor channel context is what makes FW assert in
#     virtual_channel cts2s. The helper is only a shell so FW accepts mgmt TX;
#     the real TX channel rides per-frame in mgmt_params.chanfreq (one physical
#     radio, already tuned to the current channel by the monitor retune).
#
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-hop.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
W="$Q/core/wma/src/wma_frame_inject.c"
H="$Q/core/wma/inc/wma_frame_inject.h"
for f in "$C" "$W" "$H"; do [ -f "$f" ] || { echo "ERR: $f not found"; exit 1; }; done
cp -n "$C" "$C.bak-hop" 2>/dev/null || true
cp -n "$W" "$W.bak-hop" 2>/dev/null || true
cp -n "$H" "$H.bak-hop" 2>/dev/null || true

python3 - "$C" "$W" "$H" <<'PY'
import sys
C, W, H = sys.argv[1], sys.argv[2], sys.argv[3]

# ===================== WMA .c =====================
s = open(W, encoding="utf-8", errors="surrogateescape").read()

# (1) rename ensure definition to _locked
ren_old = "wma_injection_ensure_tx_vdev(tp_wma_handle wma,"
ren_new = "wma_injection_ensure_tx_vdev_locked(tp_wma_handle wma,"
if "wma_injection_ensure_tx_vdev_locked" not in s:
    if s.count(ren_old) != 1:
        print("ERR: ensure def anchor not unique (%d)" % s.count(ren_old)); sys.exit(1)
    s = s.replace(ren_old, ren_new, 1)

# (2) lock gate + acquire/release before the _locked definition
def_anchor = "static QDF_STATUS\nwma_injection_ensure_tx_vdev_locked(tp_wma_handle wma,"
helpers = (
"/* qca6750: serialize the monitor channel switch against the injection helper\n"
" * create. Concurrent vdev channel ops on one radio can trip the FW\n"
" * virtual_channel CTS2S assert. */\n"
"atomic_t g_inj_chan_op = ATOMIC_INIT(0);\n"
"\n"
"void wma_inj_chan_op_acquire(void)\n"
"{\n"
"\tint __i;\n"
"\n"
"\tfor (__i = 0; __i < 300; __i++) {\n"
"\t\tif (atomic_cmpxchg(&g_inj_chan_op, 0, 1) == 0)\n"
"\t\t\treturn;\n"
"\t\tmsleep(5);\n"
"\t}\n"
"\tatomic_set(&g_inj_chan_op, 1); /* safety valve after ~1.5s */\n"
"}\n"
"\n"
"void wma_inj_chan_op_release(void)\n"
"{\n"
"\tatomic_set(&g_inj_chan_op, 0);\n"
"}\n"
"\n")
if "g_inj_chan_op" not in s:
    if s.count(def_anchor) != 1:
        print("ERR: _locked def anchor not unique"); sys.exit(1)
    s = s.replace(def_anchor, helpers + def_anchor, 1)

# (3) PIN: helper exists -> return success, never destroy/recreate
pin_old = (
"\tif (g_inj_tx_vdev.created) {\n"
"\t\tif (g_inj_tx_vdev.chanfreq == chanfreq)\n"
"\t\t\treturn QDF_STATUS_SUCCESS;\n"
"\t\t/* Channel changed \u2013 tear down and recreate */\n"
"\t\twma_injection_destroy_tx_vdev(wma);\n"
"\t}\n")
pin_new = (
"\tif (g_inj_tx_vdev.created) {\n"
"\t\t/* qca6750: pinned. Do NOT tear down/recreate on a channel change --\n"
"\t\t * stopping/deleting a second started vdev while the monitor pdev holds\n"
"\t\t * a channel context makes FW assert in virtual_channel cts2s. The real\n"
"\t\t * TX channel is carried per-frame in mgmt_params.chanfreq. */\n"
"\t\treturn QDF_STATUS_SUCCESS;\n"
"\t}\n")
if "pinned. Do NOT tear down" not in s:
    if s.count(pin_old) != 1:
        print("ERR: created-block anchor not unique (%d)" % s.count(pin_old)); sys.exit(1)
    s = s.replace(pin_old, pin_new, 1)

# (4) locking wrapper after the _locked body
end_anchor = ("err_stop:\n"
              "\twmi_unified_vdev_delete_send(wma->wmi_handle, vid);\n"
              "\treturn status;\n"
              "}\n")
wrapper = end_anchor + (
"\n"
"/* locking wrapper: serialize the helper create against monitor switches */\n"
"static QDF_STATUS\n"
"wma_injection_ensure_tx_vdev(tp_wma_handle wma, uint8_t mon_vdev_id,\n"
"\t\t\t     uint32_t chanfreq)\n"
"{\n"
"\tQDF_STATUS status;\n"
"\n"
"\twma_inj_chan_op_acquire();\n"
"\tstatus = wma_injection_ensure_tx_vdev_locked(wma, mon_vdev_id, chanfreq);\n"
"\twma_inj_chan_op_release();\n"
"\treturn status;\n"
"}\n")
if "locking wrapper" not in s:
    if s.count(end_anchor) != 1:
        print("ERR: _locked end anchor not unique"); sys.exit(1)
    s = s.replace(end_anchor, wrapper, 1)
open(W, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: WMA .c (lock + wrapper + pinned helper)")

# ===================== WMA .h =====================
s = open(H, encoding="utf-8", errors="surrogateescape").read()
hanchor = "void wma_injection_sync_tx_vdev_chan(void *wma_ctx, uint32_t chanfreq);\n"
hnew = hanchor + ("void wma_inj_chan_op_acquire(void);\n"
                  "void wma_inj_chan_op_release(void);\n")
if "wma_inj_chan_op_acquire" not in s:
    if s.count(hanchor) != 1:
        print("ERR: sync decl anchor not unique in WMA .h"); sys.exit(1)
    s = s.replace(hanchor, hnew, 1)
open(H, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: WMA .h decls")

# ===================== HDD cfg80211.c =====================
s = open(C, encoding="utf-8", errors="surrogateescape").read()

ext_anchor = "void wma_injection_sync_tx_vdev_chan(void *wma_ctx, uint32_t chanfreq);\n"
ext_new = ext_anchor + ("void wma_inj_chan_op_acquire(void);\n"
                        "void wma_inj_chan_op_release(void);\n")
if "wma_inj_chan_op_acquire" not in s:
    if s.count(ext_anchor) != 1:
        print("ERR: sync extern anchor not unique in cfg80211.c"); sys.exit(1)
    s = s.replace(ext_anchor, ext_new, 1)

# acquire + START-style retune, right before the channel-change request
send_anchor = "\tstatus = sme_send_channel_change_req(mac_handle, req);\n"
send_new = (
"#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
"\twma_inj_chan_op_acquire(); /* serialize monitor switch vs helper create */\n"
"\t/* qca6750: a retune of an up monitor vdev as an in-place channel change\n"
"\t * becomes a CSA restart and FW can assert in virtual_channel cts2s. Bring\n"
"\t * the monitor PE session down then re-init so the channel change below runs\n"
"\t * as a fresh START (like boot). First set after load stays a plain start. */\n"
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
    if s.count(send_anchor) != 1:
        print("ERR: sme_send anchor not unique in cfg80211.c (%d)" % s.count(send_anchor)); sys.exit(1)
    s = s.replace(send_anchor, send_new, 1)

# release on send-error path
se_anchor = ("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
             "\t\tret = qdf_status_to_os_return(status);\n")
se_new = ("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
          "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
          "\t\twma_inj_chan_op_release();\n"
          "#endif\n"
          "\t\tret = qdf_status_to_os_return(status);\n")
if "wma_inj_chan_op_release();\n\t\tret = qdf_status_to_os_return" not in s:
    if s.count(se_anchor) != 1:
        print("ERR: send-error anchor not unique (%d)" % s.count(se_anchor)); sys.exit(1)
    s = s.replace(se_anchor, se_new, 1)

# release at the timeout (rec-to) path
to_anchor = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
             "\t\t/* qca6750 fw sends no monitor vdev-up event; force carrier so\n"
             "\t\t * netdev TX dispatches injected frames to our hook. */\n"
             "\t\tg_mon_ch_valid = true; /* qca6750 rec-to */\n")
to_new = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
          "\t\twma_inj_chan_op_release();\n"
          "\t\t/* qca6750 fw sends no monitor vdev-up event; force carrier so\n"
          "\t\t * netdev TX dispatches injected frames to our hook. */\n"
          "\t\tg_mon_ch_valid = true; /* qca6750 rec-to */\n")
if "wma_inj_chan_op_release();\n\t\t/* qca6750 fw sends no monitor" not in s:
    if s.count(to_anchor) != 1:
        print("ERR: rec-to anchor not unique"); sys.exit(1)
    s = s.replace(to_anchor, to_new, 1)

# release at the success (rec-ok) path
ok_anchor = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
             "\t/* qca6750: force carrier on success path too (fw sends no vdev-up evt) */\n"
             "\tg_mon_ch_valid = true; /* qca6750 rec-ok */\n")
ok_new = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
          "\twma_inj_chan_op_release();\n"
          "\t/* qca6750: force carrier on success path too (fw sends no vdev-up evt) */\n"
          "\tg_mon_ch_valid = true; /* qca6750 rec-ok */\n")
if "wma_inj_chan_op_release();\n\t/* qca6750: force carrier on success" not in s:
    if s.count(ok_anchor) != 1:
        print("ERR: rec-ok anchor not unique"); sys.exit(1)
    s = s.replace(ok_anchor, ok_new, 1)

open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: cfg80211.c (extern + acquire/retune + 3 releases)")
PY
echo "done."
