# Zygote-free monitor ↔ STA switching (runtime con_mode)

This documents how to switch the internal qca6750 between monitor+injection and
normal STA **without `rmmod` and without restarting `zygote`/`system_server`**,
and the investigation that got there.

## TL;DR

1. **Once per boot**, load the custom driver in STA mode replacing stock
   (`wifi-custom-load.sh`): full stack swap (cfg80211 + mac80211 + qca) plus a
   single `setprop ctl.restart zygote`. This is the *only* zygote restart.
2. **Enter monitor** (`mon-conmode.sh [ch]`): `echo 4 > …/parameters/con_mode`,
   then `ip link set wlan0 up`, then set the channel. No rmmod, no zygote.
3. **Return to STA** (`mon-off-conmode.sh`): `echo 0 > …/parameters/con_mode`,
   then re-enable wifi. No rmmod, **no zygote** — reconnects on its own.

The custom `con_mode` param is writable (0644) and its handler
(`con_mode_handler` → `hdd_parse_driver_mode` → `hdd_set_con_mode_cb`) performs
`stop_modules → set conparam → start_modules` **while keeping the cfg80211 wiphy
registered**. Because the wiphy is never torn down, wificond's netlink/wiphy
state stays valid and no `system_server` restart is needed on return to STA.

## Why the old rmmod-based mon-off needed zygote

`wificond` on this ROM is **not a standalone process** — it is compiled into
`system_server` (confirmed: `ps -A | grep wificond` is empty). Its NL80211
socket and per-wiphy state are built once, at process start.

The old `mon`/`mon-off` scripts `rmmod cfg80211`, destroying the wiphy. On the
next STA load a new wiphy appears, but wificond still holds the old binding, so
every scan fails:

```
WificondScannerImpl: Failed to start scan … status: -1
```

The only way to rebuild wificond's netlink/wiphy state is to restart its host
process — i.e. `setprop ctl.restart zygote` (a userspace soft restart; uptime
stays continuous, but the UI relaunches). There is no lighter "restart wificond
alone" because there is no separate wificond to restart.

A decisive check in the broken state: a fresh `iw dev wlan0 scan` (its own new
NL80211 socket) returns APs fine, while wificond's persistent socket fails —
proving the driver/wiphy are healthy and only wificond's stale userspace state
is at fault.

## The fix: don't tear the wiphy down

`qcacld` already supports a runtime mode change that keeps the wiphy:

- `con_mode` is exposed as a writable module param (`-rw-r--r--`, 0644) whose
  `.set` is `con_mode_handler`.
- `con_mode_handler` → `hdd_set_con_mode_cb` runs `hdd_wlan_stop_modules` →
  change conparam → `hdd_wlan_start_modules`. The wiphy
  (`wlan_hdd_cfg80211_register`) is **not** unregistered here — only the
  FW/WMI/vdev layer cycles.

So `echo 4 > con_mode` / `echo 0 > con_mode` switch MONITOR ↔ MISSION with the
same `phy#` alive throughout. wificond's binding stays valid → STA re-associates
with no zygote.

Confirmed round trip (single phy the whole time):

| step              | phy  | con_mode | wlan0 type | wifi            |
|-------------------|------|----------|------------|-----------------|
| baseline STA      | phy1 | 0        | managed    | connected       |
| `echo 4`          | phy1 | 4        | monitor    | (inj params ok) |
| `echo 0`          | phy1 | 0        | managed    |                 |
| enable (NO zygote)| phy1 | 0        | managed    | **connected**   |

## Three gotchas found along the way

1. **`ip link set wlan0 up` is required after `echo 4`.** The con_mode handler
   leaves wlan0 DOWN; setting a channel on a DOWN monitor iface returns
   `Device or resource busy (-16)`. Bringing the link up runs `__hdd_mon_open`,
   which starts the monitor vdev (`send_vdev_start_cmd_tlv … freq …`) and lets
   the channel set succeed. RX then works (hundreds of frames captured with
   radiotap).

2. **Injection needed a driver patch** (`apply-inject-moninit-97c.sh`). On this
   path `inj_fire` returned `-ENODEV` (rc=1) because `g_inj_test_adapter` was
   NULL: `__hdd_mon_open` only calls `hdd_init_frame_injection()` inside its
   inner `if ((!SME_SESSION_OPENED) || concurrency)` block. A fresh
   `insmod con_mode=4` opens the SME session lazily on `ip link up`, so that
   block runs; but the con_mode handler **pre-opens** the session during the
   switch, so the inner block is skipped and injection never inits. The patch
   calls `hdd_init_frame_injection(adapter)` idempotently right after the inner
   block, so injection initializes on every monitor-open regardless of entry
   path. After it: `Frame injection initialized successfully`, `inj_fire` rc=0,
   `wma_send_injection_frame_to_fw` fires on the set channel.

3. **Stock → custom load needs the full stack swap.** Inserting only
   `qca_cld3_qca6750.ko` against the stock cfg80211 fails probe with -5
   (`icnss2: Driver probe failed: -5`). `wifi-custom-load.sh` rmmods
   qca + mac80211 + cfg80211 and inserts the custom `cfg80211.ko` first. Also
   disable framework wifi before the swap, or `hdd_inform_wifi_on` races the
   load and probe fails. (A custom → custom reload does not need the cfg80211
   swap, which is why mid-session reloads worked but a post-reboot load didn't.)
   The custom `cfg80211.ko` is genuinely required here, not just a reload:
   reloading the STOCK cfg80211 (`/vendor_dlkm/lib/modules/cfg80211.ko`) and
   then inserting the custom qca still probes -5. The custom cfg80211 is a
   different build (1829440 vs stock 1844392 bytes). FW alignment (97C) does not
   change this — cfg80211 is a separate layer from the qca_cld3↔FW host version.

## Build / apply

`apply-inject-moninit-97c.sh` must be applied to the SAME tree
`build-qca6750-monitor.sh` compiles (the kernel-module build tree), then rebuild
and push the resulting `qca_cld3_qca6750.ko`. Only `qca_cld3_qca6750.ko` changes;
`cfg80211.ko` is unchanged.

```
apply-inject-moninit-97c.sh <…/qcom/opensource/wlan/qcacld-3.0>
# rebuild, then: adb push …/qca_cld3_qca6750.ko /data/local/tmp/
```
