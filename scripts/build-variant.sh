#!/usr/bin/env bash
set -euo pipefail

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
    cat >&2 <<'EOF'
usage: build-variant.sh --kernel DIR --variant NAME --artifacts DIR [--build-root DIR]

The instruction set is taken from the environment, and both settings are required:
    XANMOD_CC_ARCH   replaces the -march= value of the kernel build (-xIVYBRIDGE)
    XANMOD_CC_TUNE   replaces the kernel's own -mtune options (-mtune=sierraforest)
EOF
}

kernel_src=""
variant=""
artifacts_dir=""
build_root="${RUNNER_TEMP:-/tmp}/xanmod-qemu"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --kernel) kernel_src=$2; shift 2 ;;
        --variant) variant=$2; shift 2 ;;
        --artifacts) artifacts_dir=$2; shift 2 ;;
        --build-root) build_root=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

if [[ -z "$kernel_src" || -z "$variant" || -z "$artifacts_dir" ]]; then
    usage
    exit 2
fi

case "$variant" in
    ivb|csl|srf-ivb) ;;
    *) echo "error: unsupported variant '$variant' for this release" >&2; exit 2 ;;
esac

if [[ -z "${XANMOD_CC_ARCH:-}" ]]; then
    echo "error: XANMOD_CC_ARCH is required (for example -xIVYBRIDGE)" >&2
    exit 2
fi

if [[ -z "${XANMOD_CC_TUNE:-}" ]]; then
    echo "error: XANMOD_CC_TUNE is required (for example -mtune=ivybridge)" >&2
    exit 2
fi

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

echo "==> Composing the Debian cloud configuration for $variant"
python3 "$root_dir/scripts/debian-cloud-config.py" \
    --kernel-version "$kernel_upstream" \
    --suite experimental \
    --flavour cloud-amd64 \
    --overlay "$root_dir/configs/debian-cloud.overlay" \
    --output "$build_dir/.config" \
    --provenance "$config_provenance" \
    --build-salt "$package_version"

make_args=(
    ARCH=x86_64
    CC="$root_dir/scripts/icx-clang.py"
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
check_config "ThinLTO" 'CONFIG_LTO_CLANG_THIN=y'
check_config "xz initramfs support" 'CONFIG_RD_XZ=y'
check_config "xz-compressed modules" 'CONFIG_MODULE_COMPRESS_XZ=y'
check_config "all modules compressed" 'CONFIG_MODULE_COMPRESS_ALL=y'
check_config "no 32-bit emulation" '# CONFIG_IA32_EMULATION is not set'
check_config "no 16-bit segments" '# CONFIG_X86_16BIT is not set'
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

echo "==> Installing modules and generating xz initramfs"
run_make_kernel \
    INSTALL_MOD_PATH=/ INSTALL_MOD_STRIP=1 modules_install
run_root mkdir -p /etc/initramfs-tools/conf.d
run_root cp "$root_dir/configs/initramfs.conf" /etc/initramfs-tools/conf.d/xanmod-initramfs.conf
run_root mkdir -p /usr/share/initramfs-tools/modules.d
run_root cp "$root_dir/configs/initramfs.modules" \
    /usr/share/initramfs-tools/modules.d/xanmod
# mkinitramfs checks the kernel config to decide whether CONFIG_RD_XZ is
# available.  modules_install does not place it on the host, so copy the
# build config to the module directory before generating the initramfs.
run_root install -m 0644 "$build_dir/.config" \
    "/lib/modules/$kernel_release/config-$kernel_release"
run_root mkinitramfs -c xz -o "$work_dir/initrd.img-$kernel_release" "$kernel_release"

# initramfs-tools 0.142 on Ubuntu 24.04 compresses the whole image, newer
# versions write a multi-part image (uncompressed early cpio archives followed
# by a compressed main archive), so the image cannot be decompressed as one
# stream without parsing it.  It also carries the xz-compressed modules, whose
# own streams contain the same magic bytes as the main archive, so look for an
# xz stream that really decompresses to a cpio archive.
if ! python3 - "$work_dir/initrd.img-$kernel_release" <<'PY'; then
import lzma
import sys

CPIO = b"070701"
MAGIC = b"\xfd7zXZ\x00"

data = open(sys.argv[1], "rb").read()
offset = data.find(MAGIC)
while offset >= 0:
    decompressor = lzma.LZMADecompressor()
    try:
        head = decompressor.decompress(data[offset:], max_length=len(CPIO))
    except lzma.LZMAError:
        head = b""
    if head == CPIO:
        sys.exit(0)
    offset = data.find(MAGIC, offset + 1)
sys.exit(1)
PY
    echo "error: generated initramfs has no xz-compressed cpio archive" >&2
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
# The initramfs in this package is already xz-compressed and built for this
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
    echo "compiler_arch=${XANMOD_CC_ARCH:-}"
    echo "compiler_tune=${XANMOD_CC_TUNE:-}"
    echo "initrd_size=$(stat -c %s "$work_dir/initrd.img-$kernel_release")"
    echo "initrd_compression=xz"
    echo "module_count=$(find /lib/modules/$kernel_release -type f -name '*.ko*' | wc -l)"
} > "$artifacts_dir/manifest-$variant.txt"
cat "$config_provenance" >> "$artifacts_dir/manifest-$variant.txt"

echo "==> Built $out_deb"
