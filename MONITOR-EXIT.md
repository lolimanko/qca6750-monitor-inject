# Entering and exiting monitor mode cleanly (qca6750 internal Wi-Fi)

> **Why the exit needs a framework restart:** see
> [WIFICOND-CHANNEL-CACHE.md](WIFICOND-CHANNEL-CACHE.md). Short version: on this
> ROM wificond runs inside `system_server` and caches an empty channel list it
> reads mid-switch, then never re-reads it — so the monitor→STA exit can only be
> fixed by restarting `system_server`. The driver is healthy throughout
> (`iw dev wlan0 scan` works); `country 00` and `reg component is NULL` are red
> herrings. A driver-side `NL80211_CMD_REG_CHANGE` fix was tried and does **not**
> work (wificond ignores it); a full driver reload is impossible (SoC remove
> reboots the chip).

This driver runs the internal **qca6750** (POCO F6 / Redmi Turbo 3, SM8635) in
`con_mode=4` (global monitor) with packet injection, so `wifite`/`aireplay`
work on the built-in chip. This document is about getting **in and out of
monitor mode without rebooting** — and, now, getting **password-less
auto-join** back on exit.

## TL;DR

```
mon        # enter monitor + injection  (wifite works)
mon-off    # return to normal STA Wi-Fi, NO full reboot, NO password
```

`mon-off` now restores the saved network **by auto-join, with no password in
the script**. It does three driver/HAL fixes plus one framework restart. The
kernel, the driver and all monitor state stay up; only the Android UI restarts
(~40 s). No `rmmod`, no device reboot.

> Requires the driver built with the **reg-reapply** patch: apply
> `apply-reg-reapply.sh` to the qcacld source before building (like the other
> `apply-*.sh` overlays, then run `build-qca6750-monitor.sh`). Without it,
> step 1 below is missing and 6 GHz-capable scans fail.

## Why you must NOT rmmod from monitor

`rmmod qca_cld3_qca6750` **while in `con_mode=4`** tears the monitor vdev down
in a way the WCN subsystem can't finish, and the SoC hard-resets (full reboot)
~2 s after `Driver De-initialized`. Observed every time; `pstore`/ramdump stay
empty (watchdog-style reset).

The safe way out of monitor is a **mode switch, not an unload**:

```
echo 0 > /sys/module/qca_cld3_qca6750/parameters/con_mode
```

`__hdd_driver_mode_change()` does an *idle* (warm) restart and re-opens STA
adapters — no subsystem power-down, no reboot. If you ever must `rmmod` (to swap
the .ko), switch to `con_mode=0` **first** and rmmod from STA; that is safe.

## The exit, and why each step is needed

The warm `con_mode` switch leaves the STA stack alive but **desynced from
userspace in three independent places**. Each had to be fixed; dropping any one
leaves Wi-Fi dead.

### 1. Regulatory / 6 GHz — fixed in the driver

After the warm restart the pdev regulatory is reset to the world domain
(`country 00`, **no 6 GHz**). `iw reg get` (global) is meaningless here — qcacld
is **self-managed**, so check `iw phy phy0 reg get`: post-switch it shows no
6 GHz band. wificond always issues a **6 GHz-colocated** scan
(`SCAN_FLAGS=0x4408` + 6 GHz freqs); with 6 GHz missing the driver rejects it
and the scan returns nothing — so the framework never sees the network.

Fix (driver, `apply-reg-reapply.sh`): in the `hdd_driver_mode_change()` wrapper,
**after** the transition completes (pdev is `Created`), re-apply the country:

```c
ucfg_reg_set_country(hdd_ctx->pdev, mon_exit_cc);   /* mon_exit_cc default "TW" */
```

`hdd_reg_set_country()` can't be used — it short-circuits when the requested CC
equals the cached `hdd_ctx->reg.alpha2` (which still says the boot country), so
it no-ops even though the live reg is `00`. Call `ucfg_reg_set_country()`
directly. Override the country at runtime with
`echo XX > /sys/module/qca_cld3_qca6750/parameters/mon_exit_cc`.
Verify: after `mon-off`, `iw phy phy0 reg get` shows `country TW` with the
`5945-6425` (6 GHz) band back.

### 2. HAL driver-state node `/dev/wlan` — fixed in `mon-off`

The vendor Wi-Fi HAL (`android.hardware.wifi-service`) uses
`WIFI_DRIVER_STATE_CTRL_PARAM = /dev/wlan` to decide "is the driver loaded?" and
writes it to load/unload. The node exists at boot but the warm restart does
**not** recreate it, so `IWifi.start()` fails:

```
Failed to access driver state control param ... No such file or directory
Failed to load WiFi driver -> code 9 (ERROR_NOT_STARTED)
HalDevMgr: createIface: no chip info found
```

Fix (`mon-off`): recreate it **world-writable** — the HAL runs as
`hal_wifi_default`, not root, and a 644 node gives `Permission denied` ->
`no chip info`:

```sh
echo 1 > /dev/wlan
chmod 666 /dev/wlan
```

With this, the HAL starts and reaches `Configured chip in mode 3`.

### 3. system_server's nl80211 state — needs a framework restart

Even after 1 and 2, wificond (embedded in **system_server** on this ROM — there
is no separate `wificond` process) can't enumerate the interface:

```
Nl80211Utils: Failed to get response for NL80211_CMD_GET_INTERFACE
WifiNative: Failed to setup iface in nl80211=wlan0
WifiClientModeManager: Failed to create ClientInterface. Sit in Idle
```

`iw dev` dumps `wlan0` fine the entire time, and `ifindex` (pinned to 23),
`wdev` (0x2) and `wiphy` (0) are all **stable** across the switch — so it is not
ifindex/wdev/wiphy, and `/proc/net/netlink` shows **no** buffer overflow
(Drops +1, not a flood). It is system_server's own long-lived wifi/nl80211
state that goes stale; only restarting that process clears it:

```sh
stop ; sleep 3 ; start      # adbd survives, so a root script keeps running through it
```

**This step is fundamental, not laziness.** Proven by elimination: a *clean*
full driver reload — `rmmod` our qca + `insmod` our qca `con_mode=0` on our
(unchanged) cfg80211, i.e. a real `wiphy` del+new hotplug, no panic, ABI-coherent
— **still** leaves system_server stuck (enabled, scans stale, not connected).
So no driver-side mechanism (warm switch *or* clean reload) re-syncs it; the
bottleneck is system_server, and a framework restart is the lightest reset
available on this ROM. Module **swap** to the stock driver can't help either:
our qca is built against our cfg80211 and mixing it with the stock cfg80211
panics in `wiphy_new` (ABI mismatch).

### 4. Re-ensure + enable

The monitor session often leaves Wi-Fi disabled in settings, so after the
framework is back up, re-create the node and force Wi-Fi on:

```sh
echo 1 > /dev/wlan ; chmod 666 /dev/wlan
cmd wifi set-wifi-enabled enabled     # `svc wifi enable` is a no-op here
```

## mon-off (full, password-less)

See the `mon-off` script in this repo. Shape:

```sh
echo 0 > /sys/module/qca_cld3_qca6750/parameters/con_mode   # 1) leave monitor (driver re-applies reg)
sleep 8
echo 1 > /dev/wlan ; chmod 666 /dev/wlan                    # 2) HAL driver-state node (world-writable)
stop ; sleep 3 ; start                                      # 3) rebuild system_server nl80211/wifi state
sleep 45
echo 1 > /dev/wlan ; chmod 666 /dev/wlan                    # 4) re-ensure + force Wi-Fi on
cmd wifi set-wifi-enabled enabled
```

No SSID/password anywhere — the saved network auto-joins.

## Cost & scope

- **~40 s** of UI restart (framework comes back and auto-reconnects). Kernel,
  driver, firmware and any in-flight monitor/injection state are **not**
  touched — this is not a device reboot.
- If you prefer no UI restart at all, there is no lighter path on this ROM (see
  step 3's proof). A fully reboot-free *and* restart-free exit would require a
  qca built against the **stock cfg80211 ABI** so monitor could swap to the
  stock STA driver cleanly — and even that wouldn't avoid the system_server
  restart, since step 3 showed a clean reload doesn't re-sync it. Not worth it.

## Handy commands

```
# confirm monitor really came up (mon's own check can race):
iw dev | grep -E "Interface|type"; cat /sys/module/qca_cld3_qca6750/parameters/con_mode

# confirm 6 GHz reg came back after mon-off (self-managed -> use per-phy):
iw phy phy0 reg get | head

# if Wi-Fi gets stuck "disabled" after lots of toggling, the self-recovery
# counter is exhausted — reboot once to clear it (time-windowed, ~1 h).
```
