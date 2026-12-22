#!/usr/bin/env bash
# Kbuild Intel oneAPI icx 包装脚本：
# 仅在 --version 探测时于首行附加 "[clang]" 标识，使内核 Makefile 正确识别并
# include scripts/Makefile.clang（启用 -fintegrated-as 等规则）；其余调用直接 exec 原生 icx。

set -euo pipefail

ICX_BIN="${ICX_BIN_DIR:-/opt/intel/oneapi/compiler/latest/bin}/icx"

if [[ "${#}" -eq 1 && "$1" == "--version" ]]; then
  "${ICX_BIN}" --version | awk 'NR==1 {print $0 " [clang]"; next} {print}'
  exit 0
fi

exec "${ICX_BIN}" "$@"
