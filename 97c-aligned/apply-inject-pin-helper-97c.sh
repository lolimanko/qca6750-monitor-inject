#!/usr/bin/env bash
# apply-inject-pin-helper-97c.sh — pin the injection helper vdev (97C).
#
# ROOT CAUSE (confirmed on device): wma_injection_ensure_tx_vdev() destroys and
# recreates the hidden helper STA vdev whenever the TX channel changes. Tearing
# down a vdev while the monitor is live crashes this qca6750 (cts2s assert /
# SoC reset / reboot). Pure hopping or pure injection are each fine; the crash
# only appears when injection follows a channel change (exactly what hcxdumptool
# / wifite do), which is why heavy sessions stall or reboot.
#
# FIX: never destroy/recreate the helper on a channel change. Create it once and
# PIN it. The per-frame mgmt_params.chanfreq already carries the monitor's
# current channel, and the single radio follows the monitor's retune, so the
# helper never needs re-STARTing on the new channel.
#
# Idempotent. Usage:
#   apply-inject-pin-helper-97c.sh <.../qcom/opensource/wlan/qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-pin-helper-97c.sh <qcacld-3.0 dir>}"
F="$Q/core/wma/src/wma_frame_inject.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }

python3 - "$F" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()

if 'PIN the helper vdev' in s:
    print("already pinned (ok)"); sys.exit(0)

old=("\tif (g_inj_tx_vdev.created) {\n"
     "\t\tif (g_inj_tx_vdev.chanfreq == chanfreq)\n"
     "\t\t\treturn QDF_STATUS_SUCCESS;\n"
     "\t\t/* Channel changed – tear down and recreate */\n"
     "\t\twma_injection_destroy_tx_vdev(wma);\n"
     "\t}")
if s.count(old)!=1:
    sys.exit("ERR: ensure_tx_vdev destroy block anchor not unique (%d)"%s.count(old))

new=("\tif (g_inj_tx_vdev.created) {\n"
     "\t\t/*\n"
     "\t\t * PIN the helper vdev: NEVER destroy/recreate on channel\n"
     "\t\t * change. Tearing down a vdev while the monitor is live\n"
     "\t\t * crashes this chip (cts2s assert / SoC reset). The TX\n"
     "\t\t * channel is carried per-frame via mgmt_params.chanfreq and\n"
     "\t\t * the single radio follows the monitor retune, so the helper\n"
     "\t\t * never needs re-STARTing. Just record the latest channel.\n"
     "\t\t */\n"
     "\t\tg_inj_tx_vdev.chanfreq = chanfreq;\n"
     "\t\treturn QDF_STATUS_SUCCESS;\n"
     "\t}")
s=s.replace(old,new,1)
open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("patched: helper vdev pinned (no destroy/recreate on channel change)")
PY
echo "done."
