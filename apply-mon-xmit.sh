#!/usr/bin/env bash
# apply-mon-xmit.sh — give the monitor net_device a .ndo_start_xmit that routes
# frames to the SAFE direct-enqueue injection path. Without this, monitor TX
# (aireplay/wifite/hcxdumptool) hits a NULL ndo_start_xmit -> kernel oops/reboot.
# Idempotent. Usage: ./apply-mon-xmit.sh [QCACLD_DIR]
set -euo pipefail
Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
F="$Q/core/hdd/src/wlan_hdd_main.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }
echo ">> target: $F"

python3 - "$F" <<'PY'
import sys, re
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
if 'hdd_mon_hard_start_xmit' in s:
    print("-- mon xmit already present"); sys.exit(0)

struct_anchor='static const struct net_device_ops wlan_mon_drv_ops = {'
if s.count(struct_anchor)!=1:
    sys.exit("ERR: wlan_mon_drv_ops struct anchor not unique (%d)"%s.count(struct_anchor))

fn = ('#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
      '/* qca6750: monitor mode ships no TX handler. Route monitor-netdev TX\n'
      ' * (aireplay/wifite/hcxdumptool) to the safe direct-enqueue injection path\n'
      ' * instead of leaving ndo_start_xmit NULL, which NULL-derefs (reboot) the\n'
      ' * moment a tool actually transmits a frame. */\n'
      'static netdev_tx_t hdd_mon_hard_start_xmit(struct sk_buff *skb,\n'
      '\t\t\t\t\t   struct net_device *dev)\n'
      '{\n'
      '\tstruct hdd_adapter *adapter = WLAN_HDD_GET_PRIV_PTR(dev);\n'
      '\n'
      '\tif (adapter && adapter->injection_ctx)\n'
      '\t\thdd_monitor_mode_tx_inject(adapter, dev, skb);\n'
      '\telse\n'
      '\t\tkfree_skb(skb);\n'
      '\treturn NETDEV_TX_OK;\n'
      '}\n'
      '#endif\n\n')

# 1) define the function just before the struct
s=s.replace(struct_anchor, fn+struct_anchor, 1)

# 2) add the .ndo_start_xmit member right after .ndo_open = hdd_mon_open,
m=re.search(r'\n([ \t]*)\.ndo_open = hdd_mon_open,\n', s)
if not m:
    sys.exit("ERR: '.ndo_open = hdd_mon_open,' not found in wlan_mon_drv_ops")
indent=m.group(1)
member=('\n'+indent+'.ndo_open = hdd_mon_open,\n'
        '#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
        +indent+'.ndo_start_xmit = hdd_mon_hard_start_xmit,\n'
        '#endif\n')
s=s.replace(m.group(0), member, 1)

open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print(">> mon xmit handler + .ndo_start_xmit inserted")
PY
echo ">> DONE. Rebuild qca_cld3_qca6750.ko."
