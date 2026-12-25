#!/usr/bin/env bash
# apply-inject-drop-before-switch.sh  (apply AFTER apply-inject-chanlock.sh)
#
# Root cause of the hcxdumptool-hopping CTS2S reboot: serializing the host
# calls is not enough. The injection helper STA vdev stays UP on the old
# channel after a hop, so when the monitor vdev switches to the next channel
# there are two vdevs on two different channels on one radio = MCC. The
# qca6750 internal single-channel radio FW has no MCC support, so its
# virtual_channel code asserts (wlan_virtual_chan_send_cts2s) during the
# monitor switch.
#
# Fix: tear the helper vdev DOWN *before* every monitor channel switch (under
# the g_inj_chan_op lock that chanlock added), so the switch happens with only
# the monitor vdev up. The helper is recreated co-channel lazily at the next
# injection, i.e. only ever while the monitor is settled -- the same stable
# config as single-channel operation, repeated each dwell.
#
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-inject-drop-before-switch.sh
set -euo pipefail
Q="${1:-$PWD}"
C="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
W="$Q/core/wma/src/wma_frame_inject.c"
H="$Q/core/wma/inc/wma_frame_inject.h"
for f in "$C" "$W" "$H"; do [ -f "$f" ] || { echo "ERR: $f not found"; exit 1; }; done
cp -n "$C" "$C.bak-dropsw" 2>/dev/null || true
cp -n "$W" "$W.bak-dropsw" 2>/dev/null || true
cp -n "$H" "$H.bak-dropsw" 2>/dev/null || true

python3 - "$C" "$W" "$H" <<'PY'
import sys
C, W, H = sys.argv[1], sys.argv[2], sys.argv[3]

# precondition: chanlock must already be applied
sC = open(C, encoding="utf-8", errors="surrogateescape").read()
if "wma_inj_chan_op_acquire(); /* block" not in sC:
    print("ERR: chanlock not applied first (acquire not found in cfg80211.c)"); sys.exit(1)

# ================= WMA .c: add drop function after destroy() =================
s = open(W, encoding="utf-8", errors="surrogateescape").read()
dest_end = ("\twma_info(\"Injection TX helper vdev destroyed: vdev_id=%u\",\n"
            "\t\t g_inj_tx_vdev.vdev_id);\n"
            "\tqdf_mem_zero(&g_inj_tx_vdev, sizeof(g_inj_tx_vdev));\n"
            "}\n")
drop_fn = dest_end + (
"\n"
"/* qca6750: tear the helper vdev down BEFORE a monitor channel switch so the\n"
" * switch runs with only the monitor vdev up. A helper left up on the old\n"
" * channel while the monitor hops to a new one is an MCC config the single-\n"
" * channel FW has no support for -> virtual_channel CTS2S assert. Caller must\n"
" * hold g_inj_chan_op. The helper is recreated co-channel lazily at the next\n"
" * injection (while the monitor is settled). */\n"
"void wma_injection_drop_tx_vdev(void *wma_ctx)\n"
"{\n"
"\ttp_wma_handle wma = (tp_wma_handle)wma_ctx;\n"
"\n"
"\tif (!wma || !g_inj_tx_vdev.created)\n"
"\t\treturn;\n"
"\twma_err(\"Injection: drop helper vdev %u (freq %u) before monitor switch\",\n"
"\t\tg_inj_tx_vdev.vdev_id, g_inj_tx_vdev.chanfreq);\n"
"\twma_injection_destroy_tx_vdev(wma);\n"
"}\n")
if "wma_injection_drop_tx_vdev" not in s:
    if s.count(dest_end) != 1:
        print("ERR: destroy() end anchor not unique (%d)" % s.count(dest_end)); sys.exit(1)
    s = s.replace(dest_end, drop_fn, 1)
open(W, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: WMA .c drop function")

# ================= WMA .h: declare =================
s = open(H, encoding="utf-8", errors="surrogateescape").read()
hanchor = "void wma_inj_chan_op_release(void);\n"
hnew = hanchor + "void wma_injection_drop_tx_vdev(void *wma_ctx);\n"
if "wma_injection_drop_tx_vdev" not in s:
    if s.count(hanchor) != 1:
        print("ERR: release decl anchor not unique in WMA .h"); sys.exit(1)
    s = s.replace(hanchor, hnew, 1)
open(H, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: WMA .h decl")

# ================= HDD cfg80211.c: extern + call before switch =================
s = sC
ext_anchor = ("void wma_inj_chan_op_acquire(void);\n"
              "void wma_inj_chan_op_release(void);\n")
ext_new = ext_anchor + "void wma_injection_drop_tx_vdev(void *wma_ctx);\n"
if "wma_injection_drop_tx_vdev" not in s:
    if s.count(ext_anchor) != 1:
        print("ERR: lock extern anchor not unique in cfg80211.c"); sys.exit(1)
    s = s.replace(ext_anchor, ext_new, 1)

acq_block = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
             "\twma_inj_chan_op_acquire(); /* block helper-vdev recreate during switch */\n"
             "#endif\n")
acq_new = ("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
           "\twma_inj_chan_op_acquire(); /* block helper-vdev recreate during switch */\n"
           "\t/* drop helper so the switch runs with only the monitor vdev up (no MCC) */\n"
           "\t{\n"
           "\t\tvoid *__wma = cds_get_context(QDF_MODULE_ID_WMA);\n"
           "\t\tif (__wma)\n"
           "\t\t\twma_injection_drop_tx_vdev(__wma);\n"
           "\t}\n"
           "#endif\n")
if "wma_injection_drop_tx_vdev(__wma);" not in s:
    if s.count(acq_block) != 1:
        print("ERR: acquire block anchor not unique in cfg80211.c (%d)" % s.count(acq_block)); sys.exit(1)
    s = s.replace(acq_block, acq_new, 1)
open(C, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("OK: cfg80211.c extern + drop-before-switch call")
PY
echo "done."
