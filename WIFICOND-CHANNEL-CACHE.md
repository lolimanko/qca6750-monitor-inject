# Why monitor→STA needs a framework restart: wificond's stale channel cache

This documents the real reason the `mon-off` script has to restart the Android
framework after leaving monitor mode, and why nothing lighter works on this ROM.
Earlier notes guessed at an "nl80211 socket desync"; the actual cause is
wificond caching an empty channel list.

## Symptom

After a `con_mode` monitor→STA switch (no reboot, no module reload):

- Wi-Fi turns **on** (`cmd wifi` shows enabled, `iw dev` shows `wlan0` type
  managed), but it **never associates** — stuck, never connects to the saved AP.
- Every scan fails. logcat shows, on repeat:
  ```
  WificondChannelHelper: Got zero length for all channel lists
  WificondScannerImpl: Failed to start scan ... status: -1
  WifiScanningService: singleScanFailed ... Scan failed - unspecified reason
  ```
- `iw reg get` shows `country 00`.

## What it is NOT (red herrings)

- **Not a driver/regulatory failure.** The driver is completely healthy after the
  switch:
  - `iw dev wlan0 scan` returns real APs (e.g. 11 BSS).
  - `iw phy` lists the full channel set (ch 1–11 @30dBm, 5GHz, etc.).
- **`reg component is NULL` in dmesg is transient.** The same lines appear at
  normal boot (before `hlos` init completes) and clear on their own. Normal boot
  Wi-Fi works despite them.
- **`country 00` in `iw reg get` is normal here.** The qca6750 wiphy is
  `REGULATORY_WIPHY_SELF_MANAGED`; it does not use the global regdomain, so
  `iw reg get` showing `00` says nothing about the per-wiphy channel set (which
  `iw phy` shows populated).

So the channels exist and the driver can scan. The problem is entirely on the
framework side.

## Root cause

On this ROM **wificond runs inside `system_server`** (its `WificondChannelHelper`
/ `WificondScannerImpl` logs are tagged with the `system_server` pid, and there
is no standalone `wificond` process in `ps`).

wificond reads the wiphy's channel list once (at `system_server` start) and
caches it. During the `con_mode` monitor→STA switch, the wiphy momentarily
reports **zero channels** (the FW regulatory event that repopulates the channel
list has not landed yet). wificond reads the list in that window, caches
"zero channels", and **never re-reads it** — not when the client interface is
torn down and re-set-up, and not on a cfg80211 regulatory-change event.

The driver later repopulates the channels (which is why `iw` sees them), but
wificond keeps serving its empty cache → "zero length for all channel lists" →
all scans fail → no association.

## Why only a framework restart fixes it

The only way to make wificond re-read the wiphy is to make it re-initialise,
which only happens when `system_server` restarts. Restarting the framework
(`setprop ctl.restart zygote`, or `stop; start`) rebuilds wificond, which
re-queries `NL80211_CMD_GET_WIPHY` and this time reads the (now populated)
channel list.

## Things that were tried and do NOT work

| Attempt | Result |
|---|---|
| `svc wifi disable; svc wifi enable` (re-setup client iface) | cache not refreshed — still zero length |
| `stop wificond` / `start wificond` | "Unable to stop service" — wificond is not a standalone init service here |
| `kill $(pidof wificond)` | no such process — wificond is inside `system_server` |
| `cmd wifi force-country-code US`/`TW` | framework stores it but it never reaches the driver (no reg event in dmesg) |
| `/dev/wlan` `FORCE_DISABLE` → `ENABLE` (soft unload/reload) | no-op: `FEATURE_CNSS_HW_SECURE_DISABLE` is **not** defined in this build, so `hdd_wlan_soft_driver_{load,unload}` are empty stubs |
| Driver patch that emits `NL80211_CMD_REG_CHANGE` after the switch (`hdd_mon_exit_regd_resync`, mirrors `hdd_regulatory_dyn_cbk`) | fires correctly (regd pushed to cfg80211) but **wificond ignores it** — it does not re-read channels on a reg-change event |

### Related: why we can't just reload the driver

A full driver unload would rebuild everything, but `hdd_driver_unload()` always
calls `wlan_hdd_unregister_driver()` ("trigger SoC remove", `wlan_hdd_main.c`),
which tears down the integrated qca6750 over icnss2 and **hard-resets the SoC →
device reboot**. This is the same path `rmmod` hits. It runs regardless of the
`soft_unload` flag, so even a "soft" `FORCE_DISABLE` (if it were enabled) would
reboot. Hence monitor exit must stay on the no-reboot `con_mode` warm-restart
path, which cannot rebuild wificond — only a framework restart can.

## Conclusion

`mon-off` must restart the framework after `con_mode=0`. There is no lighter
userspace lever and no driver-side trick on this ROM: wificond's channel cache
is bound to the `system_server` lifecycle.
