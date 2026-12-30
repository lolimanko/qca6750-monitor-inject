#!/usr/bin/env bash
# apply-inject-moninit-97c.sh — initialize frame injection on EVERY monitor-open,
# so injection works when monitor mode is entered via the runtime con_mode switch
# (echo 4 > .../parameters/con_mode), not only via a fresh `insmod con_mode=4`.
#
# WHY (confirmed on device):
#   __hdd_mon_open() only calls hdd_init_frame_injection() inside the inner
#   `if ((!SME_SESSION_OPENED) || sta_mon_concurrency)` block. A fresh
#   `insmod con_mode=4` opens the SME session lazily on `ip link set wlan0 up`,
#   so that block runs and injection inits. But the runtime con_mode handler
#   (hdd_set_con_mode_cb) pre-opens the SME session during the mode switch, so
#   by the time `ip link up` reaches __hdd_mon_open the session is already open,
#   the inner block is skipped, hdd_init_frame_injection() never runs, and
#   g_inj_test_adapter stays NULL -> inj_fire returns -ENODEV, netdev-TX
#   injection has no injection_ctx.
#
# FIX: after the inner block, call hdd_init_frame_injection(adapter) idempotently
#   (guarded by `if (!adapter->injection_ctx)`) so injection is initialized on
#   every monitor-open regardless of how monitor mode was entered.
#
# This is the piece that makes zygote-free mon<->STA (via con_mode) also support
# injection. See MONITOR-NOZYGOTE.md.
#
# Idempotent. Run on the SAME tree build-qca6750-monitor.sh compiles.
# Usage: apply-inject-moninit-97c.sh <.../qcom/opensource/wlan/qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-moninit-97c.sh <qcacld-3.0 dir>}"
MAIN="$Q/core/hdd/src/wlan_hdd_main.c"
[ -f "$MAIN" ] || { echo "ERR: $MAIN not found"; exit 1; }

python3 - "$MAIN" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8', errors='surrogateescape').read()

if 'inject-port moninit' in s:
    print("moninit: already applied (ok)"); sys.exit(0)

# Anchor: the existing in-inner-if injection init inside __hdd_mon_open, ending
# at the inner-if closing brace. Tolerant of tab counts.
pat = re.compile(
    r'(\thdd_err\("hdd_start_adapters\(\) successful !"\);\n'
    r'#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n'
    r'\t+hdd_init_frame_injection\(adapter\);\n'
    r'#endif\n'
    r'(\t+)\})'
)
m = pat.search(s)
if not m:
    sys.exit("ERR: __hdd_mon_open injection anchor not found — base inject patch missing?")

indent = m.group(2)  # indentation of the inner-if closing brace (2 tabs)
add = (
    "\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n"
    f"{indent}/* inject-port moninit: ensure injection inits on every monitor-open "
    "(con_mode-handler path pre-opens the SME session and skips the block above) */\n"
    f"{indent}if (!adapter->injection_ctx)\n"
    f"{indent}\thdd_init_frame_injection(adapter);\n"
    "#endif"
)
s = s[:m.end()] + add + s[m.end():]
open(p, 'w', encoding='utf-8', errors='surrogateescape').write(s)
print("moninit: patched __hdd_mon_open (idempotent injection init)")
PY
echo "OK: $MAIN"
