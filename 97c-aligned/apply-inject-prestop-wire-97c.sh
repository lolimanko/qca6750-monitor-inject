#!/usr/bin/env bash
# apply-inject-prestop-wire-97c.sh — wire the helper-vdev pre-stop cleanup (97C).
#
# ROOT CAUSE (confirmed on device by A/B): rmmod while an injection helper vdev
# exists makes the FW assert "cmnos_assert.c:400 Asserted in
# wlan_dev.c:dispatch_wlan_pdev_cmds" when the monitor vdev is torn down; with
# WPSS SSR recovery disabled on this device that escalates to a full reboot.
# rmmod with NO helper vdev unloads cleanly (no assert, no reboot). So the
# orphaned STA helper vdev is the cause.
#
# wma_injection_pre_stop_cleanup() exists for exactly this (PEER_DELETE →
# VDEV_STOP → VDEV_DELETE of the helper, while WMI is alive) but was never
# wired — integration.c, which upstream called it from, was dropped from the
# port. This wires it into hdd_driver_unload(), right before the SoC remove,
# so the helper vdev is gone before the monitor vdev teardown.
#
# Result: clean rmmod → reboot-free mon-off becomes possible.
#
# Idempotent. Usage: apply-inject-prestop-wire-97c.sh <.../qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-prestop-wire-97c.sh <qcacld-3.0 dir>}"
F="$Q/core/hdd/src/wlan_hdd_main.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }

python3 - "$F" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
changed=False

# include the inject header (guarded), after wma.h
if 'wma_frame_inject.h' not in s:
    a='#include "wma.h"\n'
    if s.count(a)!=1: sys.exit("ERR: wma.h include anchor not unique (%d)"%s.count(a))
    s=s.replace(a,a+
        "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
        '#include "wma_frame_inject.h"\n'
        "#endif\n",1)
    changed=True

# call pre_stop_cleanup before the SoC remove in hdd_driver_unload
if 'wma_injection_pre_stop_cleanup' not in s:
    a="\t/* trigger SoC remove */\n\twlan_hdd_unregister_driver();\n"
    if s.count(a)!=1: sys.exit("ERR: 'trigger SoC remove' anchor not unique (%d)"%s.count(a))
    pre=("#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
         "\t/*\n"
         "\t * Destroy the injection helper vdev while WMI is still alive, before\n"
         "\t * the monitor vdev is torn down. An orphaned STA helper vdev makes the\n"
         "\t * FW assert in dispatch_wlan_pdev_cmds; with SSR recovery disabled that\n"
         "\t * reboots the device.\n"
         "\t */\n"
         "\t{\n"
         "\t\ttp_wma_handle _inj_wma = cds_get_context(QDF_MODULE_ID_WMA);\n"
         "\n"
         "\t\tif (_inj_wma)\n"
         "\t\t\twma_injection_pre_stop_cleanup(_inj_wma);\n"
         "\t}\n"
         "#endif\n")
    s=s.replace(a,pre+a,1)
    changed=True

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("wlan_hdd_main.c: patched" if changed else "wlan_hdd_main.c: already patched")
PY
echo "done."
