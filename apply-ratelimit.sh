#!/usr/bin/env bash
# apply-ratelimit.sh — add token-bucket + worker pacing to the inject path.
# Idempotent, anchored inserts. Does NOT touch your deauth BSSID or anything else.
# Usage:  ./apply-ratelimit.sh [QCACLD_DIR]
#   default QCACLD_DIR = ~/qcacld3-cliffs-inject/wlan/qcacld-3.0
set -euo pipefail
Q="${1:-$HOME/qcacld3-cliffs-inject/wlan/qcacld-3.0}"
FI="$Q/core/hdd/src/wlan_hdd_frame_inject.c"
[ -f "$FI" ] || { echo "ERR: $FI not found"; exit 1; }
echo ">> target: $FI"

python3 - "$FI" <<'PY'
import sys
p=sys.argv[1]
s=open(p,encoding='utf-8',errors='surrogateescape').read()
orig=s
def ins(anchor,new,mark,what):
    """Insert `new` in place of `anchor` (new must contain anchor), unless
    `mark` (a string unique to this insert) is already present."""
    global s
    if mark in s:
        print("-- %s already present"%what); return
    n=s.count(anchor)
    if n!=1: sys.exit("ERR: anchor for %s not unique (%d matches)"%(what,n))
    s=s.replace(anchor,new,1); print(">> %s inserted"%what)

# 0) include jiffies
ins('#include <linux/fs.h>\n',
    '#include <linux/fs.h>\n#include <linux/jiffies.h>\n',
    '<linux/jiffies.h>','incl')

# 1) token-bucket helper + module params
helper = r'''/* ---- injection rate limiter (token bucket) ---------------------------------
 * Caps the sustained frame rate handed to firmware. aireplay/wifite flood the
 * monitor netdev; the qca6750 FW crashes above a few mgmt-TX/sec. The bucket
 * drops excess at enqueue; the worker paces each send. All tunable live:
 *   /sys/module/qca_cld3_qca6750/parameters/inj_rate_pps   tokens added /sec (0=off)
 *   /sys/module/qca_cld3_qca6750/parameters/inj_burst      bucket capacity
 *   /sys/module/qca_cld3_qca6750/parameters/inj_pace_ms    worker inter-frame ms
 */
static int inj_rate_pps = 8;
static int inj_burst    = 4;
static int inj_pace_ms  = 120;
module_param(inj_rate_pps, int, 0644);
module_param(inj_burst, int, 0644);
module_param(inj_pace_ms, int, 0644);

static qdf_spinlock_t inj_rl_lock;
static bool inj_rl_inited;
static int inj_rl_tokens;
static unsigned long inj_rl_last;

static void inj_rl_init(void)
{
	if (inj_rl_inited)
		return;
	qdf_spinlock_create(&inj_rl_lock);
	inj_rl_tokens = (inj_burst > 0) ? inj_burst : 1;
	inj_rl_last = jiffies;
	inj_rl_inited = true;
}

/* true -> a token was consumed (admit frame); false -> drop. */
static bool inj_rl_consume(void)
{
	unsigned long now, elapsed_ms;
	int add, cap;
	bool ok = false;

	if (inj_rate_pps <= 0)	/* limiter disabled */
		return true;
	if (!inj_rl_inited)
		inj_rl_init();

	cap = (inj_burst > 0) ? inj_burst : 1;
	qdf_spin_lock_bh(&inj_rl_lock);
	now = jiffies;
	elapsed_ms = jiffies_to_msecs(now - inj_rl_last);
	add = (int)((elapsed_ms * (unsigned long)inj_rate_pps) / 1000UL);
	if (add > 0) {
		inj_rl_tokens += add;
		if (inj_rl_tokens > cap)
			inj_rl_tokens = cap;
		inj_rl_last += msecs_to_jiffies(((unsigned long)add * 1000UL) /
						(unsigned long)inj_rate_pps);
	}
	if (inj_rl_tokens > 0) {
		inj_rl_tokens--;
		ok = true;
	}
	qdf_spin_unlock_bh(&inj_rl_lock);
	return ok;
}

'''
ins('/* ---- direct inject trigger (process context, bypasses netdev TX) ---- */\n',
    helper+'/* ---- direct inject trigger (process context, bypasses netdev TX) ---- */\n',
    'inj_rl_consume(void)','helper')

# 2) init the bucket at injection setup
ins('\tg_inj_test_adapter = adapter;\n',
    '\tg_inj_test_adapter = adapter;\n\tinj_rl_init();\n',
    '\tg_inj_test_adapter = adapter;\n\tinj_rl_init();','init')

# 3) worker pacing
ins('\t\tqdf_mem_free(req);\n\t}\n\n\thdd_inject_debug("Injection queue processing completed");',
    '\t\tqdf_mem_free(req);\n\n'
    '\t\t/* pace firmware TX: sustained-rate crash guard */\n'
    '\t\tif (inj_pace_ms > 0)\n'
    '\t\t\tqdf_sleep(inj_pace_ms);\n'
    '\t}\n\n\thdd_inject_debug("Injection queue processing completed");',
    'sustained-rate crash guard','pace')

# 4) token gate on monitor-netdev inject path
ins('\treq = qdf_mem_malloc_atomic(sizeof(*req));\n\tif (!req)\n\t\tgoto drop;\n',
    '\t/* rate-limit monitor-netdev injection (aireplay/wifite flood guard) */\n'
    '\tif (!inj_rl_consume())\n\t\tgoto drop;\n\n'
    '\treq = qdf_mem_malloc_atomic(sizeof(*req));\n\tif (!req)\n\t\tgoto drop;\n',
    'rate-limit monitor-netdev injection','gate')

if s!=orig:
    open(p,'w',encoding='utf-8',errors='surrogateescape').write(s); print(">> written")
else:
    print(">> no change (already patched)")
PY
echo ">> DONE. Rebuild qca_cld3_qca6750.ko with your usual monitor build line."
