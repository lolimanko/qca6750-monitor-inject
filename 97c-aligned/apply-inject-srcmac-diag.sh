#!/usr/bin/env bash
# apply-inject-srcmac-diag.sh — 97C injection source-MAC probe + completion wiring.
#
# WHY: inj_fire broadcast deauth with a locally-administered source (02:...) is
# confirmed over-air on 97C, but aireplay directed deauth with a real global
# BSSID (addr2=d0:21:f9:...) never reaches the air, even though both reach
# wma_send_injection_frame_to_fw and FW returns a completion for each. We need
# to know (a) which field the FW rejects on, and (b) the per-frame FW status.
#
# This patch does two things:
#   1. Adds module param `inj_src` (default "02:00:00:00:00:00"). inj_fire now
#      stamps addr2 (SA/TA) AND addr3 (BSSID) of its broadcast deauth with
#      inj_src, so we can fire the same broadcast frame with any source MAC
#      (local placeholder vs a real global AP BSSID) WITHOUT rebuilding.
#   2. Routes injection mgmt-TX completions (desc_id in 0x2000..0x2FFF) to
#      wma_handle_injection_fw_response() inside wma_process_mgmt_tx_completion.
#      That handler was dead code (integration.c, which upstream wired it, was
#      dropped from the port). Wiring it logs each frame's FW status
#      (OK / DISCARDED / NO_ACK), frees the leaked tx nbuf, and stops the
#      "desc_id:NNNN is out of bounds" spam.
#
# Idempotent. Usage:
#   apply-inject-srcmac-diag.sh <.../qcom/opensource/wlan/qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-srcmac-diag.sh <qcacld-3.0 dir>}"
HDD="$Q/core/hdd/src/wlan_hdd_frame_inject.c"
MGMT="$Q/core/wma/src/wma_mgmt.c"
[ -f "$HDD" ]  || { echo "ERR: $HDD not found";  exit 1; }
[ -f "$MGMT" ] || { echo "ERR: $MGMT not found"; exit 1; }

python3 - "$HDD" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# 1a. inj_src module param, right after g_inj_test_adapter decl.
if 'module_param_string(inj_src' not in s:
    a="static struct hdd_adapter *g_inj_test_adapter;\n"
    if s.count(a)!=1: sys.exit("ERR: g_inj_test_adapter anchor not unique (%d)"%s.count(a))
    add=(a+
         "/* inj_src: source MAC stamped into addr2(SA) + addr3(BSSID) of the\n"
         " * inj_fire broadcast deauth. Default is the locally-administered\n"
         " * placeholder; set to a real AP BSSID to probe FW source-MAC policy.\n"
         " *   echo d0:21:f9:d8:6b:48 > /sys/module/qca_cld3_qca6750/parameters/inj_src\n"
         " */\n"
         'static char g_inj_src_str[18] = "02:00:00:00:00:00";\n'
         "module_param_string(inj_src, g_inj_src_str, sizeof(g_inj_src_str), 0644);\n")
    s=s.replace(a,add,1); changed=True

# 1b. announce the src in the trigger log.
old_pr=('\tpr_err("INJFIRE: queueing 32 broadcast deauth for 02:00:00:00:00:00 '
        '(placeholder - edit for your target)\\n");')
if old_pr in s:
    s=s.replace(old_pr,
        '\tpr_err("INJFIRE: queueing 32 broadcast deauth, src/bssid=%s\\n", g_inj_src_str);',1)
    changed=True

# 1c. stamp addr2+addr3 from inj_src after the frame copy, inside the loop.
cp="\t\tqdf_mem_copy(req->frame_data, deauth, sizeof(deauth));\n"
if cp in s and 'inj_src stamp' not in s:
    if s.count(cp)!=1: sys.exit("ERR: deauth copy anchor not unique (%d)"%s.count(cp))
    stamp=(cp+
      "\t\t{ /* inj_src stamp: override addr2(SA/TA) + addr3(BSSID) */\n"
      "\t\t\tunsigned int _m[6];\n"
      "\t\t\tif (sscanf(g_inj_src_str,\n"
      "\t\t\t    \"%x:%x:%x:%x:%x:%x\",\n"
      "\t\t\t    &_m[0],&_m[1],&_m[2],&_m[3],&_m[4],&_m[5]) == 6) {\n"
      "\t\t\t\tint _k;\n"
      "\t\t\t\tfor (_k = 0; _k < 6; _k++) {\n"
      "\t\t\t\t\treq->frame_data[10 + _k] = (uint8_t)_m[_k];\n"
      "\t\t\t\t\treq->frame_data[16 + _k] = (uint8_t)_m[_k];\n"
      "\t\t\t\t}\n"
      "\t\t\t}\n"
      "\t\t}\n")
    s=s.replace(cp,stamp,1); changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("HDD: patched" if changed else "HDD: already patched")
PY

python3 - "$MGMT" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# 2a. include wma_frame_inject.h (for WMA_INJECTION_DESC_ID_* + the handler proto)
if 'wma_frame_inject.h' not in s:
    a='#include "wma_internal.h"\n'
    if s.count(a)!=1: sys.exit("ERR: wma_internal.h include anchor not unique (%d)"%s.count(a))
    s=s.replace(a,a+
        "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
        '#include "wma_frame_inject.h"\n'
        "#endif\n",1)
    changed=True

# 2b. route injection desc_ids to the injection completion handler
if 'injection completion route' not in s:
    a=('\twma_debug("status: %s wmi_desc_id: %d",\n'
       '\t\t  wma_get_status_str(status), desc_id);\n')
    if s.count(a)!=1: sys.exit("ERR: mgmt-tx-completion debug anchor not unique (%d)"%s.count(a))
    route=("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
           "\t/* injection completion route: our desc_ids (0x2000..0x2FFF) are not\n"
           "\t * in the mgmt_txrx pool; hand them to the injection handler (status\n"
           "\t * log + nbuf free) instead of hitting the out-of-bounds path. */\n"
           "\tif ((desc_id & ~WMA_INJECTION_DESC_ID_MASK) == WMA_INJECTION_DESC_ID_BASE) {\n"
           "\t\twma_handle_injection_fw_response(wma_handle, desc_id, status);\n"
           "\t\treturn 0;\n"
           "\t}\n"
           "#endif\n")
    s=s.replace(a,route+a,1)
    changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("wma_mgmt: patched" if changed else "wma_mgmt: already patched")
PY
echo "done."
