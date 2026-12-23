#!/usr/bin/env bash
# apply-setmonch-noop.sh — skip no-op same-channel/BW monitor channel sets so a
# redundant set_mon_ch does NOT restart the monitor vdev (which reboots qca6750).
# Idempotent, anchored. Usage: ./apply-setmonch-noop.sh [QCACLD_DIR]
set -euo pipefail
Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
F="$Q/core/hdd/src/wlan_hdd_cfg80211.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }
echo ">> target: $F"

python3 - "$F" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
orig=s
def ins(anchor,new,mark,what):
    global s
    if mark in s:
        print("-- %s already present"%what); return
    n=s.count(anchor)
    if n!=1: sys.exit("ERR: anchor for %s not unique (%d matches)"%(what,n))
    s=s.replace(anchor,new,1); print(">> %s inserted"%what)

# 1) file-scope cache of the current monitor channel
stat = ('#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
        '/* qca6750: remember the monitor channel actually in effect so a\n'
        ' * redundant same-channel set_mon_ch can be skipped (a real channel-change\n'
        ' * restarts the monitor vdev and reboots the SoC). */\n'
        'static bool g_mon_ch_valid;\n'
        'static qdf_freq_t g_mon_cur_freq;\n'
        'static enum phy_ch_width g_mon_cur_width;\n'
        '#endif\n\n')
ins('static int __wlan_hdd_cfg80211_set_mon_ch(struct wiphy *wiphy,\n',
    stat+'static int __wlan_hdd_cfg80211_set_mon_ch(struct wiphy *wiphy,\n',
    'g_mon_cur_freq','cache-vars')

# 2) early no-op skip, right before mon_ctx is fetched (ch_width already computed)
skip = ('#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
        '\t/* qca6750: same channel + BW already in effect -> do nothing.\n'
        '\t * A redundant channel-change restarts the monitor vdev and reboots\n'
        '\t * the SoC (e.g. airodump/aireplay re-asserting the current channel). */\n'
        '\tif (g_mon_ch_valid &&\n'
        '\t    g_mon_cur_freq == chandef->chan->center_freq &&\n'
        '\t    g_mon_cur_width == ch_width) {\n'
        '\t\tnetif_carrier_on(adapter->dev);\n'
        '\t\tnetif_tx_wake_all_queues(adapter->dev);\n'
        '\t\thdd_debug("mon ch unchanged (freq=%d) -> skip vdev restart",\n'
        '\t\t\t  chandef->chan->center_freq);\n'
        '\t\treturn 0;\n'
        '\t}\n'
        '#endif\n\n')
ins('\tmon_ctx = WLAN_HDD_GET_MONITOR_CTX_PTR(adapter->deflink);\n',
    skip+'\tmon_ctx = WLAN_HDD_GET_MONITOR_CTX_PTR(adapter->deflink);\n',
    'skip vdev restart','noop-skip')

# 3) record current channel on the timeout+carrier path (vdev did take the change)
rec1 = ('\t\tg_mon_ch_valid = true; /* qca6750 rec-to */\n'
        '\t\tg_mon_cur_freq = chandef->chan->center_freq;\n'
        '\t\tg_mon_cur_width = ch_width;\n')
ins('\t\tnetif_carrier_on(adapter->dev);\n\t\tnetif_tx_wake_all_queues(adapter->dev);\n\t\treturn 0;\n',
    rec1+'\t\tnetif_carrier_on(adapter->dev);\n\t\tnetif_tx_wake_all_queues(adapter->dev);\n\t\treturn 0;\n',
    '/* qca6750 rec-to */','rec-timeout')

# 4) record current channel on the success path
rec2 = ('\tg_mon_ch_valid = true; /* qca6750 rec-ok */\n'
        '\tg_mon_cur_freq = chandef->chan->center_freq;\n'
        '\tg_mon_cur_width = ch_width;\n')
ins('\tnetif_carrier_on(adapter->dev);\n\tnetif_tx_wake_all_queues(adapter->dev);\n#endif\n\thdd_exit();',
    rec2+'\tnetif_carrier_on(adapter->dev);\n\tnetif_tx_wake_all_queues(adapter->dev);\n#endif\n\thdd_exit();',
    '/* qca6750 rec-ok */','rec-success')

if s!=orig:
    open(p,'w',encoding='utf-8',errors='surrogateescape').write(s); print(">> written")
else:
    print(">> no change (already patched)")
PY
echo ">> DONE. Rebuild qca_cld3_qca6750.ko."
