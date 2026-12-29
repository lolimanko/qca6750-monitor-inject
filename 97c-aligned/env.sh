# =============================================================================
# env.sh  —  version pins for the qcacld-3.0 monitor+injection build
# sm8635 / cliffs (SM8635, pineapple family).  Internal WLAN chip: QCA6750.
# Kernel: kernel_xiaomi_sm8635  (msm-6.1 GKI, pineapple family)
#
# source this before the apply-*.sh overlays / build-qca6750-monitor.sh
#
# *** 97C ALIGNMENT BUILD ***
# WLAN source now comes from the PERIDOT VENDOR modules tree (qcacld 5.2.1.97C),
# which matches the device firmware (stock driver is 5.2.1.97I — same build 97),
# instead of the newer kaanapali r3-11300 (5.2.1.152V) which was 55 builds ahead
# of the firmware and caused WMI/HTT skew (cts2s asserts, etc).
# The aligned tree is fetched by setup-97c-aligned.sh — NOT by a CLO tag clone.
# =============================================================================

# ---- aligned WLAN source (peridot vendor, build 97) -------------------------
# Fetched by setup-97c-aligned.sh from:
#   peridot-dev/android_kernel_xiaomi_sm8635-modules @ lineage-23.2
#   subtree qcom/opensource/wlan/{qcacld-3.0,qca-wifi-host-cmn,fw-api,platform}
# WLAN_ROOT must contain: qcacld-3.0/  qca-wifi-host-cmn/  fw-api/  platform/
export WLAN_ROOT="${WLAN_ROOT:-$HOME/qcacld3-97c-aligned/modules/qcom/opensource/wlan}"

# ---- OLD kaanapali CLO pins (152V) — DISABLED for the aligned build ---------
# Do NOT re-run the CLO clone step for the 97C build; it would pull 152V and
# clobber the aligned tree. Kept here only for reference.
# export CLO_TAG="WLAN.LA.2.0.r3-11300-kaanapali.0"
# export CLO_BASE="https://git.codelinaro.org/clo/la/platform/vendor/qcom-opensource/wlan"
# export QCACLD_REPO="${CLO_BASE}/qcacld-3.0.git"
# export CMN_REPO="${CLO_BASE}/qca-wifi-host-cmn.git"
# export FWAPI_REPO="${CLO_BASE}/fw-api.git"

# ---- kernel tree (the one you build boot.img from; UNCHANGED) ---------------
# Keep the SAME kernel you run on-device so the module's vermagic matches.
export KERNEL_REPO="${KERNEL_REPO:-https://github.com/Mohithash/kernel_xiaomi_sm8635.git}"
export KERNEL_DIR="${KERNEL_DIR:-$PWD/kernel_xiaomi_sm8635}"
export KERNEL_OUT="${KERNEL_OUT:-$KERNEL_DIR/out}"  # make O=out => Module.symvers here
export KFLAVOR="${KFLAVOR:-plain}"                  # build-flavor.sh flavor (plain = no root)

# ---- toolchain (UNCHANGED — same clang the kernel used) ---------------------
export NEUTRON_BUILD="${NEUTRON_BUILD:-30062026}"   # pinned in scripts/ci/pins.env
export CLANG="${CLANG:-$HOME/clang/bin}"            # Neutron clang bin dir
export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
export LLVM="${LLVM:-1}"
export ARCH="arm64"

# ---- WLAN build profile (UNCHANGED) -----------------------------------------
# build-qca6750-monitor.sh derives cliffs_monitor_defconfig from
# pineapple_gki_qca6750_defconfig (present in the 97C tree).
export WLAN_PROFILE="cliffs_monitor"

# ---- injection (overlay is applied via apply-inject.sh; forced on in build) --
export INJECT_TX="${INJECT_TX:-1}"
