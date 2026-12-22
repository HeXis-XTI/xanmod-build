#!/usr/bin/env bash
# Kbuild Intel oneAPI icx 包装脚本：
# 1. --version 探测时于首行附加 "[clang]"，使内核 Makefile 加载 scripts/Makefile.clang；
# 2. 遇到 -m32 / -m16（如 vdso32、realmode、boot）时自动转发给 oneAPI 同目录自带的
#    compiler/clang，并过滤 icx 专属微架构/诊断选项（保留 -x <lang> 语言参数）；
# 3. 64 位调用 icx 时：
#    - 仅在内核态编译（参数含 -D__KERNEL__ 或 -nostdinc）时自动附加 -ffreestanding，
#      防止 icx 注入 -fintel-libirc-allowed / SVML 导致内核链接报 _intel_fast_memcpy 未定义，
#      同时避免影响 binary-headers 中 modpost 等用户态宿主工具的 <limits.h> (PATH_MAX)；
#    - 将 -mfunction-return=thunk-extern 重写为 -Xclang 形式，使 MITIGATION_RETHUNK 在普通
#      与 Full LTO 编译下均真正生效且无 #10430 警告。

set -euo pipefail

BIN_DIR="${ICX_BIN_DIR:-/opt/intel/oneapi/compiler/latest/bin}"
ICX_BIN="${BIN_DIR}/icx"
CLANG_BIN="${BIN_DIR}/compiler/clang"

if [[ "${#}" -eq 1 && "$1" == "--version" ]]; then
  "${ICX_BIN}" --version | awk 'NR==1 {print $0 " [clang]"; next} {print}'
  exit 0
fi

use_clang32=0
for arg in "$@"; do
  if [[ "$arg" == "-m32" || "$arg" == "-m16" ]]; then
    use_clang32=1
    break
  fi
done

if [[ "${use_clang32}" -eq 1 ]]; then
  filtered_args=()
  for arg in "$@"; do
    # 仅过滤 icx 专属的 -x<ARCH>（如 -xIVYBRIDGE）与 -diag-disable=*，不误伤 "-x assembler-with-cpp"
    if [[ "$arg" =~ ^-x[A-Z] || "$arg" == -diag-disable=* ]]; then
      continue
    fi
    filtered_args+=("$arg")
  done
  exec "${CLANG_BIN}" "${filtered_args[@]}"
fi

is_kernel_compile=0
for arg in "$@"; do
  if [[ "$arg" == "-D__KERNEL__" || "$arg" == "-nostdinc" ]]; then
    is_kernel_compile=1
    break
  fi
done

icx_args=()
if [[ "${is_kernel_compile}" -eq 1 ]]; then
  icx_args+=(-ffreestanding)
fi
for arg in "$@"; do
  if [[ "$arg" == "-mfunction-return=thunk-extern" ]]; then
    icx_args+=(-Xclang -mfunction-return=thunk-extern)
  else
    icx_args+=("$arg")
  fi
done

exec "${ICX_BIN}" "${icx_args[@]}"
