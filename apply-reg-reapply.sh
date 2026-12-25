#!/usr/bin/env bash
# apply-reg-reapply.sh
# mon-exit reg fix: after con_mode warm-restart back to MISSION, the pdev
# regulatory is left reset to world (country 00, no 6GHz), so wificond's
# 6GHz-aware scan is rejected (ENOENT) and framework autojoin never fires.
# This patch re-applies the country (default TW, override via module param
# mon_exit_cc) in the post-transition wrapper hook, where the pdev is already
# Created, to rebuild the channel list including 6GHz.
#
# Run from the qcacld-3.0 source root:
#   cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
#   bash /path/to/apply-reg-reapply.sh
set -euo pipefail

F="core/hdd/src/wlan_hdd_main.c"
[ -f "$F" ] || { echo "ERR: run from qcacld-3.0 root (missing $F)"; exit 1; }

cp -n "$F" "$F.bak-regreapply" 2>/dev/null || true

python3 - "$F" <<'PY'
import sys
f = sys.argv[1]
s = open(f, encoding="utf-8", errors="surrogateescape").read()

# --- guard: don't double-apply ---
if "mon-exit: reg reapply" in s:
    print("already patched (reg reapply present) — nothing to do")
    sys.exit(0)

# === 1) module param, inserted just before the wrapper function ===========
anchor1 = (
    "static int hdd_driver_mode_change(enum QDF_GLOBAL_MODE mode)\n"
    "{\n"
    "\tstruct osif_driver_sync *driver_sync;\n"
)
assert s.count(anchor1) == 1, f"anchor1 count={s.count(anchor1)} (expected 1)"
param = (
    "static char *mon_exit_cc = \"TW\";\n"
    "module_param(mon_exit_cc, charp, 0644);\n"
    "MODULE_PARM_DESC(mon_exit_cc,\n"
    "\t\t \"mon-exit: country re-applied on con_mode->0 to restore 6GHz reg\");\n"
    "\n"
)
s = s.replace(anchor1, param + anchor1, 1)

# === 2) reg re-apply, inside the MISSION post-trans block =================
anchor2 = (
    "\t\t\thdd_err(\"mon-exit: post-trans dev UP ret=%d flags=0x%x\",\n"
    "\t\t\t\tup_err, mx_sta->dev->flags);\n"
    "\t\t}\n"
    "\t}\n"
    "\n"
    "exit:\n"
)
assert s.count(anchor2) == 1, f"anchor2 count={s.count(anchor2)} (expected 1)"
regblock = (
    "\t\t\thdd_err(\"mon-exit: post-trans dev UP ret=%d flags=0x%x\",\n"
    "\t\t\t\tup_err, mx_sta->dev->flags);\n"
    "\t\t}\n"
    "\n"
    "\t\t{\n"
    "\t\t\tuint8_t mx_cur[3] = {0};\n"
    "\t\t\tQDF_STATUS mx_st;\n"
    "\n"
    "\t\t\tucfg_reg_get_current_country(hdd_ctx->psoc, mx_cur);\n"
    "\t\t\thdd_err(\"mon-exit: reg before cur=[%c%c] want=[%s]\",\n"
    "\t\t\t\tmx_cur[0] ? mx_cur[0] : '?',\n"
    "\t\t\t\tmx_cur[1] ? mx_cur[1] : '?', mon_exit_cc);\n"
    "\t\t\tmx_st = ucfg_reg_set_country(hdd_ctx->pdev,\n"
    "\t\t\t\t\t\t     (uint8_t *)mon_exit_cc);\n"
    "\t\t\thdd_err(\"mon-exit: reg reapply set_country(%s) st=%d\",\n"
    "\t\t\t\tmon_exit_cc, (int)mx_st);\n"
    "\t\t}\n"
    "\t}\n"
    "\n"
    "exit:\n"
)
s = s.replace(anchor2, regblock, 1)

open(f, "w", encoding="utf-8", errors="surrogateescape").write(s)
print("patched OK:", f)
PY

echo "---- verify inserted ----"
grep -n "mon_exit_cc\|mon-exit: reg reapply" "$F" | head
