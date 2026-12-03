#!/usr/bin/env bash
# 拉取最新的 XanMod Linux 源码与 Debian cloud flavor 配置片段

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

load_config
require_cmd git

mkdir -p "${WORK_DIR}"

RESOLVED_BRANCH="$(resolve_xanmod_branch)"
log_info "目标 XanMod 分支: ${RESOLVED_BRANCH}（仓库: ${XANMOD_REPO}）"

if [[ -d "${XANMOD_SRC_DIR}/.git" ]]; then
  log_info "更新已有 XanMod 源码仓库: ${XANMOD_SRC_DIR}"
  git -C "${XANMOD_SRC_DIR}" remote set-url origin "${XANMOD_REPO}"
  git -C "${XANMOD_SRC_DIR}" fetch --depth=1 origin "refs/heads/${RESOLVED_BRANCH}:refs/remotes/origin/${RESOLVED_BRANCH}"
  git -C "${XANMOD_SRC_DIR}" checkout -B "${RESOLVED_BRANCH}" "refs/remotes/origin/${RESOLVED_BRANCH}"
  git -C "${XANMOD_SRC_DIR}" reset --hard "refs/remotes/origin/${RESOLVED_BRANCH}"
else
  log_info "浅克隆 XanMod 源码仓库到: ${XANMOD_SRC_DIR}"
  rm -rf "${XANMOD_SRC_DIR}"
  git clone --depth=1 --branch "${RESOLVED_BRANCH}" "${XANMOD_REPO}" "${XANMOD_SRC_DIR}"
fi

XANMOD_COMMIT="$(git -C "${XANMOD_SRC_DIR}" rev-parse --short=12 HEAD)"
log_info "XanMod 源码就绪: ${RESOLVED_BRANCH} @ ${XANMOD_COMMIT}"

log_info "拉取 Debian 内核配置片段（分支: ${DEBIAN_LINUX_BRANCH}，仓库: ${DEBIAN_LINUX_REPO}）"
if [[ -d "${DEBIAN_CFG_DIR}/.git" ]]; then
  log_info "更新已有 Debian 配置仓库: ${DEBIAN_CFG_DIR}"
  git -C "${DEBIAN_CFG_DIR}" remote set-url origin "${DEBIAN_LINUX_REPO}"
  git -C "${DEBIAN_CFG_DIR}" sparse-checkout set debian/config
  git -C "${DEBIAN_CFG_DIR}" fetch --depth=1 --filter=blob:none origin "refs/heads/${DEBIAN_LINUX_BRANCH}:refs/remotes/origin/${DEBIAN_LINUX_BRANCH}"
  git -C "${DEBIAN_CFG_DIR}" checkout -B "${DEBIAN_LINUX_BRANCH}" "refs/remotes/origin/${DEBIAN_LINUX_BRANCH}"
  git -C "${DEBIAN_CFG_DIR}" reset --hard "refs/remotes/origin/${DEBIAN_LINUX_BRANCH}"
else
  log_info "稀疏克隆 Debian debian/config 到: ${DEBIAN_CFG_DIR}"
  rm -rf "${DEBIAN_CFG_DIR}"
  git clone --depth=1 --filter=blob:none --sparse --branch "${DEBIAN_LINUX_BRANCH}" \
    "${DEBIAN_LINUX_REPO}" "${DEBIAN_CFG_DIR}"
  git -C "${DEBIAN_CFG_DIR}" sparse-checkout set debian/config
fi

DEBIAN_COMMIT="$(git -C "${DEBIAN_CFG_DIR}" rev-parse --short=12 HEAD)"
log_info "Debian 配置就绪: ${DEBIAN_LINUX_BRANCH} @ ${DEBIAN_COMMIT}"

# 校验关键配置文件存在
for req_file in \
  "${XANMOD_SRC_DIR}/CONFIGS/x86_64/config" \
  "${DEBIAN_CFG_DIR}/debian/config/config.cloud" \
  "${DEBIAN_CFG_DIR}/debian/config/amd64/config.cloud-amd64"; do
  [[ -f "$req_file" ]] || die "缺少必需的配置文件: $req_file"
done

# 记录已解析分支供后续步骤写入构建清单
printf '%s\n' "${RESOLVED_BRANCH}" > "${WORK_DIR}/.resolved_xanmod_branch"
log_info "源码与配置文件拉取并校验完成"
