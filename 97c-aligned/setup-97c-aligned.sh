#!/usr/bin/env bash
# setup-97c-aligned.sh
# -----------------------------------------------------------------------------
# 把「跟裝置韌體對齊」的 qcacld 樹(peridot vendor 自己的,版本 5.2.1.97C,
# 跟 stock 97I 同一個 build 97)拉下來,當成新的 WLAN_ROOT 給 build 腳本用。
# kernel 不動(仍用你的 Theettam GKI),只換 WLAN 源碼,才對得上韌體又對得上
# vermagic。
#
# 來源:peridot-dev/android_kernel_xiaomi_sm8635-modules @ lineage-23.2
#       (= Poco F6/Peridot 的 vendor WLAN modules,stock qca6750 驅動的同源)
#       qcom/opensource/wlan/{qcacld-3.0, qca-wifi-host-cmn, fw-api, platform}
#
# 用法:  bash setup-97c-aligned.sh [目標目錄]
#         預設目標 = ~/qcacld3-97c-aligned
# 完成後它會印出要改的 env.sh 一行與後續步驟。
# -----------------------------------------------------------------------------
set -euo pipefail

DEST="${1:-$HOME/qcacld3-97c-aligned}"
REPO="https://github.com/peridot-dev/android_kernel_xiaomi_sm8635-modules"
BRANCH="lineage-23.2"
SUB="qcom/opensource/wlan"

echo "[setup] 目標目錄: $DEST"
mkdir -p "$DEST"
cd "$DEST"

if [ -d modules/.git ]; then
  echo "[setup] modules 已存在,更新..."
  git -C modules fetch --depth 1 origin "$BRANCH" 2>&1 | tail -1
  git -C modules checkout -q "$BRANCH" 2>/dev/null || true
else
  echo "[setup] 稀疏淺 clone wlan 子樹(只抓 $SUB,省頻寬)..."
  git clone --filter=blob:none --no-checkout --depth 1 -b "$BRANCH" "$REPO" modules
  git -C modules sparse-checkout init --cone
  git -C modules sparse-checkout set "$SUB"
  git -C modules checkout
fi

WLAN_ROOT="$DEST/modules/$SUB"
QCACLD="$WLAN_ROOT/qcacld-3.0"

echo
echo "[setup] 驗證元件:"
for d in qcacld-3.0 qca-wifi-host-cmn fw-api platform; do
  if [ -d "$WLAN_ROOT/$d" ]; then echo "   OK  $d"; else echo "   !! 缺 $d"; fi
done
[ -f "$WLAN_ROOT/platform/inc/cnss2.h" ] && echo "   OK  platform/inc/cnss2.h" || echo "   !! 缺 platform/inc/cnss2.h"
[ -f "$QCACLD/configs/pineapple_gki_qca6750_defconfig" ] && echo "   OK  pineapple_gki_qca6750_defconfig" || echo "   !! 缺 defconfig"

VER=$(grep -E 'QWLAN_VERSIONSTR' "$QCACLD/core/mac/inc/qwlan_version.h" 2>/dev/null | grep -oE '5\.[0-9.]+[A-Z]' | head -1 || true)
echo
echo "[setup] qcacld 版本字串: ${VER:-?}   (應為 5.2.1.97C — 跟裝置 stock 97I 同 build)"
echo
echo "================  後續步驟  ================"
echo "1) 編輯你 build 樹的 env.sh,把 WLAN_ROOT 指到對齊樹:"
echo "     WLAN_ROOT=\"$WLAN_ROOT\""
echo "   (KERNEL_DIR / KERNEL_OUT / CLANG 都不用動;kernel 仍用你的 Theettam)"
echo
echo "2) 把 overlay 套到新樹。overlay 吃「位置參數 = qcacld 路徑」。"
echo "   在你放 overlay 腳本(含 files/ 目錄)的目錄執行,先套注入主 overlay:"
echo "     bash apply-inject.sh \"$QCACLD\""
echo "   其餘 overlay 照你原本順序、同樣帶這個路徑:"
echo "     bash apply-mon-xmit.sh \"$QCACLD\""
echo "   再套 97C overlay(完整順序見 97c-aligned/README.md 的 Build 區塊):"
echo "     fix-inject-kbuild.sh / apply-setmonch-97c.sh / apply-inject-srcmac-diag.sh /"
echo "     apply-inject-srcmac-fix.sh / apply-inject-pin-helper-97c.sh /"
echo "     apply-inject-serialize-97c.sh / apply-inject-prestop-wire-97c.sh / apply-inject-moninit-97c.sh"
echo
echo "3) build(腳本第 4 步的 icnss direct-link stub 在 97C 會 no-op,無害):"
echo "     ./build-qca6750-monitor.sh"
echo
echo "4) 第一次 build 幾乎一定會有 API 簽名不符的編譯錯誤(97C 比 152V 舊 55 個"
echo "   build)。把『第一批錯誤』貼回來,逐一修(這就是當初移植 kaanapali 的流程)。"
echo "==========================================="
