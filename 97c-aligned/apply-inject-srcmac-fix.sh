#!/usr/bin/env bash
# apply-inject-srcmac-fix.sh — make inj_src writable.
#
# v1 (apply-inject-srcmac-diag.sh) declared inj_src via module_param_string,
# which this kernel exposes as a READ-ONLY sysfs node (0444) despite perm 0644,
# so `echo <mac> > .../inj_src` fails and inj_src stays at its default. This
# swaps it for a module_param_cb with explicit .set/.get callbacks — the same
# mechanism inj_fire uses, which is confirmed writable at 0644.
#
# Run AFTER apply-inject-srcmac-diag.sh. Idempotent.
# Usage: apply-inject-srcmac-fix.sh <.../qcom/opensource/wlan/qcacld-3.0>
set -euo pipefail
Q="${1:?usage: apply-inject-srcmac-fix.sh <qcacld-3.0 dir>}"
HDD="$Q/core/hdd/src/wlan_hdd_frame_inject.c"
[ -f "$HDD" ] || { echo "ERR: $HDD not found"; exit 1; }

python3 - "$HDD" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()

if 'inj_src_ops' in s:
    print("HDD: inj_src already module_param_cb (ok)"); sys.exit(0)

old='module_param_string(inj_src, g_inj_src_str, sizeof(g_inj_src_str), 0644);'
if s.count(old)!=1:
    sys.exit("ERR: module_param_string(inj_src ...) anchor not found/unique (%d) — "
             "did apply-inject-srcmac-diag.sh run first?"%s.count(old))

new=("/* module_param_cb (writable at 0644, unlike module_param_string here) */\n"
     "static int inj_src_set(const char *val, const struct kernel_param *kp)\n"
     "{\n"
     "\tsize_t n;\n"
     "\tif (!val)\n"
     "\t\treturn -EINVAL;\n"
     "\tn = strlen(val);\n"
     "\twhile (n && (val[n-1] == '\\n' || val[n-1] == '\\r' || val[n-1] == ' '))\n"
     "\t\tn--;\n"
     "\tif (n >= sizeof(g_inj_src_str))\n"
     "\t\tn = sizeof(g_inj_src_str) - 1;\n"
     "\tmemcpy(g_inj_src_str, val, n);\n"
     "\tg_inj_src_str[n] = '\\0';\n"
     "\treturn 0;\n"
     "}\n"
     "static int inj_src_get(char *buffer, const struct kernel_param *kp)\n"
     "{\n"
     "\treturn scnprintf(buffer, PAGE_SIZE, \"%s\\n\", g_inj_src_str);\n"
     "}\n"
     "static const struct kernel_param_ops inj_src_ops = {\n"
     "\t.set = inj_src_set,\n"
     "\t.get = inj_src_get,\n"
     "};\n"
     "module_param_cb(inj_src, &inj_src_ops, NULL, 0644);")
s=s.replace(old,new,1)
open(p,'w',encoding='utf-8',errors='surrogateescape').write(s)
print("HDD: inj_src switched to module_param_cb (writable)")
PY
echo "done."
