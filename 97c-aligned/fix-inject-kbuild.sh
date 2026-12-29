#!/usr/bin/env bash
# fix-inject-kbuild.sh — put the frame-injection objs into $(OBJS) BEFORE the
# module is assembled. The apply-inject.sh overlay appended
# "HDD_OBJS += wlan_hdd_frame_inject.o" at the END of Kbuild, but on the peridot
# (97C) Kbuild, HDD_OBJS is consumed mid-file ($(call add-wlan-objs,hdd,...)) and
# $(MODNAME)-y := $(OBJS) is set with := well BEFORE the end, so the late append
# (and even a late add-wlan-objs) is a no-op -> the inject .o never links ->
# insmod fails with "Unknown symbol hdd_init_frame_injection" etc.
# Fix: register the inject objs via add-wlan-objs just BEFORE the module block.
# Idempotent. Usage: fix-inject-kbuild.sh <qcacld-3.0 dir>
set -euo pipefail
Q="${1:?usage: fix-inject-kbuild.sh <qcacld-3.0 dir>}"
KB="$Q/Kbuild"
[ -f "$KB" ] || { echo "ERR: $KB not found"; exit 1; }

python3 - "$KB" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
if 'add-wlan-objs,hdd_inject' in s:
    print("already fixed"); sys.exit(0)
anchor='# Module information used by KBuild framework\nobj-$(CONFIG_QCA_CLD_WLAN) += $(MODNAME).o\n'
if s.count(anchor)!=1:
    sys.exit("ERR: module-assembly anchor not found/unique (%d)"%s.count(anchor))
block=('#### frame-injection objs: register into $(OBJS) BEFORE module assembly ####\n'
       'ifeq ($(CONFIG_FEATURE_FRAME_INJECTION_SUPPORT), y)\n'
       'ccflags-y += -DFEATURE_FRAME_INJECTION_SUPPORT\n'
       '$(call add-wlan-objs,hdd_inject,$(HDD_SRC_DIR)/wlan_hdd_frame_inject.o $(HDD_SRC_DIR)/wlan_hdd_frame_inject_debug.o $(HDD_SRC_DIR)/wlan_hdd_frame_validate.o $(HDD_SRC_DIR)/wlan_hdd_inject_security.o)\n'
       '$(call add-wlan-objs,wma_inject,$(WMA_SRC_DIR)/wma_frame_inject.o)\n'
       'endif\n\n')
s=s.replace(anchor, block+anchor, 1)
open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("patched: inject objs registered before module assembly")
PY
echo "done."
