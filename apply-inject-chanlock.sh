#!/usr/bin/env bash
# apply-inject-chanlock.sh   (apply AFTER apply-inject-hop-serialize.sh)
# Mutually exclude the monitor channel switch (set_mon_ch) and the injection
# helper-vdev recreate (ensure_tx_vdev). Doing both vdev channel operations on
# one radio concurrently is what trips the FW virtual-channel CTS2S assert when
# hcxdumptool hops channels. A simple atomic "channel op in progress" gate makes
# whichever starts first run to completion while the other waits, so the helper
# recreate always happens with the monitor vdev settled (the safe single-channel
# situation) and never overlaps a switch.
#
# Run from the qcacld-3.0 source root:
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-chanlock.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
W="$Q/core/wma/src/wma_frame_inject.c"
H="$Q/core/wma/inc/wma_frame_inject.h"
for f in "$C" "$W" "$H"; do [ -f "$f" ] || { echo "ERR: $f not found"; exit 1; }; done
cp -n "$C" "$C.bak-chanlock" 2>/dev/null || true
cp -n "$W" "$W.bak-chanlock" 2>/dev/null || true
cp -n "$H" "$H.bak-chanlock" 2>/dev/null || true

python3 - "$C" "$W" "$H" <<'PY'
import sys
C, W, H = sys.argv[1], sys.argv[2], sys.argv[3]

# ================= WMA .c =================
s = open(W, encoding="utf-8", errors="surrogateescape").read()

# 1) rename the ensure definition to _locked (unique: takes tp_wma_handle wma)
ren_old = "wma_injection_ensure_tx_vdev(tp_wma_handle wma,"
ren_new = "wma_injection_ensure_tx_vdev_locked(tp_wma_handle wma,"
if "wma_injection_ensure_tx_vdev_locked" not in s:
    if s.count(ren_old) != 1:
        print("ERR: ensure definition anchor not unique (%d)" % s.count(ren_old)); sys.exit(1)
    s = s.replace(ren_old, ren_new, 1)

# 2) insert the lock globals/helpers right before the (renamed) definition
def_anchor = "static QDF_STATUS\nwma_injection_ensure_tx_vdev_locked(tp_wma_handle wma,"
helpers = (
"/* qca6750: serialize monitor channel switch vs injection helper-vdev recreate.\n"
" * 0 = free, 1 = a channel operation (monitor switch OR helper recreate) is in\n"
" * progress. Concurrent vdev channel ops on one radio trip the FW\n"
" * virtual-channel CTS2S assert during hcxdumptool hopping. */\n"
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

# 3) add the locking wrapper right after the _locked function body ends
end_anchor = ("err_stop:\n"
              "\twmi_unified_vdev_delete_send(wma->wmi_handle, vid);\n"
              "\treturn status;\n"
              "}\n")
wrapper = end_anchor + (
"\n"
"/* locking wrapper: serialize the helper recreate against monitor switches */\n"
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
print("OK: WMA .c lock helpers + wrapper")

# ================= WMA .h =================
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

# ================= HDD cfg80211.c =================
s = open(C, encoding="utf-8", errors="surrogateescape").read()

# externs next to the existing sync extern
ext_anchor = "void wma_injection_sync_tx_vdev_chan(void *wma_ctx, uint32_t chanfreq);\n"
ext_new = ext_anchor + ("void wma_inj_chan_op_acquire(void);\n"
                        "void wma_inj_chan_op_release(void);\n")
if "wma_inj_chan_op_acquire" not in s:
    if s.count(ext_anchor) != 1:
        print("ERR: sync extern anchor not unique in cfg80211.c"); sys.exit(1)
    s = s.replace(ext_anchor, ext_new, 1)

# acquire right before sending the channel-change request
acq_anchor = "\tstatus = sme_send_channel_change_req(mac_handle, req);\n"
acq_new = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
           "\twma_inj_chan_op_acquire(); /* block helper-vdev recreate during switch */\n"
           "#endif\n" + acq_anchor)
if "wma_inj_chan_op_acquire(); /* block" not in s:
    if s.count(acq_anchor) != 1:
        print("ERR: sme_send anchor not unique"); sys.exit(1)
    s = s.replace(acq_anchor, acq_new, 1)

# release on send-error path
se_anchor = ("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
             "\t\tret = qdf_status_to_os_return(status);\n")
se_new = ("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
          "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
          "\t\twma_inj_chan_op_release();\n"
          "#endif\n"
          "\t\tret = qdf_status_to_os_return(status);\n")
if s.count(se_anchor) != 1:
    print("ERR: send-error anchor not unique (%d)" % s.count(se_anchor)); sys.exit(1)
s = s.replace(se_anchor, se_new, 1)

# release at top of timeout path (rec-to)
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
        print("ERR: timeout-path anchor not unique"); sys.exit(1)
    s = s.replace(to_anchor, to_new, 1)

# release at top of success path (rec-ok)
ok_anchor = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
             "\t/* qca6750: force carrier on success path too (fw sends no vdev-up evt) */\n"
             "\tg_mon_ch_valid = true; /* qca6750 rec-ok */\n")
ok_new = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
          "\twma_inj_chan_op_release();\n"
          "\t/* qca6750: force carrier on success path too (fw sends no vdev-up evt) */\n"
          "\tg_mon_ch_valid = true; /* qca6750 rec-ok */\n")
if "wma_inj_chan_op_release();\n\t/* qca6750: force carrier on success" not in s:
    if s.count(ok_anchor) != 1:
        print("ERR: success-path anchor not unique"); sys.exit(1)
    s = s.replace(ok_anchor, ok_new, 1)

open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: cfg80211.c acquire + 3 releases")
PY
echo "done."
