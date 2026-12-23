#!/usr/bin/env bash
# apply-client-mode-monitor.sh — kimocoder Fix A: add QDF_MONITOR_MODE to
# hdd_is_client_mode() so iw monitor-mode switching isn't rejected.
# Idempotent. Auto-locates the function across the usual files.
# Usage: ./apply-client-mode-monitor.sh [QCACLD_DIR]
set -euo pipefail
Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
[ -d "$Q/core/hdd/src" ] || { echo "ERR: $Q not qcacld-3.0"; exit 1; }

python3 - "$Q" <<'PY'
import sys, re, os
Q=sys.argv[1]
cands=["core/hdd/src/wlan_hdd_main.c",
       "core/hdd/src/wlan_hdd_cfg80211.c",
       "core/hdd/src/wlan_hdd_assoc.c",
       "core/hdd/inc/wlan_hdd_main.h"]

def find_body(s):
    """Return (start_idx_of_body_open_brace, end_idx_after_close) for the
    hdd_is_client_mode DEFINITION (has a body), or None."""
    for m in re.finditer(r'hdd_is_client_mode\s*\([^;{]*\)\s*\{', s):
        # brace-match from the opening '{'
        i=s.index('{', m.start())
        depth=0
        for j in range(i,len(s)):
            if s[j]=='{': depth+=1
            elif s[j]=='}':
                depth-=1
                if depth==0:
                    return (i, j+1)
    return None

done=False
for rel in cands:
    p=os.path.join(Q,rel)
    if not os.path.isfile(p): continue
    s=open(p,encoding='utf-8',errors='surrogateescape').read()
    span=find_body(s)
    if not span: continue
    i,j=span
    body=s[i:j]
    if 'QDF_MONITOR_MODE' in body:
        print("-- %s: QDF_MONITOR_MODE already in hdd_is_client_mode"%rel); done=True; break
    if 'return true;' not in body:
        print("!! %s: found function but no 'return true;' — paste it to me"%rel); continue
    # case indentation from an existing case line in the body
    cm=re.search(r'\n([ \t]*)case QDF_\w+', body)
    ci=cm.group(1) if cm else '\t'
    new_body=re.sub(r'(\n[ \t]*return true;)',
                    '\n'+ci+'case QDF_MONITOR_MODE:'+r'\1',
                    body, count=1)
    s=s[:i]+new_body+s[j:]
    open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
    print(">> %s: inserted 'case QDF_MONITOR_MODE:' into hdd_is_client_mode"%rel)
    done=True; break

if not done:
    sys.exit("ERR: hdd_is_client_mode definition not found — paste the function and I'll target it")
PY
echo ">> DONE. Rebuild qca_cld3_qca6750.ko."
