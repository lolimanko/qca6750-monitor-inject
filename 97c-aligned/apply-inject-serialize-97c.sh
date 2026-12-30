#!/usr/bin/env bash
# apply-inject-serialize-97c.sh — serialize injection vs monitor channel change.
#
# ROOT CAUSE (confirmed on device): pinning the helper vdev removed the
# destroy-crash, but injecting WHILE the monitor vdev/radio is retuning still
# resets the SoC. Gentle cross-channel injection (set channel, settle, then
# inject) is stable; only the rapid interleave of set-channel + inject crashes.
# So it is a timing race between the channel switch and the mgmt-TX worker.
#
# FIX: set_mon_ch marks a timestamp (and briefly drains in-flight TX) before
# each monitor channel change. The injection send path then skips frames for a
# short settle window (default 250 ms) after any channel change, so we never
# inject while the radio is retuning. Dropping a few deauths during a hop is
# harmless; real use already wants deauth only after the channel settles.
#
# Run AFTER the inject overlay + pin patch. Idempotent.
# Usage: apply-inject-serialize-97c.sh <.../qcom/opensource/wlan/qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-serialize-97c.sh <qcacld-3.0 dir>}"
C="$Q/core/wma/src/wma_frame_inject.c"
H="$Q/core/wma/inc/wma_frame_inject.h"
G="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
for f in "$C" "$H" "$G"; do [ -f "$f" ] || { echo "ERR: $f not found"; exit 1; }; done

python3 - "$C" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# 1. global timestamp + mark function, after the debug-cache array.
if 'wma_injection_mark_chan_op' not in s:
    a=("static struct wma_injection_debug_info\n"
       "\tg_wma_injection_debug_cache[WMA_INJECTION_DEBUG_CACHE_SIZE];\n")
    if s.count(a)!=1: sys.exit("ERR: debug-cache array anchor not unique (%d)"%s.count(a))
    add=(a+"\n"
       "/*\n"
       " * Channel-op serialization: set_mon_ch marks a timestamp before each\n"
       " * monitor channel change; the injection TX path skips frames for a short\n"
       " * settle window afterward, so we never inject while the monitor vdev/radio\n"
       " * is retuning (that races in FW and resets the SoC).\n"
       " */\n"
       "#define WMA_INJ_CHAN_SETTLE_US 250000\n"
       "static uint64_t g_inj_chan_op_ts;\n"
       "\n"
       "void wma_injection_mark_chan_op(void)\n"
       "{\n"
       "\tg_inj_chan_op_ts = qdf_get_log_timestamp();\n"
       "\t/* let any in-flight worker TX finish before the radio retunes */\n"
       "\tmsleep(8);\n"
       "}\n")
    s=s.replace(a,add,1); changed=True

# 2. skip check at the top of wma_send_injection_frame_to_fw.
if 'radio retuning; skip' not in s:
    a=("\t\twma_err(\"Invalid parameters: wma_handle=%pK, req=%pK\",\n"
       "\t\t\twma_handle, req);\n"
       "\t\treturn QDF_STATUS_E_INVAL;\n"
       "\t}\n"
       "\n"
       "\tif (!inject_patch_banner_logged) {\n")
    if s.count(a)!=1: sys.exit("ERR: wma_send top anchor not unique (%d)"%s.count(a))
    skip=("\t\twma_err(\"Invalid parameters: wma_handle=%pK, req=%pK\",\n"
       "\t\t\twma_handle, req);\n"
       "\t\treturn QDF_STATUS_E_INVAL;\n"
       "\t}\n"
       "\n"
       "\tif (g_inj_chan_op_ts) {\n"
       "\t\tuint64_t _age = qdf_log_timestamp_to_usecs(\n"
       "\t\t\tqdf_get_log_timestamp() - g_inj_chan_op_ts);\n"
       "\t\tif (_age < WMA_INJ_CHAN_SETTLE_US)\n"
       "\t\t\treturn QDF_STATUS_SUCCESS; /* radio retuning; skip */\n"
       "\t}\n"
       "\n"
       "\tif (!inject_patch_banner_logged) {\n")
    s=s.replace(a,skip,1); changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("wma_frame_inject.c: patched" if changed else "wma_frame_inject.c: already patched")
PY

python3 - "$H" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# prototype in the FEATURE block
if 'void wma_injection_mark_chan_op(void);' not in s:
    a="void wma_injection_pre_stop_cleanup(tp_wma_handle wma_handle);\n"
    if s.count(a)!=1: sys.exit("ERR: pre_stop_cleanup proto anchor not unique (%d)"%s.count(a))
    s=s.replace(a,a+
        "\n/* Mark a monitor channel change so the inject path pauses briefly. */\n"
        "void wma_injection_mark_chan_op(void);\n",1)
    changed=True

# no-op stub in the #else block
if 'static inline void wma_injection_mark_chan_op(void)' not in s:
    a=("static inline void wma_injection_pre_stop_cleanup(tp_wma_handle wma_handle)\n"
       "{\n"
       "}\n")
    if s.count(a)!=1: sys.exit("ERR: pre_stop_cleanup stub anchor not unique (%d)"%s.count(a))
    s=s.replace(a,a+
        "\nstatic inline void wma_injection_mark_chan_op(void)\n{\n}\n",1)
    changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("wma_frame_inject.h: patched" if changed else "wma_frame_inject.h: already patched")
PY

python3 - "$G" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# include the inject header (guarded)
if 'wma_frame_inject.h' not in s:
    a='#include "wma.h"\n'
    if s.count(a)!=1: sys.exit("ERR: wma.h include anchor not unique (%d)"%s.count(a))
    s=s.replace(a,a+
        "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
        '#include "wma_frame_inject.h"\n'
        "#endif\n",1)
    changed=True

# mark before the monitor channel change
if 'wma_injection_mark_chan_op()' not in s:
    a="\tstatus = sme_send_channel_change_req(mac_handle, req);\n"
    if s.count(a)!=1: sys.exit("ERR: sme_send_channel_change_req anchor not unique (%d)"%s.count(a))
    s=s.replace(a,
        "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
        "\t/* pause injection while the monitor retunes (avoids FW race/reset) */\n"
        "\twma_injection_mark_chan_op();\n"
        "#endif\n"+a,1)
    changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("wlan_hdd_cfg80211.c: patched" if changed else "wlan_hdd_cfg80211.c: already patched")
PY
echo "done."
