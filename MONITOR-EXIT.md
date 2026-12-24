# Entering and exiting monitor mode cleanly (qca6750 internal Wi-Fi)

This driver runs the internal **qca6750** (POCO F6 / Redmi Turbo 3, SM8635) in
`con_mode=4` (global monitor) with packet injection, so `wifite`/`aireplay`
work on the built-in chip. This document is about getting **in and out of
monitor mode without rebooting**, and the limits we hit.

## TL;DR

```
mon        # enter monitor + injection  (wifite works)
mon-off    # return to normal STA Wi-Fi, NO reboot
```

- Enter monitor: load our driver `con_mode=4` (3-module swap), as `mon` does.
- Exit monitor: **`echo 0 > con_mode` in place** (never `rmmod` from monitor),
  then force the framework on and connect.

## Why you must NOT rmmod from monitor

`rmmod qca_cld3_qca6750` **while in `con_mode=4`** tears the monitor vdev down
in a way the WCN subsystem can't finish, and the SoC hard-resets (full reboot)
~2 s after `Driver De-initialized`. Observed every time; `pstore`/ramdump stay
empty (watchdog-style reset).

The safe exit is a **mode switch, not an unload**:

```
echo 0 > /sys/module/qca_cld3_qca6750/parameters/con_mode
```

`__hdd_driver_mode_change()` does an *idle* (warm) restart of the modules and
re-opens STA adapters — no subsystem power-down, no reboot. If you ever do need
to `rmmod` (e.g. to swap the .ko), switch to `con_mode=0` first and rmmod from
STA; that is safe. `rmmod` is nondeterministic from a freshly-switched state,
so avoid it in scripts.

## The four things that actually matter on exit

1. **Leave monitor with `echo 0 > con_mode`, never `rmmod`.** (reboot otherwise)
2. **`svc wifi enable` does NOT work here — use `cmd wifi set-wifi-enabled
   enabled`.** This single wrong command caused most of the dead ends.
3. **Set the country** (optional but helps 5 GHz): `cmd wifi force-country-code
   enabled <CC>`. `iw reg get` still shows `00` because qcacld is self-managed;
   the real regdom is set in wpa_supplicant.
4. **Connect explicitly** with `cmd wifi connect-network` — reliable, survives
   screen-off. Framework auto-join is unreliable on this driver (see below).

## mon-off (reliable version)

```sh
#!/system/bin/sh
# Edit these to your home network (keep the password only in this root-only file):
SSID="YourSSID"
SEC="wpa2"            # open | owe | wpa2 | wpa3 | wep
PASS="YourWifiPassword"
M=qca_cld3_qca6750
setenforce 0 2>/dev/null
echo 0 > /sys/module/$M/parameters/con_mode      # leave monitor in place (no reboot)
sleep 8
cmd wifi set-wifi-enabled enabled                # strong enable (svc wifi enable is a no-op here)
sleep 4
cmd wifi connect-network "$SSID" "$SEC" "$PASS"  # explicit connect; stable, survives screen-off
sleep 8
cmd wifi status | grep -iE "Wifi is|connected to"
```

## Known limitation: no-password auto-join is unreliable

Getting the framework to **auto-join** the saved network after a con_mode
round-trip (so no password in the script) works *sometimes* but not reliably.
Root cause, confirmed by elimination:

- The Android **vendor Wi-Fi HAL** (`android.hardware.wifi-service`, closed
  source) intermittently fails to create the STA iface / enumerate the chip on
  this driver after the `con_mode` backdoor switch:
  `HalDevMgr: could not get current chip info` → `createIface: no chip info
  found` → `Vendor HAL died` → `WifiSelfRecovery: Already restarted wifi 2
  times in last 1 hour. Disabling wifi`.
- The con_mode switch is a **driver backdoor the HAL doesn't know about**, so
  the HAL↔driver state desyncs. The framework's own recovery doesn't fix it.

Things that did **not** fix auto-join (all tried and ruled out):

- `CONFIG_FEATURE_WLAN_EXTSCAN` / scan configs — off in both our build and the
  default; not the difference.
- Cold vs warm con_mode — even the **stock** driver (cold-booted in STA) loses
  auto-join after a `0→4→0` round-trip, so it is the *switch* that desyncs, not
  our build.
- `wiphy->interface_modes` — always advertises STATION (not monitor-only).
- Airplane-mode resync — fixes the stock driver, flaky on ours.
- WPSS remoteproc SSR (`/sys/class/remoteproc/remoteproc0`) — triggers
  `__hdd_soc_recovery_reinit` but does not restore the HAL iface reliability.
- `cmd wifi trigger-recovery` (framework recovery) — still ends `Wifi is
  disabled`.
- Raising the self-recovery limit — it is a framework **overlay** resource
  (`config_wifiMaxNativeFailureSelfRecoveryPerHour`), not runtime-settable.

Making auto-join reliable would require the closed vendor HAL's expectations
(or patching it), which is out of scope. **Use the explicit `connect-network`
exit above.**

## Handy commands

```
# confirm monitor really came up (mon's own check can race):
iw dev | grep -E "Interface|type"; cat /sys/module/qca_cld3_qca6750/parameters/con_mode

# if Wi-Fi ever gets stuck "disabled" after lots of toggling, the self-recovery
# counter is exhausted — just reboot once to clear it.
```
