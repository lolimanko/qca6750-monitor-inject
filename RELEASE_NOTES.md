# qca6750 monitor mode + frame injection — v1.0

Native **monitor mode + working frame injection** on the **internal** Qualcomm
`qca6750` Wi-Fi (Xiaomi peridot / POCO F6 / Redmi Turbo 3, SM8635), Theettam GKI
kernel. `wifite` / `aireplay-ng` / `airodump-ng` run on the built-in radio
without crashing — no USB adapter.

## ⚠️ Required kernel (the prebuilt .ko ONLY loads on this exact build)

**`Theettam-dev-NoRoot-peridot-6.1.176-android14-11-ga3b9c44908dd-ab13320413`**

The `.ko` files below are vermagic-locked to this kernel. You **must** be running
this exact Theettam dev (NoRoot) peridot build (+ your own root, e.g. KernelSU).
Verify before installing:

```
adb shell su -c 'uname -r'   # must contain 6.1.176-android14-11-ga3b9c44908dd-ab13320413
```

The required kernel is attached to this release
(`Theettam-dev-NoRoot-peridot-...-ab13320413.zip`) for convenience — the kernel
itself is **built by Theettam**, all credit to them; it is bundled here only so
same-device users have a one-stop install. Flash it, then add your own root
(e.g. KernelSU). Any other kernel version → `insmod` fails with "exec format
error" / vermagic mismatch → **build from source instead** (see repo).

## What's in this release

| Asset | What it is |
|---|---|
| `qca_cld3_qca6750.ko` | Patched WLAN driver (monitor + injection), built for the Theettam peridot kernel |
| `cfg80211.ko` | Matching cfg80211 for that kernel (ABI) |
| `qca6750-monitor-tools.tar.gz` | Scripts (`mon`, `mon-off`, `monitor-up.sh`, `airmon-ng`, `inj-stress.sh`), `setup-device.sh`, and README |
| `Theettam-dev-NoRoot-peridot-...-ab13320413.zip` | The required kernel (built by **Theettam**; bundled for convenience). Flash this if you are not already on it. |

## Install (device on the same kernel)

```
adb push qca_cld3_qca6750.ko cfg80211.ko /data/local/tmp/
tar xzf qca6750-monitor-tools.tar.gz
adb push qca6750-monitor-tools/* /data/local/tmp/
adb shell su -c 'sh /data/local/tmp/setup-device.sh'
# enter monitor:
adb shell su -c 'sh /data/local/tmp/monitor-up.sh'
```

## Other kernels / devices → build from source

The prebuilt `.ko` only loads on the exact kernel named in **Required kernel**
above. For any other kernel version or device, **build from source**: apply the
patch scripts in the repo onto that device's own qcacld-3.0 tree and rebuild.
Same chip (`qca6750`) = good chance; other Qualcomm chips need the injection
framework re-adapted and the firmware must accept hidden-STA-vdev mgmt-TX (not
guaranteed — e.g. QCA6390 does not).

## The key fix

Monitor `net_device_ops` on this tree ships with **no `.ndo_start_xmit`**, so
any TX on the monitor interface NULL-derefs → reboot. The fix adds a monitor
`.ndo_start_xmit` that routes frames to the safe hidden-STA-vdev + WMI mgmt-TX
inject path. See the repo README for the full write-up and the other patches.

## Use responsibly

Only on hardware and networks you own or are authorized to test.
