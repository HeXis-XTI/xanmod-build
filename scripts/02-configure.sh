#!/usr/bin/env bash
# 基于 XanMod 默认配置叠加 Debian cloud-amd64 flavor 并强制启用 x86-64-v3

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

load_config
require_cmd make awk grep

[[ -d "${XANMOD_SRC_DIR}" ]] || die "未找到 XanMod 源码目录: ${XANMOD_SRC_DIR}（请先运行 01-fetch-sources.sh）"
[[ -d "${DEBIAN_CFG_DIR}" ]] || die "未找到 Debian 配置目录: ${DEBIAN_CFG_DIR}（请先运行 01-fetch-sources.sh）"

XANMOD_BASE_CFG="${XANMOD_SRC_DIR}/CONFIGS/x86_64/config"
DEBIAN_CLOUD_COMMON="${DEBIAN_CFG_DIR}/debian/config/config.cloud"
DEBIAN_CLOUD_AMD64="${DEBIAN_CFG_DIR}/debian/config/amd64/config.cloud-amd64"

for f in "${XANMOD_BASE_CFG}" "${DEBIAN_CLOUD_COMMON}" "${DEBIAN_CLOUD_AMD64}"; do
  [[ -f "$f" ]] || die "缺少配置文件: $f"
done

FRAGMENTS=("${XANMOD_BASE_CFG}" "${DEBIAN_CLOUD_COMMON}" "${DEBIAN_CLOUD_AMD64}")
if [[ -f "${CUSTOM_CONFIG}" ]]; then
  log_info "检测到自定义配置片段，将叠加在 Debian cloud 配置之后: ${CUSTOM_CONFIG}"
  FRAGMENTS+=("${CUSTOM_CONFIG}")
fi

cd "${XANMOD_SRC_DIR}"

log_info "合并基础配置（XanMod + Debian cloud + Debian cloud-amd64）..."
# -m 仅做文本合并，随后统一施加 v3 与构建参数后再执行 olddefconfig
./scripts/kconfig/merge_config.sh -m "${FRAGMENTS[@]}"

log_info "应用 x86-64-v${X86_64_VERSION} 与打包相关 Kconfig 选项..."
./scripts/config --file .config \
  --set-val X86_64_VERSION "${X86_64_VERSION}" \
  --set-str LOCALVERSION "${LOCALVERSION}" \
  --disable LOCALVERSION_AUTO \
  --disable IKHEADERS \
  --disable SYSFB_SIMPLEFB \
  --set-str SYSTEM_TRUSTED_KEYS "" \
  --set-str SYSTEM_REVOCATION_KEYS ""

if [[ "${ENABLE_MODULE_COMPRESS_ZSTD}" == "1" ]]; then
  log_info "ENABLE_MODULE_COMPRESS_ZSTD=1：启用 ZSTD 模块解压支持（交由 depmod 阶段单进程批量压缩）"
  ./scripts/config --file .config \
    --enable MODULE_COMPRESS \
    --disable MODULE_COMPRESS_NONE \
    --disable MODULE_COMPRESS_GZIP \
    --disable MODULE_COMPRESS_XZ \
    --enable MODULE_COMPRESS_ZSTD \
    --disable MODULE_COMPRESS_ALL
fi

if [[ "${DISABLE_DEBUG_INFO}" == "1" ]]; then
  log_info "DISABLE_DEBUG_INFO=1：禁用 DEBUG_INFO 与 BTF"
  ./scripts/config --file .config \
    --enable DEBUG_INFO_NONE \
    --disable DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT \
    --disable DEBUG_INFO_DWARF4 \
    --disable DEBUG_INFO_DWARF5 \
    --disable DEBUG_INFO_BTF \
    --disable DEBUG_INFO_BTF_MODULES
fi

case "${LTO_MODE}" in
  none|"")
    ;;
  thin)
    [[ "${TOOLCHAIN}" == "llvm" || "${TOOLCHAIN}" == "icx" ]] || die "LTO_MODE=thin 仅支持 llvm 或 icx 工具链"
    log_info "LTO_MODE=thin：启用 Clang ThinLTO"
    ./scripts/config --file .config \
      --disable LTO_NONE \
      --disable LTO_CLANG_FULL \
      --enable LTO_CLANG_THIN
    ;;
  full)
    [[ "${TOOLCHAIN}" == "llvm" || "${TOOLCHAIN}" == "icx" ]] || die "LTO_MODE=full 仅支持 llvm 或 icx 工具链"
    log_info "LTO_MODE=full：启用 Clang Full LTO"
    ./scripts/config --file .config \
      --disable LTO_NONE \
      --disable LTO_CLANG_THIN \
      --enable LTO_CLANG_FULL
    ;;
  *)
    die "无效的 LTO_MODE: ${LTO_MODE}（可选: none | thin | full）"
    ;;
esac

mapfile -t TOOLCHAIN_ARGS < <(make_toolchain_args)
log_info "执行 make ${TOOLCHAIN_ARGS[*]:-} olddefconfig 解析 Kconfig 依赖..."
make ${TOOLCHAIN_ARGS[@]+"${TOOLCHAIN_ARGS[@]}"} olddefconfig

# 强制校验关键配置项未被 Kconfig 覆盖或丢弃
if ! grep -qx "CONFIG_X86_64_VERSION=${X86_64_VERSION}" .config; then
  die "校验失败：最终 .config 中未包含 CONFIG_X86_64_VERSION=${X86_64_VERSION}"
fi

if ! grep -qx "CONFIG_LOCALVERSION=\"${LOCALVERSION}\"" .config; then
  die "校验失败：最终 .config 中未包含 CONFIG_LOCALVERSION=\"${LOCALVERSION}\""
fi

if [[ "${ENABLE_MODULE_COMPRESS_ZSTD}" == "1" ]]; then
  if ! grep -qx "CONFIG_MODULE_COMPRESS_ZSTD=y" .config; then
    die "校验失败：最终 .config 中未启用 CONFIG_MODULE_COMPRESS_ZSTD=y"
  fi
fi

if [[ "${LTO_MODE}" == "full" ]]; then
  if ! grep -qx "CONFIG_LTO_CLANG_FULL=y" .config; then
    die "校验失败：最终 .config 中未启用 CONFIG_LTO_CLANG_FULL=y"
  fi
elif [[ "${LTO_MODE}" == "thin" ]]; then
  if ! grep -qx "CONFIG_LTO_CLANG_THIN=y" .config; then
    die "校验失败：最终 .config 中未启用 CONFIG_LTO_CLANG_THIN=y"
  fi
fi

if grep -qx "CONFIG_SYSFB_SIMPLEFB=y" .config; then
  die "校验失败：CONFIG_SYSFB_SIMPLEFB 仍处于启用状态（会导致 Debian cloud 配置下控制台无输出）"
fi

log_info "关键配置项校验摘要："
grep -E '^(CONFIG_X86_64_VERSION|CONFIG_LOCALVERSION|CONFIG_CC_IS_CLANG|CONFIG_CC_IS_GCC|CONFIG_LTO_NONE|CONFIG_LTO_CLANG_THIN|CONFIG_LTO_CLANG_FULL|CONFIG_MODULE_COMPRESS|CONFIG_MODULE_COMPRESS_ZSTD|CONFIG_MODULE_COMPRESS_ALL|CONFIG_DEBUG_INFO|CONFIG_DEBUG_INFO_BTF|CONFIG_SYSFB_SIMPLEFB|CONFIG_FB_EFI|CONFIG_TCP_CONG_BBR|CONFIG_DEFAULT_BBR|CONFIG_LRU_GEN|CONFIG_SCHED_CLASS_EXT|CONFIG_VIRTIO_PCI|CONFIG_BLK_DEV_NVME|CONFIG_HYPERV|CONFIG_ENA_ETHERNET|CONFIG_XEN_BLKDEV_FRONTEND)=' .config || true

log_info "内核配置生成完成: ${XANMOD_SRC_DIR}/.config"
