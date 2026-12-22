#!/usr/bin/env bash
# XanMod Cloud x86-64-v3 一键构建入口脚本

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ROOT_DIR

# shellcheck source=scripts/common.sh
source "${ROOT_DIR}/scripts/common.sh"

usage() {
  cat <<'EOF'
用法: ./build.sh [选项]

拉取最新 XanMod Linux 源码，叠加 Debian cloud-amd64 flavor 配置，
并构建 x86-64-v3 变体的 Debian (.deb) 内核安装包。

选项:
  --step <step>            仅执行指定阶段: deps | fetch | configure | build | all（默认: all）
  --install-deps           在构建前自动通过 apt-get 安装构建依赖
  --branch <branch>        指定 XanMod 分支（默认: auto，自动解析最新主线；如 7.3 / 6.18 / 6.18-rt）
  --debian-branch <branch> 指定 Debian 内核配置分支（默认: debian/latest，如 debian/trixie）
  --localversion <str>     自定义 LOCALVERSION 后缀（默认: -cloud-x64v3）
  --variant <name>         使用 variants/<name>.env 预设变体（如 icx-ivb-srf-lto）
  --llvm                   使用 LLVM/Clang 工具链构建（默认，与 XanMod 官方一致）
  --icx                    使用 Intel oneAPI icx 工具链构建
  --gcc                    使用 GCC 工具链构建
  --lto <mode>             设置 LTO 模式: none | thin | full（默认: none）
  --kcflags <flags>        追加传给内核编译的 KCFLAGS（如 "-xIVYBRIDGE -mtune=sierraforest"）
  --no-debug               禁用 DEBUG_INFO 与 BTF（更快、更小，但会禁用依赖 BTF 的特性如 sched_ext）
  --skip-dbg               保留 BTF 编译，但不将 linux-image-*-dbg_*.deb 移入输出目录
  --jobs <N>               并行编译线程数（默认: nproc）
  --work-dir <dir>         指定源码与临时构建目录（默认: ./work）
  --out-dir <dir>          指定最终产物输出目录（默认: ./out）
  --custom-config <file>   指定额外叠加的 Kconfig 片段文件（默认: ./custom.config）
  --config <file>          指定环境配置文件（默认: ./config.env）
  --clean                  清理源码树中的编译产物（make clean）
  -h, --help               显示此帮助信息

示例:
  ./build.sh --install-deps
  ./build.sh --branch 6.18 --debian-branch debian/trixie --no-debug
  ./build.sh --step fetch && ./build.sh --step configure
EOF
}

STEP="all"
INSTALL_DEPS=0
CLEAN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --step)
      [[ $# -ge 2 ]] || die "--step 需要一个参数"
      STEP="$2"
      shift 2
      ;;
    --install-deps)
      INSTALL_DEPS=1
      shift
      ;;
    --branch)
      [[ $# -ge 2 ]] || die "--branch 需要一个参数"
      export XANMOD_BRANCH="$2"
      shift 2
      ;;
    --debian-branch)
      [[ $# -ge 2 ]] || die "--debian-branch 需要一个参数"
      export DEBIAN_LINUX_BRANCH="$2"
      shift 2
      ;;
    --localversion)
      [[ $# -ge 2 ]] || die "--localversion 需要一个参数"
      export LOCALVERSION="$2"
      shift 2
      ;;
    --variant)
      [[ $# -ge 2 ]] || die "--variant 需要一个参数"
      export VARIANT="$2"
      shift 2
      ;;
    --llvm)
      export TOOLCHAIN="llvm"
      export USE_LLVM=1
      shift
      ;;
    --icx)
      export TOOLCHAIN="icx"
      shift
      ;;
    --gcc)
      export TOOLCHAIN="gcc"
      export USE_LLVM=0
      shift
      ;;
    --lto)
      [[ $# -ge 2 ]] || die "--lto 需要一个参数"
      export LTO_MODE="$2"
      shift 2
      ;;
    --kcflags)
      [[ $# -ge 2 ]] || die "--kcflags 需要一个参数"
      export EXTRA_KCFLAGS="$2"
      shift 2
      ;;
    --no-debug)
      export DISABLE_DEBUG_INFO=1
      shift
      ;;
    --skip-dbg)
      export SKIP_DBG_PACKAGE=1
      shift
      ;;
    --jobs)
      [[ $# -ge 2 ]] || die "--jobs 需要一个参数"
      export JOBS="$2"
      shift 2
      ;;
    --work-dir)
      [[ $# -ge 2 ]] || die "--work-dir 需要一个参数"
      export WORK_DIR="$2"
      shift 2
      ;;
    --out-dir)
      [[ $# -ge 2 ]] || die "--out-dir 需要一个参数"
      export OUT_DIR="$2"
      shift 2
      ;;
    --custom-config)
      [[ $# -ge 2 ]] || die "--custom-config 需要一个参数"
      export CUSTOM_CONFIG="$2"
      shift 2
      ;;
    --config)
      [[ $# -ge 2 ]] || die "--config 需要一个参数"
      export CONFIG_FILE="$2"
      shift 2
      ;;
    --clean)
      CLEAN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "未知参数: $1（使用 --help 查看用法）"
      ;;
  esac
done

load_config

if [[ "${CLEAN}" == "1" ]]; then
  if [[ -d "${XANMOD_SRC_DIR}" ]]; then
    log_info "清理内核源码目录: ${XANMOD_SRC_DIR}"
    make -C "${XANMOD_SRC_DIR}" clean
  else
    log_warn "源码目录不存在，无需清理: ${XANMOD_SRC_DIR}"
  fi
fi

if [[ "${INSTALL_DEPS}" == "1" ]]; then
  "${ROOT_DIR}/scripts/00-install-deps.sh"
fi

case "${STEP}" in
  deps)
    "${ROOT_DIR}/scripts/00-install-deps.sh"
    ;;
  fetch)
    "${ROOT_DIR}/scripts/01-fetch-sources.sh"
    ;;
  configure)
    "${ROOT_DIR}/scripts/02-configure.sh"
    ;;
  build)
    "${ROOT_DIR}/scripts/03-build.sh"
    ;;
  all)
    "${ROOT_DIR}/scripts/01-fetch-sources.sh"
    "${ROOT_DIR}/scripts/02-configure.sh"
    "${ROOT_DIR}/scripts/03-build.sh"
    ;;
  *)
    die "无效的 --step 值: ${STEP}（可选: deps | fetch | configure | build | all）"
    ;;
esac
