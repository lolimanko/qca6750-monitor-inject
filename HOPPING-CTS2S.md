# In-driver channel hopping (hcxdumptool) without the cts2s reboot

`wifite`/`aireplay` on a **fixed** channel work once `apply-mon-xmit.sh` is in
(see README). The remaining wall was **`hcxdumptool` hopping the monitor
channel in-driver**:

```
hcxdumptool -i wlan0 -c 1a,2a,3a,4a,5a,6a,7a,8a,9a,10a,11a
```

Single channel (`-c 1a`) is rock solid. The moment it **hops**, the SoC
reboots with a firmware assert:

```
qcom_q6v5_pas 9bb00000.remoteproc-wpss: fatal error received:
  cmnos_assert.c:400: Asserted in virtual_channel.c:wlan_virtual_chan_send_cts2s:1054
```

> Aside: `hcxdumptool 6.3.x -c N` needs a **band letter** — `-c 6a` (2.4 GHz),
> `-c 36b` (5 GHz). A bare `-c 6` sends `SET_WIPHY WIPHY_FREQ=0` and the kernel
> returns `-EINVAL` ("failed to arm"). That is a usage bug, not a driver bug.

## Root cause (what actually asserts)

The crash is **not** the monitor vdev changing channel, and **not** any MCC with
`p2p0`/`wifi-aware0`. It is the **injection helper STA vdev being torn down**
while the radio still holds a channel context.

How injection works here: the FW `_wlan_send_mgmt_to_host` path **rejects a
MONITOR-type vdev** (routes it to a beacon path → DISCARD), so injection TX goes
through a hidden **STA helper vdev** (`g_inj_tx_vdev`), created lazily
co-channel with the monitor (`VDEV_CREATE(STA) → VDEV_START → self-PEER`, no
`VDEV_UP`). The per-frame `mgmt_params.chanfreq` carries the real TX channel.

The old `ensure_tx_vdev` logic **destroyed and recreated** that helper whenever
the monitor channel changed. On this single-channel `qca6750` firmware,
`VDEV_STOP`/`VDEV_DELETE` of a second *started* vdev makes the FW recompute its
virtual channel and emit a protective **CTS2S** — which is invalid for the
passive monitor context → assert at `virtual_channel.c:1054`.

Evidence that pinned it:

- First hop of a session (no helper created yet) → monitor channel switch runs
  clean, **no crash**.
- Crash always lands ~250 ms after a `drop helper`/recreate, i.e. at the
  helper's `VDEV_DELETE`.
- Dropping the helper *before* the switch still crashed. Deinit-ing the monitor
  PE session *first*, then dropping the helper, **still** crashed — because the
  DP-monitor keeps the pdev's FW channel context alive regardless of the host
  PE/LIM session, so the FW still sees two contexts when the helper goes.
- Single channel never tears the helper down → always stable.

## The fix

**Never tear the helper down on a channel change.** It is only a shell so the FW
accepts mgmt TX; the actual TX channel rides per-frame in `mgmt_params.chanfreq`,
and there is one physical radio that the monitor retune already tunes to the
current channel — so a **fixed-channel helper injects fine on every hopped
channel** (verified: `hcxpcapngtool` shows PMKIDs/EAPOL pairs captured from APs
on ch 1/4/5/6/11 in one hopping run).

Two independent problems were separated and fixed:

1. **Monitor channel switch itself** — `sme_send_channel_change_req` on an
   *up* monitor vdev becomes a CSA-style restart, which also emits CTS2S. Fixed
   by doing the hop as a fresh **START** instead of an in-place restart: on a
   retune, `sme_delete_pe_session(MON_DEINIT)` → wait stop → `sme_create_pe_session(MON_INIT)`
   → the following `sme_send_channel_change_req` runs as a START (like boot).
   The first set after load (no prior channel) stays a plain start.
2. **Helper teardown** — removed entirely. `ensure_tx_vdev` now returns success
   if the helper already exists; it is created once and pinned.

## Patch chain (apply in this order, on top of `apply-inject.sh` + `apply-mon-xmit.sh`)

Each is idempotent and anchored, like the other overlays. Run from the qcacld
source root, then `build-qca6750-monitor.sh`.

| # | Script | What it does | Role |
|---|---|---|---|
| 1 | `apply-inject-chanlock.sh` | Adds an atomic gate `g_inj_chan_op` + `wma_inj_chan_op_acquire/release`, wraps `wma_injection_ensure_tx_vdev` so the helper op and the monitor switch never overlap. | supporting |
| 2 | `apply-inject-drop-before-switch.sh` | (investigative) drops the helper before the switch. Superseded by #5 — kept because #4/#5 anchor on it. | diagnostic |
| 3 | `apply-inject-retune-start.sh` | Hop = PE deinit → create → **START**, not CSA restart. Fixes the monitor vdev's own CTS2S. | **fix (switch)** |
| 4 | `apply-inject-teardown-order.sh` | (investigative) reorders to stop monitor before dropping helper. Proved teardown-while-another-context-exists is the trigger. | diagnostic |
| 5 | `apply-inject-pin-helper.sh` | **The fix:** `ensure_tx_vdev` never destroys/recreates the helper; `set_mon_ch` never drops it. TX channel via per-frame `mgmt_params.chanfreq`. | **fix (helper)** |

Steps 2 and 4 are dead-ends left in only so the #3/#5 anchors match a clean
reproduction of the exact tree these were developed on; after #5 the helper is
never torn down, so their effect is inert. A future consolidation could fold
1+3+5 into one overlay.

## Verify

```
# hop across channels and capture
hcxdumptool -i wlan0 -c 1a,2a,3a,4a,5a,6a,7a,8a,9a,10a,11a -w /sdcard/hop.pcapng
# ... let it run near APs on several channels, Ctrl-C ...
hcxpcapngtool -o out.22000 /sdcard/hop.pcapng    # BSSIDs across multiple channels == hopping inject works
```

Expected: no reboot; `START-style retune (freq ...)` once per hop in dmesg;
`helper vdev created` exactly **once** for the whole session.
