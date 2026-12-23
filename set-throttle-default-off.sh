#!/usr/bin/env bash
# set-throttle-default-off.sh — bake the injection rate limiter OFF by default
# (inj_pace_ms=0, inj_rate_pps=0) so a fresh module load runs full-speed with no
# throttling. The module params still exist and can be raised live if ever needed.
# Idempotent. Usage: ./set-throttle-default-off.sh [QCACLD_DIR]
set -euo pipefail
Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
F="$Q/core/hdd/src/wlan_hdd_frame_inject.c"
[ -f "$F" ] || { echo "ERR: $F not found"; exit 1; }
echo ">> target: $F"

python3 - "$F" <<'PY'
import sys, re
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
orig=s

def setdef(name, newval):
    global s
    # match:  static int <name> = <num>;   (any spacing)
    pat = re.compile(r'(static int\s+'+re.escape(name)+r'\s*=\s*)\d+\s*;')
    m = pat.search(s)
    if not m:
        sys.exit("ERR: default line for %s not found"%name)
    s = pat.sub(lambda mm: mm.group(1)+str(newval)+';', s, count=1)

setdef('inj_rate_pps', 0)   # 0 = token bucket disabled (admit all)
setdef('inj_pace_ms', 0)    # 0 = no worker inter-frame sleep (full speed)
# inj_burst left as-is (irrelevant while rate_pps=0)

if s!=orig:
    open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
    print(">> defaults set: inj_rate_pps=0, inj_pace_ms=0 (throttle off)")
else:
    print("-- already off (no change)")

# show the resulting lines
for ln in s.splitlines():
    if re.search(r'static int inj_(rate_pps|burst|pace_ms)\s*=', ln):
        print("   "+ln.strip())
PY
echo ">> DONE. Rebuild qca_cld3_qca6750.ko."
