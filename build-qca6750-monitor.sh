#!/usr/bin/env bash
# =============================================================================
# build-qca6750-monitor.sh  (v2 — now with frame INJECTION)
# Builds qca_cld3_qca6750.ko for Xiaomi peridot (SM8635/cliffs) + Theettam GKI.
#
# v2 change: enables CONFIG_FEATURE_FRAME_INJECTION_SUPPORT so the kimocoder
# injection overlay (apply-inject.sh) is compiled in. Monitor CAPTURE already
# works natively via con_mode=4; this adds the TX/injection path.
#
# Prereqs:
#   * apply-inject.sh已套用(新增 inject .o 到 Kbuild、接 xmit/mon_open、加欄位)
#   * Kernel built once with CFG80211=m so $KERNEL_OUT/Module.symvers has it.
#   * WLAN sources at $WLAN_ROOT (tag WLAN.LA.2.0.r3-11300-kaanapali.0).
#   * env.sh edited (KERNEL_DIR, WLAN_ROOT, CLANG=Neutron).
#
# NOTE: loads but needs the Theettam-built cfg80211.ko on-device (ABI).
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
export PATH="$CLANG:$PATH"

QCACLD="$WLAN_ROOT/qcacld-3.0"
[ -d "$QCACLD" ]                      || { echo "missing $QCACLD"; exit 1; }
[ -d "$WLAN_ROOT/qca-wifi-host-cmn" ] || { echo "missing qca-wifi-host-cmn"; exit 1; }
[ -d "$WLAN_ROOT/platform" ]          || { echo "missing platform repo (cnss2.h)"; exit 1; }
[ -f "$KERNEL_OUT/Module.symvers" ]   || { echo "build the kernel first (Module.symvers)"; exit 1; }
grep -q wiphy_register "$KERNEL_OUT/Module.symvers" \
  || echo "WARN: cfg80211 symbols not in Module.symvers — build kernel with CONFIG_CFG80211=m?"

# sanity: the inject overlay must already be applied
grep -q "wlan_hdd_frame_inject.o" "$QCACLD/Kbuild" \
  || { echo "!! inject overlay not applied — run apply-inject.sh first"; exit 1; }

echo "==> 1/5 relax -Werror in qcacld (Neutron clang 23 is stricter)"
grep -q 'QCA6750_MONITOR_WNOERR' "$QCACLD/Kbuild" || cat >> "$QCACLD/Kbuild" <<'EOF'
# QCA6750_MONITOR_WNOERR: out-of-tree build with Neutron clang
ccflags-y += -Wno-error
ccflags-y += -Wno-error=implicit-function-declaration
EOF

echo "==> 2/5 generate cliffs_monitor_defconfig (monitor ON + INJECTION ON)"
cp "$QCACLD/configs/pineapple_gki_qca6750_defconfig" "$QCACLD/configs/cliffs_monitor_defconfig"
cat >> "$QCACLD/configs/cliffs_monitor_defconfig" <<'EOF'
# --- monitor mode on, pkt_capture/IPA off (QCA6750_MONITOR) ---
CONFIG_FEATURE_MONITOR_MODE_SUPPORT := y
CONFIG_WLAN_FEATURE_PKT_CAPTURE := n
CONFIG_IPA_OFFLOAD := n
CONFIG_WLAN_FEATURE_IPA := n
# --- frame injection (kimocoder overlay) ---
CONFIG_FEATURE_FRAME_INJECTION_SUPPORT := y
EOF

echo "==> 3/5 symlink cmn into qcacld"
ln -sfn ../qca-wifi-host-cmn "$QCACLD/cmn"

echo "==> 4/5 stub 3 direct-link icnss queries the device's old icnss2 lacks"
sed -i \
 -e 's/return icnss_get_fw_direct_link_cap(dev);/return 0;/' \
 -e 's/return icnss_audio_is_direct_link_supported(dev);/return false;/' \
 -e 's/return icnss_get_audio_shared_iommu_group_cap(dev);/return false;/' \
 "$QCACLD/core/pld/src/pld_ipci.h"

echo "==> 4.5 clear stale objs so new inject objs + modpost rebuild"
find "$QCACLD" \( -name 'wlan_hdd_frame_inject*.o' -o -name 'wlan_hdd_frame_validate*.o' \
  -o -name 'wma_frame_inject*.o' -o -name 'wlan_hdd_tx_rx.o' -o -name 'wlan_hdd_main.o' \) \
  -delete 2>/dev/null || true

echo "==> 5/5 build qca_cld3_qca6750.ko (with injection)"
PLATFORM_INC="$WLAN_ROOT/platform/inc"
make -C "$KERNEL_OUT" M="$QCACLD" \
  ARCH=arm64 LLVM=1 CC=clang KERNEL_SRC="$KERNEL_OUT" \
  WLAN_ROOT="$QCACLD" WLAN_PROFILE=cliffs_monitor CONFIG_QCA_CLD_WLAN=m \
  CONFIG_FEATURE_FRAME_INJECTION_SUPPORT=y \
  MODNAME=qca_cld3_qca6750 DEVNAME=qca6750 BOARD_PLATFORM=pineapple \
  KCFLAGS="-I$PLATFORM_INC -DCONFIG_CNSS_OUT_OF_TREE -DCFG80211_SINGLE_NETDEV_MULTI_LINK_SUPPORT -DCFG80211_PUNCTURING_SINGLE_NETDEV_API" \
  KBUILD_MODPOST_WARN=1 \
  modules

KO="$QCACLD/qca_cld3_qca6750.ko"
if [ -f "$KO" ]; then
  llvm-strip --strip-debug "$KO" 2>/dev/null || "$CLANG/llvm-strip" --strip-debug "$KO"
  echo "==> OK: $KO"; ls -lh "$KO"
  echo "    push to /data/local/tmp, load with con_mode=4 (see INJECT-PORT.md 成敗實驗)"
else
  echo "!! build failed — paste the first errors"; exit 1
fi
