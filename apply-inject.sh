#!/usr/bin/env bash
# apply-inject.sh — overlay kimocoder frame-injection onto kaanapali qcacld-3.0
# Idempotent. Run from the inject-port dir. Usage:
#   ./apply-inject.sh [QCACLD_DIR]
# default QCACLD_DIR = ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
set -euo pipefail

Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
HERE="$(cd "$(dirname "$0")" && pwd)"
F="$HERE/files"

[ -d "$Q/core/hdd/src" ] || { echo "ERR: $Q doesn't look like qcacld-3.0"; exit 1; }
echo ">> target: $Q"

# ---------- 1. copy the 12 injection files ----------
cp -v "$F"/hdd_inc/*.h "$Q/core/hdd/inc/"
cp -v "$F"/hdd_src/*.c "$Q/core/hdd/src/"
cp -v "$F"/wma_inc/*.h "$Q/core/wma/inc/"
cp -v "$F"/wma_src/*.c "$Q/core/wma/src/"

# ---------- 2. append the two monitor-netdev tx helpers to frame_inject.c ----------
FI="$Q/core/hdd/src/wlan_hdd_frame_inject.c"
if ! grep -q "inject-port overlay: monitor-netdev tx inject helpers" "$FI"; then
  cat "$F/_tx_helpers_append.c" >> "$FI"
  echo ">> appended tx helpers to wlan_hdd_frame_inject.c"
else echo "-- tx helpers already present"; fi

python3 - "$Q" <<'PY'
import sys,re,io
Q=sys.argv[1]
def rd(p): return open(p,encoding='utf-8',errors='surrogateescape').read()
def wr(p,s): open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)

# ---------- 3. struct hdd_adapter: add injection_ctx field ----------
mh=f"{Q}/core/hdd/inc/wlan_hdd_main.h"; s=rd(mh)
if "struct hdd_injection_ctx *injection_ctx;" not in s:
    s=s.replace("struct hdd_adapter {\n",
      "struct hdd_adapter {\n"
      "#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
      "\tstruct hdd_injection_ctx *injection_ctx;\n"
      "#endif\n",1)
    wr(mh,s); print(">> added injection_ctx field to struct hdd_adapter")
else: print("-- injection_ctx field already present")

# ---------- 4. tx_rx.c: include + hook in __hdd_hard_start_xmit ----------
tx=f"{Q}/core/hdd/src/wlan_hdd_tx_rx.c"; s=rd(tx)
if '#include "wlan_hdd_frame_inject.h"' not in s:
    # add include after the first #include line block (after wlan_hdd_tx_rx.h include if present)
    anchor='#include "wlan_hdd_tx_rx.h"'
    if anchor in s:
        s=s.replace(anchor, anchor+'\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n#include "wlan_hdd_frame_inject.h"\n#endif',1)
    else:
        s='#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n#include "wlan_hdd_frame_inject.h"\n#endif\n'+s
    print(">> added frame_inject.h include to tx_rx.c")
hook=('#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
      '\tif (hdd_is_monitor_tx_dev(adapter, dev)) {\n'
      '\t\thdd_monitor_mode_tx_inject(adapter, dev, skb);\n'
      '\t\treturn;\n'
      '\t}\n'
      '#endif\n')
if "hdd_is_monitor_tx_dev(adapter, dev)" not in s:
    # insert at start of __hdd_hard_start_xmit body, before hdd_drop_tx_packet_on_ftm
    m=re.search(r'(static void __hdd_hard_start_xmit\(struct sk_buff \*skb,.*?\{\n)', s, re.S)
    if not m: sys.exit("ERR: __hdd_hard_start_xmit not found in tx_rx.c")
    # find the first 'if (hdd_drop_tx_packet_on_ftm(skb))' after the fn start
    start=m.end()
    idx=s.find("if (hdd_drop_tx_packet_on_ftm(skb))", start)
    if idx<0:
        # fallback: insert right after opening brace
        idx=start
    s=s[:idx]+hook+"\n\t"+s[idx:]
    print(">> inserted xmit inject hook")
    wr(tx,s)
else:
    print("-- xmit hook already present"); wr(tx,s)

# ---------- 5. __hdd_mon_open: init injection ----------
mn=f"{Q}/core/hdd/src/wlan_hdd_main.c"; s=rd(mn)
if '#include "wlan_hdd_frame_inject.h"' not in s:
    s=s.replace('#include "wlan_hdd_main.h"',
                '#include "wlan_hdd_main.h"\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n#include "wlan_hdd_frame_inject.h"\n#endif',1)
if "hdd_init_frame_injection(adapter)" not in s:
    needle='hdd_err("hdd_start_adapters() successful !");'
    if needle not in s: sys.exit("ERR: mon_open success anchor not found")
    inj=(needle+'\n'
         '#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
         '\t\t\thdd_init_frame_injection(adapter);\n'
         '#endif')
    s=s.replace(needle, inj, 1)
    print(">> wired hdd_init_frame_injection into __hdd_mon_open")
else: print("-- mon_open init already present")
wr(mn,s)

# ---------- 6. Kbuild: objs + ccflags ----------
kb=f"{Q}/Kbuild"; s=rd(kb)
if "wlan_hdd_frame_inject.o" not in s:
    block=('\n#### frame injection (inject-port overlay) ####\n'
           'ifeq ($(CONFIG_FEATURE_FRAME_INJECTION_SUPPORT), y)\n'
           'ccflags-y += -DFEATURE_FRAME_INJECTION_SUPPORT\n'
           'HDD_OBJS += $(HDD_SRC_DIR)/wlan_hdd_frame_inject.o\n'
           'HDD_OBJS += $(HDD_SRC_DIR)/wlan_hdd_frame_inject_debug.o\n'
           'HDD_OBJS += $(HDD_SRC_DIR)/wlan_hdd_frame_validate.o\n'
           'HDD_OBJS += $(HDD_SRC_DIR)/wlan_hdd_inject_security.o\n'
           'WMA_OBJS += $(WMA_SRC_DIR)/wma_frame_inject.o\n'
           'endif\n')
    # append near end, before final module obj assembly if detectable; else EOF
    s=s+block
    wr(kb,s); print(">> added inject objs + ccflags to Kbuild")
else: print("-- Kbuild objs already present")
PY

# ---------- 7. defconfig: enable the feature ----------
DC="$Q/configs/cliffs_monitor_defconfig"
if [ -f "$DC" ]; then
  grep -q "CONFIG_FEATURE_FRAME_INJECTION_SUPPORT" "$DC" || \
    echo "CONFIG_FEATURE_FRAME_INJECTION_SUPPORT := y" >> "$DC"
  echo ">> defconfig updated: $DC"
else
  echo "!! $DC not found — add 'CONFIG_FEATURE_FRAME_INJECTION_SUPPORT := y' to your WLAN_PROFILE defconfig manually"
fi

echo
echo ">> DONE. Next: rebuild (same make line as monitor build), watch for compile errors."
echo ">> If build complains about CONFIG_FEATURE_FRAME_INJECTION_SUPPORT not propagating,"
echo ">>   add  CONFIG_FEATURE_FRAME_INJECTION_SUPPORT=y  to the make command too."
