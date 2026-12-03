#!/usr/bin/env bash
# Kbuild ZSTD 包装脚本：
# 仅在压缩内核模块（.ko）时施加 MODULE_ZSTD_FLAGS 与可选 flock 串行锁，
# 其他调用（如 vmlinux 的 cmd_zstd22_with_size）原样透传给系统 zstd。

set -euo pipefail

IS_MODULE=0
for arg in "$@"; do
  if [[ "$arg" == *.ko ]]; then
    IS_MODULE=1
    break
  fi
done

if [[ "${IS_MODULE}" != "1" || -z "${MODULE_ZSTD_FLAGS:-}" ]]; then
  exec zstd "$@"
fi

# shellcheck disable=SC2206
EXTRA_FLAGS=(${MODULE_ZSTD_FLAGS})

if [[ "${MODULE_ZSTD_SERIALIZE:-1}" == "1" ]] && command -v flock >/dev/null 2>&1; then
  LOCK_FILE="${WORK_DIR:-/tmp}/.zstd-mod-compress.lock"
  exec 9>"${LOCK_FILE}"
  flock 9
  zstd "${EXTRA_FLAGS[@]}" "$@"
else
  exec zstd "${EXTRA_FLAGS[@]}" "$@"
fi
