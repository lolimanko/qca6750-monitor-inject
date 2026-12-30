# qca6750 Monitor Mode + Frame Injection (native wifite on the internal chip)

Monitor mode **and working frame injection** on the **internal** Qualcomm
`qca6750` Wi-Fi of a Xiaomi **peridot** (POCO F6 / Redmi Turbo 3, SM8635),
running a Theettam GKI kernel. The end result: **native `wifite` / `aireplay-ng`
/ `airodump-ng` run on the built-in radio without crashing** — no USB adapter.

This is the concurrency/injection combination the public QCA6390 "con4" effort
documented as an unsolved wall; on `qca6750` the blocker turned out to be a
single missing TX handler (see *Root cause* below).

---

> **Firmware-aligned build (path C):** see [`97c-aligned/`](97c-aligned/). It
> builds the host from the device's own vendor qcacld (**5.2.1.97C**) to match
> the on-device firmware, which removes the 152V WMI/HTT skew and the hopping
> cts2s assert. That folder also carries this project's hardening: helper-vdev
> pinning + inject/channel-change serialization (fixes the heavy-session RX
> stall/reboot), spoofed-BSSID broadcast-deauth handshake capture, and
> no-kernel-reboot driver reload / `mon-off`. Read `97c-aligned/README.md`.

---

## Device / environment

| | |
|---|---|
| Device | Xiaomi **peridot** (POCO F6 / Redmi Turbo 3), SoC **SM8635** |
| Wi-Fi | internal **`qca_cld3_qca6750`** (QCA6750, kaanapali generation) over `icnss2` |
| Kernel | **`Theettam-dev-NoRoot-peridot-6.1.176-android14-11-ga3b9c44908dd-ab13320413`** (GKI `msm-6.1`); prebuilt `.ko` is vermagic-locked to this exact build |
| Root | KernelSU |
| WLAN source | qcacld-3.0 @ CodeLinaro tag `WLAN.LA.2.0.r3-11300-kaanapali.0` |
| Driver form | out-of-tree **DLKM**, built as **global monitor** (`con_mode=4`) |
| Build host | Ubuntu 24.04, Neutron clang |
| NetHunter | Kali chroot at `/data/local/nhsystem/kali-arm64` |

Monitor mode uses **`con_mode=4`** (`QDF_GLOBAL_MONITOR_MODE`) set at module
load — *not* a runtime `iw set type monitor` (that does not work here; see the
last section).

---

## Root cause (why it crashed, and the real fix)

Injection itself works on `qca6750` via the kimocoder-style path: a hidden
**STA vdev** + **WMI mgmt-TX** (`wmi_mgmt_unified_cmd_send`), deferred to a
worker (never from atomic/xmit context). Capture (monitor RX) works out of the
box. Over-the-air injection was proven with a second device capturing our
deauth frames at ~-50 dBm with the **source MAC intact** (firmware does not
rewrite addr2 on this path).

The crash that broke `wifite` was **not** a rate/concurrency/firmware issue. The
monitor `net_device_ops` (`wlan_mon_drv_ops`) ships with **no `.ndo_start_xmit`**.
The moment a userspace tool (`aireplay-ng`, `wifite`, `hcxdumptool`) actually
**transmits** on the monitor interface, the kernel calls a NULL `ndo_start_xmit`
→ **oops → SoC reboot**.

- `aireplay -a <client-MAC>` (no real AP) never transmits → *looks* safe.
- `aireplay -a <real-AP>` transmits → NULL-deref → reboot.
- `inj_fire` (direct enqueue, never touches the netdev TX path) → always safe.

**The fix (`apply-mon-xmit.sh`)**: give `wlan_mon_drv_ops` a `.ndo_start_xmit`
that routes frames into the existing safe inject path (`hdd_monitor_mode_tx_inject`
→ worker → WMI). After this, `aireplay`/`wifite` run full-speed with concurrent
capture and do not crash. The rate limiter built earlier (below) turned out to be
**unnecessary** and ships **disabled by default**.

---

## Patches

Applied on top of the base injection overlay (`apply-inject.sh`, the
kimocoder-style injection framework: hidden STA vdev + WMI mgmt-TX + the
`FEATURE_FRAME_INJECTION_SUPPORT` build glue). All patch scripts are
**idempotent** and anchored.

| Script | File touched | What it does | Essential? |
|---|---|---|---|
| **`apply-mon-xmit.sh`** | `wlan_hdd_main.c` | **Adds `.ndo_start_xmit` to `wlan_mon_drv_ops`** → monitor TX routes to the safe inject path instead of NULL-derefing. | **YES — the real fix** |
| `apply-client-mode-monitor.sh` | `wlan_hdd_cfg80211.c` | kimocoder Fix A: `hdd_is_client_mode()` += `QDF_MONITOR_MODE`. Lets `iw` flip the iftype label and keeps mode-switch paths from rejecting monitor. | Useful |
| `apply-setmonch-noop.sh` | `wlan_hdd_cfg80211.c` | Forum Fix B: in `__wlan_hdd_cfg80211_set_mon_ch`, skip a **no-op same channel/BW** set so a redundant channel-change does not restart the monitor vdev. | Hardening |
| `apply-ratelimit.sh` | `wlan_hdd_frame_inject.c` | Token bucket (`inj_rate_pps`, `inj_burst`) + worker pacing (`inj_pace_ms`) on the inject path, as live module params. | Optional (off) |
| `set-throttle-default-off.sh` | `wlan_hdd_frame_inject.c` | Bakes the rate-limiter defaults to **off** (`inj_pace_ms=0`, `inj_rate_pps=0`) → full speed on load. | With above |
| `apply-deauth-param.sh` | `wlan_hdd_frame_inject.c` | Optional `inj_deauth` sysfs: write `"AP CL [count]"` to craft a targeted deauth via the direct-enqueue path. (From the abandoned "fake aireplay" route; not needed once mon-xmit works.) | Optional |

### Rate-limiter knobs (live, no rebuild)

Default **off**. Still available if a future case ever needs throttling:

```
/sys/module/qca_cld3_qca6750/parameters/inj_pace_ms    # worker sleep per frame; ~1000/pace_ms fps; 0 = off
/sys/module/qca_cld3_qca6750/parameters/inj_rate_pps   # token-bucket refill /s (netdev/aireplay path only); 0 = off
/sys/module/qca_cld3_qca6750/parameters/inj_burst      # bucket capacity = max instantaneous burst
```

Mental model: **`pace_ms` = how fast sustained**, **`burst` = how hard a single
spike**, **`rate_pps` = average admit rate**. `inj_fire` bypasses the bucket (only
`pace_ms` applies to it). Verified stable with throttles off: `inj_fire` ~41k
frames, and `aireplay -0 0` + `airodump` concurrent for 1 min, no crash.

### Channel hopping (hcxdumptool) — the cts2s fix

Fixed-channel capture/inject is solid with `apply-mon-xmit.sh`. In-driver
**channel hopping** (`hcxdumptool -c 1a,2a,…`) used to reboot the SoC with
`virtual_channel.c:wlan_virtual_chan_send_cts2s:1054`. Root cause: the hidden
injection **helper STA vdev being torn down/recreated** on each hop makes the
single-channel FW emit a CTS2S for the passive monitor context → assert. Fix:
**pin the helper** (create once, never retune it; per-frame `mgmt_params.chanfreq`
carries the TX channel) and do the monitor hop as a fresh **START** instead of a
CSA restart. Full write-up: **[HOPPING-CTS2S.md](HOPPING-CTS2S.md)**.

| Script | File touched | What it does | Essential? |
|---|---|---|---|
| **`apply-inject-hop.sh`** | `wma_frame_inject.c`, `wma_frame_inject.h`, `wlan_hdd_cfg80211.c` | **Pins** the injection helper vdev (never torn down on a channel change; TX channel via per-frame `chanfreq`), does the monitor hop as a fresh **START** not a CSA restart, and adds an atomic gate serializing the one-time helper create vs the switch. | **YES for hopping** |

Apply on top of `apply-inject.sh` + `apply-mon-xmit.sh`, then
`build-qca6750-monitor.sh`. See [HOPPING-CTS2S.md](HOPPING-CTS2S.md).

---

## Build

```sh
cd ~/qcacld3-cliffs-inject/wlan/qcacld-3.0

# (base injection overlay already applied via apply-inject.sh)

../../apply-mon-xmit.sh            # the real fix
../../apply-client-mode-monitor.sh
../../apply-setmonch-noop.sh
../../apply-ratelimit.sh           # optional; harmless
../../set-throttle-default-off.sh  # throttle off by default
# ../../apply-deauth-param.sh      # optional

# rebuild with the monitor build line (WLAN_PROFILE=cliffs_monitor,
# CONFIG_FEATURE_FRAME_INJECTION_SUPPORT=y, KCFLAGS as in build-qca6750-monitor.sh)
```

Needed on the device (persist in `/data/local/tmp`, survive reboot):

```
/data/local/tmp/qca_cld3_qca6750.ko          # patched module
/data/local/tmp/cfg80211.ko                  # Theettam-built, matches this kernel
/data/local/tmp/fw/wlan/qca_cld/qca_cld3_qca6750/WCNSS_qcom_cfg.ini   (+ wlan_mac.bin)
```

---

## Entering / leaving monitor

Monitor needs **three gotchas** handled every time (all done by `mon`):

1. **`setenforce 0`** — after boot, SELinux (enforcing) blocks the kernel
   firmware loader from reading the INI (`-13 EACCES`) → driver probe fails.
2. **`firmware_class` path** → `/data/local/tmp/fw` so the kernel can read a
   copy of `WCNSS_qcom_cfg.ini` it is otherwise denied.
3. **Three-module swap**: `rmmod qca_cld3 / mac80211 / cfg80211`, then
   `insmod` our `cfg80211.ko` (ABI match → fixes `wiphy_register -22`), then
   our module `con_mode=4`.

Also: **never `rmmod` while a live monitor vdev is up** (hard reboot). `mon`
detects an existing monitor and skips the swap.

### Scripts

| Script | Where it runs | Purpose |
|---|---|---|
| `mon` | root (adb or chroot) | One command → real monitor (con_mode=4), ch1, throttle off. State-aware. |
| `monitor-up.sh` | root | Full post-boot bring-up (same logic as `mon`, verbose). |
| `mon-off` | root | Return to normal STA Wi-Fi **without rebooting** (`con_mode=0` in place + explicit connect). See [MONITOR-EXIT.md](MONITOR-EXIT.md). |
| `airmon-ng` | chroot PATH | Shim: `airmon-ng start wlan0` → `mon` (real monitor, not the fake `iw` label). `stop` → `mon-off`. |
| `inj-stress.sh` | root | Hammer injection N s at current params; find the firmware rate ceiling. |

Install the commands once (in the Kali chroot):

```sh
cp /sdcard/mon /sdcard/mon-off /sdcard/airmon-ng /usr/local/bin/
chmod +x /usr/local/bin/mon /usr/local/bin/mon-off /usr/local/bin/airmon-ng
```

### Usage

```sh
mon                                  # or: airmon-ng start wlan0
iw dev wlan0 set channel <N>         # tune to the AP's channel

# native wifite — target one AP (avoids wifite deauthing many APs at once)
wifite -i wlan0 --channel <N> --bssid <AP_BSSID> --no-wps   # NO --kill

mon-off                              # back to normal wifi, no reboot (edit SSID/pass first)
```

**Don't use `wifite --kill`**: it kills the Android Wi-Fi framework, which
destroys the `con_mode=4` monitor interface; recovery needs a reboot.

---

## Known limitations / lessons

- **`iw dev wlan0 set type monitor` does not give a real monitor.** With Fix A
  the iftype *label* flips to "monitor", but `set channel` returns `-22` and the
  netdev stays `EN10MB` (Ethernet) capturing 0 packets. The monitor persona
  (vdev type, ARPHRD radiotap, DP-RX registration) is bound to `con_mode=4`
  **at load time** (dispatch table `[QDF_GLOBAL_MONITOR_MODE] =
  hdd_open_adapters_for_monitor_mode`, plus `cds_get_conparam()` gates in
  `__hdd_mon_open`, `hdd_set_station_ops`, and ~10 other places). Making it a
  runtime vif-type switch would mean un-gating all of that — Qualcomm removed it
  on purpose. Use `mon` / `con_mode=4` instead; it is the *real* monitor.
- **The crash was never about rate.** Full-speed injection is stable; the rate
  limiter was fixing a symptom (the NULL-deref) that `mon-xmit` actually fixes.
- A `qca6750` monitor **cannot be `rmmod`'d at runtime** — `ip link down` +
  `rmmod` (even after quiescing) hard-reboots the SoC, because the WCN subsystem
  can't finish the teardown. (A `mon-off-fast` *reload* path was tried and
  removed — it just crash-reboots.)
- **But there IS a no-reboot way out: don't unload, switch `con_mode` back to
  `0` in place.** `echo 0 > /sys/module/qca_cld3_qca6750/parameters/con_mode`
  triggers `__hdd_driver_mode_change()`, which does a *warm idle* restart
  (`pld_idle_shutdown`/`pld_idle_restart`) and re-opens STA adapters — no
  subsystem power-down, no reboot. This is what `mon-off` does.
  **Password-less auto-join on exit now works** (earlier it was unreliable): the
  warm switch desyncs three things — 6 GHz regulatory (fixed in the driver,
  `apply-reg-reapply.sh`), the HAL driver-state node `/dev/wlan` (recreated
  world-writable in `mon-off`), and system_server's nl80211 state (needs a
  framework `stop; start`). The driver/firmware/monitor state is never touched
  and there is no device reboot; only the UI restarts (~40 s), then the saved
  network auto-joins. Full root-cause chain + everything ruled out:
  [MONITOR-EXIT.md](MONITOR-EXIT.md).
- Hard reboots here are true SoC resets: no pstore/ramoops, so `dmesg` loses the
  tail before a crash. Debugging used file-persistent tracing + strace instead.

---

## File inventory

```
apply-inject.sh               base kimocoder-style injection overlay (hidden STA vdev + WMI mgmt TX)
apply-mon-xmit.sh             *** the fix: monitor .ndo_start_xmit ***
apply-client-mode-monitor.sh  kimocoder Fix A (hdd_is_client_mode += MONITOR)
apply-setmonch-noop.sh        forum Fix B (skip no-op same-channel set_mon_ch)
apply-ratelimit.sh            optional inject rate limiter (module params)
set-throttle-default-off.sh   bake rate-limiter defaults to off
apply-deauth-param.sh         optional inj_deauth sysfs (targeted deauth, direct-enqueue)
build-qca6750-monitor.sh      the monitor build line
monitor-up.sh                 full post-boot monitor bring-up
mon / mon-off                 enter monitor / leave monitor (no reboot)
apply-reg-reapply.sh          driver patch: re-apply regulatory on con_mode->0 (restores 6GHz)
MONITOR-EXIT.md               clean no-reboot exit + password-less autojoin: full root-cause chain
airmon-ng                     airmon-ng shim -> mon
inj-stress.sh                 injection rate stress test
```
