#!/usr/bin/env bash
# apply-setmonch-97c.sh — 97C/pineapple set_mon_ch fix.
# qca6750 FW never sends the monitor vdev-up event, so __wlan_hdd_cfg80211_set_mon_ch's
# qdf_wait_for_event_completion(WLAN_MONITOR_MODE_VDEV_UP_EVT) always times out and
# `iw set channel` (and hcxdumptool/wifite channel sets) fail with -110. Force
# netif_carrier_on and treat the timeout as success; also force carrier on the
# normal success path. (Replaces the 152V apply-setmonch-noop.sh, whose anchors
# don't match the pristine 97C function.)
# Idempotent. Usage: apply-setmonch-97c.sh <qcacld-3.0 dir>
set -euo pipefail
Q="${1:?usage: apply-setmonch-97c.sh <qcacld-3.0 dir>}"
F="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }

python3 - "$F" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
if 'qca6750: FW never sends monitor vdev-up' in s:
    print("already patched"); sys.exit(0)
old=("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
     "\t\treturn qdf_status_to_os_return(status);\n"
     "\t}\n\n"
     "\thdd_exit();\n\n"
     "\treturn 0;\n}")
if s.count(old)!=1:
    sys.exit("ERR: set_mon_ch tail anchor not unique (%d)"%s.count(old))
new=("\t\tadapter->monitor_mode_vdev_up_in_progress = false;\n"
     "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
     "\t\t/* qca6750: FW never sends monitor vdev-up event; the retune still\n"
     "\t\t * happened, so force carrier on and return success instead of\n"
     "\t\t * failing the channel set with -110. */\n"
     "\t\tnetif_carrier_on(adapter->dev);\n"
     "\t\tnetif_tx_wake_all_queues(adapter->dev);\n"
     "\t\thdd_exit();\n"
     "\t\treturn 0;\n"
     "#else\n"
     "\t\treturn qdf_status_to_os_return(status);\n"
     "#endif\n"
     "\t}\n\n"
     "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
     "\tnetif_carrier_on(adapter->dev);\n"
     "\tnetif_tx_wake_all_queues(adapter->dev);\n"
     "#endif\n"
     "\thdd_exit();\n\n"
     "\treturn 0;\n}")
s=s.replace(old,new,1)
open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("patched: set_mon_ch forces carrier-on (timeout treated as success)")
PY
echo "done."
