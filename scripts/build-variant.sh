#!/usr/bin/env bash
set -euo pipefail

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
    cat >&2 <<'EOF'
usage: build-variant.sh --kernel DIR --variant NAME --arch FLAG \
                        --tune FLAG --artifacts DIR [--build-root DIR]
EOF
}

kernel_src=""
variant=""
arch_flag=""
tune_flag=""
artifacts_dir=""
build_root="${RUNNER_TEMP:-/tmp}/xanmod-qemu"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --kernel) kernel_src=$2; shift 2 ;;
        --variant) variant=$2; shift 2 ;;
        --arch) arch_flag=$2; shift 2 ;;
        --tune) tune_flag=$2; shift 2 ;;
        --artifacts) artifacts_dir=$2; shift 2 ;;
        --build-root) build_root=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

if [[ -z "$kernel_src" || -z "$variant" || -z "$arch_flag" || -z "$artifacts_dir" ]]; then
    usage
    exit 2
fi

case "$variant" in
    ivb|csl|srf) ;;
    *) echo "error: unsupported variant '$variant' for this release" >&2; exit 2 ;;
esac

set +u
source /opt/intel/oneapi/setvars.sh --include-intel-llvm >/dev/null
set -u
for tool in icx ld.lld llvm-ar llvm-nm llvm-objcopy; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: required Intel/LLVM tool '$tool' is not available" >&2
        exit 1
    fi
done

build_dir="$build_root/build/$variant"
work_dir="$build_root/work"
mkdir -p "$build_dir" "$work_dir" "$artifacts_dir"

date_stamp=$(date -u +%Y%m%d)
build_sha=$(git -C "$root_dir" rev-parse --short=7 HEAD 2>/dev/null || echo local)
kernel_version="7.2.3-xanmod1"
kernel_upstream="${kernel_version%%-*}"
package_version="${kernel_version}-${variant}-1~${date_stamp}+${build_sha}"
local_version="-$variant"
config_provenance="$work_dir/debian-cloud-config-$variant.provenance"

# Keep the kernel's no-SIMD policy after the Intel architecture flag.  The
# architecture flag still controls instruction selection/scheduling.
# Intel only emits these as warnings, but they would flood the CI log for every
# compilation unit; disable the two known diagnostics explicitly.
no_simd="-mno-sse -mno-ssse3 -mno-sse4.1 -mno-sse4.2 -mno-sse4a -mno-sse2 -mno-mmx -mno-3dnow -mno-avx -mno-avx2 -mno-avx512f -mno-avx512vl -mno-avx512bw -mno-avx512cd -mno-avx512dq"
# Without this switch icx lowers memcpy()/memset() to its private
# _intel_fast_memcpy/_intel_fast_memset runtime symbols, which are not present
# in the kernel and make modpost fail.  Restrict libirc so the kernel's own
# memcpy/memset implementations are used instead.  libirc is a driver-level
# linker option, so icx may report it as unused for some compile-only rules;
# Kbuild turns that warning into an error.
compiler_flags="$arch_flag ${tune_flag:+$tune_flag }-diag-disable=10430 -Wno-overriding-option -no-intel-lib=libirc -Wno-unused-command-line-argument $no_simd"
compiler_output_flags="$compiler_flags"

echo "==> Composing the Debian cloud configuration for $variant"
python3 "$root_dir/scripts/debian-cloud-config.py" \
    --kernel-version "$kernel_upstream" \
    --suite experimental \
    --flavour cloud-amd64 \
    --overlay "$root_dir/configs/debian-cloud.overlay" \
    --output "$build_dir/.config" \
    --provenance "$config_provenance" \
    --build-salt "$package_version"

# The icx driver drops -mfunction-return=thunk-extern, but its bundled LLVM
# frontend implements it when the option is passed through -Xclang.  Kbuild
# only strips that flag from the vDSO objects while the configuration enables
# CONFIG_MITIGATION_RETHUNK, so pass the frontend spelling exactly when the
# configuration asks for return thunks.  Forcing it unconditionally makes the
# vDSO reference a thunk that a mitigation-free configuration never defines.
if grep -qx 'CONFIG_MITIGATION_RETHUNK=y' "$build_dir/.config"; then
    compiler_output_flags="$compiler_output_flags -Xclang -mfunction-return=thunk-extern"
fi

make_args=(
    ARCH=x86_64
    CC=icx
    HOSTCC=icx
    HOSTCXX=icx
    LD=ld.lld
    AR=llvm-ar
    NM=llvm-nm
    OBJCOPY=llvm-objcopy
    OBJDUMP=objdump
    READELF=readelf
    STRIP=strip
    LOCALVERSION="$local_version"
    KCFLAGS="$compiler_output_flags"
    KAFLAGS="$compiler_flags"
)

make_kernel() {
    make -C "$kernel_src" O="$build_dir" "${make_args[@]}" "$@"
}

make_kernel olddefconfig

echo "==> Checking configuration invariants"
config="$build_dir/.config"
check_config() {
    if ! grep -qxF "$2" "$config"; then
        echo "error: $1: expected '$2' in $config" >&2
        exit 1
    fi
}
check_absent() {
    if grep -qE "^CONFIG_$2=" "$config"; then
        echo "error: $1: CONFIG_$2 is enabled in $config" >&2
        exit 1
    fi
}
check_config "KVM guest support" 'CONFIG_KVM_GUEST=y'
check_config "NVMe root disks" 'CONFIG_BLK_DEV_NVME=y'
check_config "virtio PCI transport" 'CONFIG_VIRTIO_PCI=y'
check_config "virtio block driver" 'CONFIG_VIRTIO_BLK=m'
check_config "virtio network driver" 'CONFIG_VIRTIO_NET=m'
check_config "Btrfs root filesystem" 'CONFIG_BTRFS_FS=m'
check_config "xz-compressed modules" 'CONFIG_MODULE_COMPRESS_XZ=y'
check_config "no 32-bit emulation" '# CONFIG_IA32_EMULATION is not set'
check_config "no CPU mitigations" '# CONFIG_CPU_MITIGATIONS is not set'
check_config "no debug information" 'CONFIG_DEBUG_INFO_NONE=y'
check_absent "no debug information" DEBUG_INFO
check_absent "no BTF data" DEBUG_INFO_BTF

make_kernel prepare
kernel_release=$(make_kernel -s kernelrelease)
echo "==> Kernel release: $kernel_release"

export KDEB_PKGVERSION="$package_version"
export KDEB_SOURCENAME=linux-xanmod
export KDEB_CHANGELOG_DIST=stable
export KDEB_COMPRESS=zstd

make_kernel \
    KBUILD_BUILD_USER=github-actions \
    KBUILD_BUILD_HOST=build.github.com \
    -j"$(nproc)" bindeb-pkg

orig_deb=$(find "$build_dir" "$build_root" -maxdepth 2 -type f \
    -name "linux-image-${kernel_release}_*.deb" -print -quit 2>/dev/null)
if [[ -z "$orig_deb" ]]; then
    echo "error: bindeb-pkg did not produce a linux-image deb" >&2
    exit 1
fi

run_root() {
    if [[ "$(id -u)" -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

run_make_kernel() {
    if [[ "$(id -u)" -eq 0 ]]; then
        make_kernel "$@"
    else
        sudo env PATH="$PATH" make -C "$kernel_src" O="$build_dir" "${make_args[@]}" "$@"
    fi
}

echo "==> Installing modules and generating zstd initramfs"
run_make_kernel \
    INSTALL_MOD_PATH=/ INSTALL_MOD_STRIP=1 modules_install
run_root mkdir -p /etc/initramfs-tools/conf.d
run_root cp "$root_dir/configs/initramfs.conf" /etc/initramfs-tools/conf.d/xanmod-initramfs.conf
run_root mkdir -p /usr/share/initramfs-tools/modules.d
run_root cp "$root_dir/configs/initramfs.modules" \
    /usr/share/initramfs-tools/modules.d/xanmod
# mkinitramfs checks the kernel config to decide whether CONFIG_RD_ZSTD is
# available.  modules_install does not place it on the host, so copy the
# build config to the module directory before generating the initramfs.
run_root install -m 0644 "$build_dir/.config" \
    "/lib/modules/$kernel_release/config-$kernel_release"
run_root mkinitramfs -c zstd -o "$work_dir/initrd.img-$kernel_release" "$kernel_release"

# Newer initramfs-tools versions write a multi-part image (an uncompressed
# early cpio archive followed by a zstd-compressed main archive); older ones
# compress the whole file.  zstd(1) cannot decompress the multi-part form as a
# single stream and 3cpio(1) does not exist on Ubuntu 24.04, so check for the
# zstd frame magic instead of unpacking the image.
if ! python3 -c '
import sys
with open(sys.argv[1], "rb") as image:
    sys.exit(0 if b"\x28\xb5\x2f\xfd" in image.read() else 1)
' "$work_dir/initrd.img-$kernel_release"; then
    echo "error: generated initramfs does not contain a zstd archive" >&2
    exit 1
fi

echo "==> Repacking image deb with built initramfs"
stage_dir=$(mktemp -d "$work_dir/deb-stage.XXXXXX")
trap 'rm -rf "$stage_dir"' EXIT
dpkg-deb -x "$orig_deb" "$stage_dir/root"
dpkg-deb -e "$orig_deb" "$stage_dir/root/DEBIAN"

install -m 0644 "$work_dir/initrd.img-$kernel_release" \
    "$stage_dir/root/boot/initrd.img-$kernel_release"
mkdir -p "$stage_dir/root/etc/initramfs-tools/conf.d"
install -m 0644 "$root_dir/configs/initramfs.conf" \
    "$stage_dir/root/etc/initramfs-tools/conf.d/xanmod-initramfs.conf"
mkdir -p "$stage_dir/root/usr/share/initramfs-tools/modules.d"
install -m 0644 "$root_dir/configs/initramfs.modules" \
    "$stage_dir/root/usr/share/initramfs-tools/modules.d/xanmod"

(
    cd "$stage_dir/root"
    find . ! -path './DEBIAN/*' -type f -printf '%P\n' | sort | while IFS= read -r file; do
        [ -n "$file" ] || continue
        printf '%s  %s\n' "$(md5sum "$file" | awk '{print $1}')" "$file"
    done
) > "$stage_dir/root/DEBIAN/md5sums"

cat > "$stage_dir/root/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
export DEB_MAINT_PARAMS="\$*"
# The initramfs in this package is already zstd-compressed and built for this
# exact kernel; suppress rebuilds performed by the host's initramfs-tools hook.
export INITRD=No
for dir in /etc/kernel/postinst.d /usr/share/kernel/postinst.d; do
    if [ -d "\$dir" ]; then
        run-parts --arg="${kernel_release}" --arg="/boot/vmlinuz-${kernel_release}" "\$dir"
    fi
done
exit 0
EOF
chmod 0755 "$stage_dir/root/DEBIAN/postinst"
printf '%s\n' '/etc/initramfs-tools/conf.d/xanmod-initramfs.conf' \
    '/usr/share/initramfs-tools/modules.d/xanmod' \
    > "$stage_dir/root/DEBIAN/conffiles"

out_deb="$artifacts_dir/linux-image-${kernel_release}_${package_version}_amd64.deb"
dpkg-deb -Zzstd --root-owner-group --build "$stage_dir/root" "$out_deb"

cp "$build_dir/.config" "$artifacts_dir/config-$variant"
if [[ -f "$build_dir/modules.order" ]]; then
    cp "$build_dir/modules.order" "$artifacts_dir/modules-$variant.order"
fi
{
    echo "variant=$variant"
    echo "release=$kernel_release"
    echo "package=$out_deb"
    echo "package_version=$package_version"
    echo "compiler_flags=$compiler_output_flags"
    echo "initrd_size=$(stat -c %s "$work_dir/initrd.img-$kernel_release")"
    echo "initrd_compression=zstd"
    echo "module_count=$(find /lib/modules/$kernel_release -type f -name '*.ko*' | wc -l)"
} > "$artifacts_dir/manifest-$variant.txt"
cat "$config_provenance" >> "$artifacts_dir/manifest-$variant.txt"

echo "==> Built $out_deb"
