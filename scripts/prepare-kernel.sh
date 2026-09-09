#!/usr/bin/env bash
set -euo pipefail

kernel_dir=${1:?usage: prepare-kernel.sh <kernel-src>}
makefile="$kernel_dir/Makefile"

if [[ ! -f "$makefile" ]]; then
    echo "error: $makefile does not exist" >&2
    exit 1
fi

block_before=$(grep -c '^ifneq ($(findstring clang,$(CC_VERSION_TEXT)),)$' "$makefile" || true)
if [[ "$block_before" -ne 1 ]]; then
    echo "error: expected exactly one clang include block in $makefile, found $block_before" >&2
    exit 1
fi

perl -0pi -e 's/^ifneq \(\$\(findstring clang,\$\(CC_VERSION_TEXT\)\),\)\ninclude \$\(srctree\)\/scripts\/Makefile\.clang\nendif\n/include \$(srctree)\/scripts\/Makefile.clang\n/m' "$makefile"

include_after=$(grep -c '^include $(srctree)/scripts/Makefile.clang$' "$makefile")
if [[ "$include_after" -ne 1 ]]; then
    echo "error: failed to replace the clang include block cleanly" >&2
    exit 1
fi

echo "prepare-kernel: applied unconditional scripts/Makefile.clang include"

fortify_makefile="$kernel_dir/lib/test_fortify/Makefile"
if [[ ! -f "$fortify_makefile" ]]; then
    echo "error: $fortify_makefile does not exist" >&2
    exit 1
fi

# icx does not create the dependency file consumed by fixdep for the
# FORTIFY_SOURCE build-time self-check.  The generated log is only a
# compile-time diagnostic artifact, so let if_changed keep the command and
# timestamp checking without requiring fixdep to postprocess a missing file.
if grep -Fq '$(call if_changed_dep,test_fortify)' "$fortify_makefile"; then
    sed -i 's/\$(call if_changed_dep,test_fortify)/\$(call if_changed,test_fortify)/' \
        "$fortify_makefile"
fi

if ! grep -Fq '$(call if_changed,test_fortify)' "$fortify_makefile"; then
    echo "error: failed to adjust lib/test_fortify rule for icx" >&2
    exit 1
fi

echo "prepare-kernel: adjusted lib/test_fortify for icx dependency handling"
