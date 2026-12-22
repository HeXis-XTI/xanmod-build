#!/usr/bin/env bash
# 公共函数与配置加载

set -euo pipefail

if [[ -z "${ROOT_DIR:-}" ]]; then
  ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi

log_info() {
  printf '[INFO] %s %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

log_warn() {
  printf '[WARN] %s %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

log_error() {
  printf '[ERROR] %s %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

die() {
  log_error "$*"
  exit 1
}

load_config() {
  local cfg="${CONFIG_FILE:-${ROOT_DIR}/config.env}"
  if [[ -n "${VARIANT:-}" ]]; then
    local variant_file="${ROOT_DIR}/variants/${VARIANT}.env"
    if [[ -f "${variant_file}" ]]; then
      # shellcheck disable=SC1090
      source "${variant_file}"
    else
      die "未找到变体配置文件: ${variant_file}"
    fi
  fi

  if [[ -f "$cfg" ]]; then
    # shellcheck disable=SC1090
    source "$cfg"
  else
    die "未找到配置文件: $cfg"
  fi

  if [[ -z "${TOOLCHAIN:-}" ]]; then
    if [[ "${USE_LLVM:-1}" == "1" ]]; then
      TOOLCHAIN="llvm"
    else
      TOOLCHAIN="gcc"
    fi
  fi
  export TOOLCHAIN

  if [[ "${TOOLCHAIN}" == "icx" ]]; then
    export ICX_BIN_DIR
    export PATH="${ICX_BIN_DIR}/compiler:${ICX_BIN_DIR}:${PATH}"
  fi

  XANMOD_SRC_DIR="${WORK_DIR}/xanmod-linux"
  DEBIAN_CFG_DIR="${WORK_DIR}/debian-linux-config"
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "缺少必需命令: $cmd（可运行 scripts/00-install-deps.sh 安装依赖）"
  done
}

resolve_xanmod_branch() {
  if [[ "${XANMOD_BRANCH}" != "auto" ]]; then
    printf '%s\n' "${XANMOD_BRANCH}"
    return 0
  fi

  require_cmd git
  local ref
  ref="$(git ls-remote --symref "${XANMOD_REPO}" HEAD | awk '/^ref:/ {sub("refs/heads/", "", $2); print $2; exit}')"
  if [[ -z "$ref" ]]; then
    die "无法从 ${XANMOD_REPO} 自动解析默认分支，请显式指定 XANMOD_BRANCH"
  fi
  printf '%s\n' "$ref"
}

make_toolchain_args() {
  case "${TOOLCHAIN}" in
    llvm)
      printf '%s\n' "LLVM=1" "LLVM_IAS=1"
      ;;
    icx)
      local icx_compiler_dir="${ICX_BIN_DIR}/compiler"
      export ICX_BIN_DIR
      printf '%s\n' \
        "LLVM=1" \
        "LLVM_IAS=1" \
        "CC=${ROOT_DIR}/scripts/icx-wrapper.sh" \
        "LD=${icx_compiler_dir}/ld.lld" \
        "AR=${icx_compiler_dir}/llvm-ar" \
        "NM=${icx_compiler_dir}/llvm-nm" \
        "OBJCOPY=${icx_compiler_dir}/llvm-objcopy" \
        "OBJDUMP=objdump" \
        "READELF=readelf" \
        "STRIP=strip" \
        "HOSTCC=gcc" \
        "HOSTCXX=g++" \
        "HOSTLDFLAGS=-fuse-ld=bfd"
      ;;
    gcc)
      ;;
    *)
      die "无效的 TOOLCHAIN: ${TOOLCHAIN}（可选: llvm | gcc | icx）"
      ;;
  esac
}

check_x86_64_host() {
  local arch
  arch="$(uname -m)"
  if [[ "$arch" != "x86_64" ]]; then
    log_warn "当前宿主机架构为 ${arch}，本脚本面向 x86_64/amd64 原生构建；交叉编译需额外配置 ARCH=x86_64 与 CROSS_COMPILE"
  fi
}
