#!/usr/bin/env bash
# Kbuild DEPMOD 包装脚本：
# 在 depmod 扫描模块前，使用单个 zstd 进程通过 --filelist 批量压缩所有 .ko 模块，
# 复用 ZSTD_CCtx 避免每个 .ko 重复分配/初始化超大哈希表，压缩完成后再 exec 系统 depmod。

set -euo pipefail

MOD_BASE=""
KREL=""
ARGS=("$@")
i=0
while [[ $i -lt ${#ARGS[@]} ]]; do
  arg="${ARGS[$i]}"
  case "$arg" in
    --version|-V)
      exec depmod "$@"
      ;;
    -b|--basedir)
      i=$((i + 1))
      if [[ $i -lt ${#ARGS[@]} ]]; then
        MOD_BASE="${ARGS[$i]}"
      fi
      ;;
    -b*)
      MOD_BASE="${arg#-b}"
      ;;
    -F|-C|-E|-m|-o)
      i=$((i + 1))
      ;;
    -*)
      ;;
    *)
      KREL="$arg"
      ;;
  esac
  i=$((i + 1))
done

if [[ -n "${MOD_BASE}" && -n "${KREL}" && -d "${MOD_BASE}/lib/modules/${KREL}" ]]; then
  MOD_DIR="${MOD_BASE}/lib/modules/${KREL}"
  LIST_FILE="$(mktemp "${WORK_DIR:-/tmp}/.ko-filelist.XXXXXX")"
  trap 'rm -f "${LIST_FILE}"' EXIT

  find "${MOD_DIR}" -type f -name '*.ko' | sort > "${LIST_FILE}"
  KO_COUNT="$(wc -l < "${LIST_FILE}")"

  if [[ "${KO_COUNT}" -gt 0 ]]; then
    # shellcheck disable=SC2206
    EXTRA_FLAGS=(${MODULE_ZSTD_FLAGS:-})
    START_TS="$(date +%s)"
    echo "  ZSTD    batch compressing ${KO_COUNT} modules in ${MOD_DIR}" >&2
    zstd "${EXTRA_FLAGS[@]}" --rm -f -q --filelist="${LIST_FILE}"
    END_TS="$(date +%s)"
    echo "  ZSTD    batch compressed ${KO_COUNT} modules in $((END_TS - START_TS))s" >&2
  fi
  rm -f "${LIST_FILE}"
  trap - EXIT
fi

exec depmod "$@"
