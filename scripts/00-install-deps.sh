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
if [[ "${USE_LLVM}" == "1" ]]; then
  PKGS+=("${LLVM_PKGS[@]}")
fi

if [[ "${CHECK_ONLY}" == "1" ]]; then
  log_info "检查必需命令（USE_LLVM=${USE_LLVM}）..."
  REQ_CMDS=(git make bc bison flex dpkg-buildpackage perl python3 rsync xz zstd)
  if [[ "${USE_LLVM}" == "1" ]]; then
    REQ_CMDS+=(clang ld.lld llvm-ar llvm-nm llvm-objcopy)
  else
    REQ_CMDS+=(gcc ld)
  fi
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
log_info "依赖安装完成"
