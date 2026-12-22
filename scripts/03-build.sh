#!/usr/bin/env bash
# 编译 XanMod Cloud x86-64-v3 内核并生成 Debian (.deb) 安装包

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

load_config
check_x86_64_host

[[ -d "${XANMOD_SRC_DIR}" ]] || die "未找到 XanMod 源码目录: ${XANMOD_SRC_DIR}"
[[ -f "${XANMOD_SRC_DIR}/.config" ]] || die "未找到内核配置: ${XANMOD_SRC_DIR}/.config（请先运行 02-configure.sh）"

# 构建前验证依赖
"${SCRIPT_DIR}/00-install-deps.sh" --check-only

mkdir -p "${OUT_DIR}"
cd "${XANMOD_SRC_DIR}"

mapfile -t TOOLCHAIN_ARGS < <(make_toolchain_args)

KERNEL_VERSION="$(make -s ${TOOLCHAIN_ARGS[@]+"${TOOLCHAIN_ARGS[@]}"} kernelversion)"
KERNEL_RELEASE="$(make -s ${TOOLCHAIN_ARGS[@]+"${TOOLCHAIN_ARGS[@]}"} kernelrelease)"
XANMOD_LOCALVER=""
if [[ -f localversion ]]; then
  XANMOD_LOCALVER="$(tr -d '\r\n' < localversion)"
fi
GIT_SHORT_SHA="$(git rev-parse --short=7 HEAD)"
GIT_DATE="$(git show -s --date=format:'%Y%m%d' --format=%cd HEAD)"
XANMOD_BRANCH_RESOLVED="unknown"
if [[ -f "${WORK_DIR}/.resolved_xanmod_branch" ]]; then
  XANMOD_BRANCH_RESOLVED="$(tr -d '\r\n' < "${WORK_DIR}/.resolved_xanmod_branch")"
fi
DEBIAN_COMMIT="$(git -C "${DEBIAN_CFG_DIR}" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"

KDEB_PKGVERSION="${KERNEL_VERSION}${LOCALVERSION}${XANMOD_LOCALVER}-${PKG_REVISION}~${GIT_DATE}.g${GIT_SHORT_SHA}"
BUILD_LOG="${OUT_DIR}/build-${KDEB_PKGVERSION}.log"

export DEBFULLNAME
export DEBEMAIL

log_info "开始构建 Debian 内核包："
log_info "  VARIANT        : ${VARIANT:-default}"
log_info "  KERNEL_RELEASE : ${KERNEL_RELEASE}"
log_info "  KDEB_PKGVERSION: ${KDEB_PKGVERSION}"
log_info "  TOOLCHAIN      : ${TOOLCHAIN} (${TOOLCHAIN_ARGS[*]:-GCC})"
log_info "  LTO_MODE       : ${LTO_MODE}"
log_info "  EXTRA_KCFLAGS  : ${EXTRA_KCFLAGS:-<none>}"
log_info "  JOBS           : ${JOBS}"
log_info "  ZSTD_MOD       : ENABLE=${ENABLE_MODULE_COMPRESS_ZSTD} MODE=batch-depmod"
log_info "  EXCLUDE_SYSMAP : ${EXCLUDE_SYSTEM_MAP}"
log_info "  BUILD_LOG      : ${BUILD_LOG}"

EXTRA_MAKE_ARGS=()
if [[ "${ENABLE_MODULE_COMPRESS_ZSTD}" == "1" ]]; then
  export MODULE_ZSTD_FLAGS
  export WORK_DIR
  EXTRA_MAKE_ARGS+=("DEPMOD=${ROOT_DIR}/scripts/depmod-zstd-batch.sh")
fi
if [[ -n "${EXTRA_KCFLAGS:-}" ]]; then
  EXTRA_MAKE_ARGS+=("KCFLAGS=${EXTRA_KCFLAGS}")
fi

BUILDDEB_SCRIPT="${XANMOD_SRC_DIR}/scripts/package/builddeb"
BUILDDEB_BACKUP=""
restore_builddeb() {
  if [[ -n "${BUILDDEB_BACKUP}" && -f "${BUILDDEB_BACKUP}" ]]; then
    mv -f "${BUILDDEB_BACKUP}" "${BUILDDEB_SCRIPT}"
    BUILDDEB_BACKUP=""
  fi
}

if [[ "${EXCLUDE_SYSTEM_MAP}" == "1" ]]; then
  [[ -f "${BUILDDEB_SCRIPT}" ]] || die "未找到内核打包脚本: ${BUILDDEB_SCRIPT}"
  if grep -Eq '^[[:space:]]*cp[[:space:]]+System\.map[[:space:]]+"\$\{?pdir\}?/boot/System\.map-' "${BUILDDEB_SCRIPT}"; then
    BUILDDEB_BACKUP="$(mktemp "${WORK_DIR}/.builddeb.orig.XXXXXX")"
    cp -p "${BUILDDEB_SCRIPT}" "${BUILDDEB_BACKUP}"
    trap restore_builddeb EXIT
    sed -i -E 's|^([[:space:]]*)(cp[[:space:]]+System\.map[[:space:]]+"\$\{?pdir\}?/boot/System\.map-.*)$|\1# [excluded] \2|' "${BUILDDEB_SCRIPT}"
    log_info "EXCLUDE_SYSTEM_MAP=1：将从 linux-image 包中排除 /boot/System.map-${KERNEL_RELEASE}"
  else
    die "EXCLUDE_SYSTEM_MAP=1，但未在 ${BUILDDEB_SCRIPT} 中找到预期的 System.map 复制语句"
  fi
fi

# 清理上一次在 WORK_DIR 中遗留的同版本打包产物，避免误收集旧文件
rm -f "${WORK_DIR}"/*"${KDEB_PKGVERSION}"*

set -o pipefail
make -j"${JOBS}" \
  ${TOOLCHAIN_ARGS[@]+"${TOOLCHAIN_ARGS[@]}"} \
  ${EXTRA_MAKE_ARGS[@]+"${EXTRA_MAKE_ARGS[@]}"} \
  KDEB_PKGVERSION="${KDEB_PKGVERSION}" \
  KDEB_COMPRESS="${KDEB_COMPRESS}" \
  bindeb-pkg 2>&1 | tee "${BUILD_LOG}"

restore_builddeb
trap - EXIT

log_info "收集构建产物到: ${OUT_DIR}"
shopt -s nullglob
ARTIFACTS=("${WORK_DIR}"/*"${KDEB_PKGVERSION}"*.deb "${WORK_DIR}"/*"${KDEB_PKGVERSION}"*.buildinfo "${WORK_DIR}"/*"${KDEB_PKGVERSION}"*.changes)
if [[ "${#ARTIFACTS[@]}" -eq 0 ]]; then
  die "未在 ${WORK_DIR} 中找到预期的构建产物（*${KDEB_PKGVERSION}*）"
fi

for artifact in "${ARTIFACTS[@]}"; do
  base="$(basename "$artifact")"
  if [[ "${SKIP_DBG_PACKAGE}" == "1" && "$base" == *"-dbg_"* ]]; then
    log_info "跳过调试符号包（SKIP_DBG_PACKAGE=1）: ${base}"
    rm -f "$artifact"
    continue
  fi
  mv -f "$artifact" "${OUT_DIR}/${base}"
done
shopt -u nullglob

cp -f "${XANMOD_SRC_DIR}/.config" "${OUT_DIR}/config-${KERNEL_RELEASE}"

COMPILER_VER=""
case "${TOOLCHAIN}" in
  icx)
    COMPILER_VER="$("${ICX_BIN_DIR}/icx" --version | head -n 1)"
    ;;
  llvm)
    COMPILER_VER="$(clang --version | head -n 1)"
    ;;
  *)
    COMPILER_VER="$(gcc --version | head -n 1)"
    ;;
esac

cat > "${OUT_DIR}/build-manifest.txt" <<EOF
build_time_utc=$(date -u +'%Y-%m-%dT%H:%M:%SZ')
variant=${VARIANT:-default}
kernel_version=${KERNEL_VERSION}
kernel_release=${KERNEL_RELEASE}
kdeb_pkgversion=${KDEB_PKGVERSION}
xanmod_repo=${XANMOD_REPO}
xanmod_branch=${XANMOD_BRANCH_RESOLVED}
xanmod_commit=$(git rev-parse HEAD)
debian_repo=${DEBIAN_LINUX_REPO}
debian_branch=${DEBIAN_LINUX_BRANCH}
debian_commit=${DEBIAN_COMMIT}
x86_64_version=${X86_64_VERSION}
localversion=${LOCALVERSION}
toolchain=${TOOLCHAIN}
use_llvm=${USE_LLVM}
lto_mode=${LTO_MODE}
extra_kcflags=${EXTRA_KCFLAGS}
compiler=${COMPILER_VER}
disable_debug_info=${DISABLE_DEBUG_INFO}
enable_module_compress_zstd=${ENABLE_MODULE_COMPRESS_ZSTD}
module_zstd_flags=${MODULE_ZSTD_FLAGS}
exclude_system_map=${EXCLUDE_SYSTEM_MAP}
kdeb_compress=${KDEB_COMPRESS}
EOF

(
  cd "${OUT_DIR}"
  sha256sum ./*.deb "config-${KERNEL_RELEASE}" > SHA256SUMS
)

log_info "构建完成！产物清单："
ls -lh "${OUT_DIR}"
