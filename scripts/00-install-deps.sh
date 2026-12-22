#!/usr/bin/env bash
# 安装（或检查）构建 XanMod 内核所需的 Debian/Ubuntu 依赖包

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

CHECK_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --check-only) CHECK_ONLY=1 ;;
    -h|--help)
      echo "用法: $0 [--check-only]"
      exit 0
      ;;
    *) die "未知参数: $arg" ;;
  esac
done

load_config

BASE_PKGS=(
  bc
  bison
  build-essential
  cpio
  debhelper
  dpkg-dev
  dwarves
  fakeroot
  flex
  git
  kmod
  libdw-dev
  libelf-dev
  libncurses-dev
  libssl-dev
  perl
  python3
  rsync
  xz-utils
  zstd
)

LLVM_PKGS=(
  clang
  lld
  llvm
)

PKGS=("${BASE_PKGS[@]}")
if [[ "${TOOLCHAIN}" == "llvm" ]]; then
  PKGS+=("${LLVM_PKGS[@]}")
elif [[ "${TOOLCHAIN}" == "icx" ]]; then
  PKGS+=(curl gnupg)
fi

if [[ "${CHECK_ONLY}" == "1" ]]; then
  log_info "检查必需命令（TOOLCHAIN=${TOOLCHAIN}）..."
  REQ_CMDS=(git make bc bison flex dpkg-buildpackage perl python3 rsync xz zstd)
  case "${TOOLCHAIN}" in
    llvm)
      REQ_CMDS+=(clang ld.lld llvm-ar llvm-nm llvm-objcopy)
      ;;
    icx)
      REQ_CMDS+=(gcc g++ objdump readelf strip)
      for icx_tool in \
        "${ICX_BIN_DIR}/icx" \
        "${ICX_BIN_DIR}/compiler/ld.lld" \
        "${ICX_BIN_DIR}/compiler/llvm-ar" \
        "${ICX_BIN_DIR}/compiler/llvm-nm" \
        "${ICX_BIN_DIR}/compiler/llvm-objcopy"; do
        [[ -x "${icx_tool}" ]] || die "缺少 Intel oneAPI 工具: ${icx_tool}（可运行 scripts/00-install-deps.sh 安装）"
      done
      ;;
    gcc)
      REQ_CMDS+=(gcc ld)
      ;;
  esac
  if [[ "${DISABLE_DEBUG_INFO}" != "1" ]]; then
    REQ_CMDS+=(pahole)
  fi
  require_cmd "${REQ_CMDS[@]}"
  log_info "构建环境依赖检查通过"
  exit 0
fi

require_cmd apt-get
SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
  require_cmd sudo
  SUDO="sudo"
fi

log_info "安装构建依赖包: ${PKGS[*]}"
${SUDO} env DEBIAN_FRONTEND=noninteractive apt-get update
${SUDO} env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${PKGS[@]}"

if [[ "${TOOLCHAIN}" == "icx" ]]; then
  if [[ -x "${ICX_BIN_DIR}/icx" ]]; then
    log_info "已检测到 Intel oneAPI icx: ${ICX_BIN_DIR}/icx，跳过重复安装"
  else
    log_info "配置 Intel oneAPI APT 源并安装 intel-oneapi-compiler-dpcpp-cpp..."
    ${SUDO} mkdir -p /usr/share/keyrings
    curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
      | ${SUDO} gpg --dearmor --yes -o /usr/share/keyrings/oneapi-archive-keyring.gpg
    echo "deb [signed-by=/usr/share/keyrings/oneapi-archive-keyring.gpg] https://apt.repos.intel.com/oneapi all main" \
      | ${SUDO} tee /etc/apt/sources.list.d/oneAPI.list >/dev/null
    ${SUDO} env DEBIAN_FRONTEND=noninteractive apt-get update \
      -o Dir::Etc::sourcelist="sources.list.d/oneAPI.list" \
      -o Dir::Etc::sourceparts="-" \
      -o APT::Get::List-Cleanup="0"
    ${SUDO} env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends intel-oneapi-compiler-dpcpp-cpp
  fi
fi
log_info "依赖安装完成"
