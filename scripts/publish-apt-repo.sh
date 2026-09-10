#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
usage: publish-apt-repo.sh --packages DIR --output DIR --key-id ID
EOF
}

packages_dir=""
output_dir=""
key_id="${APT_SIGNING_KEY_ID:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --packages) packages_dir=$2; shift 2 ;;
        --output) output_dir=$2; shift 2 ;;
        --key-id) key_id=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

if [[ -z "$packages_dir" || -z "$output_dir" || -z "$key_id" ]]; then
    usage
    exit 2
fi

repo_root="$output_dir"
dist_dir="$repo_root/dists/stable"
binary_dir="$dist_dir/main/binary-amd64"
pool_dir="$repo_root/pool/main/l/linux-xanmod"

mkdir -p "$binary_dir" "$pool_dir"
find "$packages_dir" -maxdepth 1 -type f -name '*.deb' -exec cp {} "$pool_dir/" \;

# Keep the build manifest next to the packages it describes, so the published
# repository records which Debian source produced each configuration.
shopt -s nullglob
manifests=("$packages_dir"/manifest-*.txt)
shopt -u nullglob
if (( ${#manifests[@]} == 0 )); then
    echo "error: no manifest-*.txt found in $packages_dir" >&2
    exit 1
fi
mkdir -p "$repo_root/manifests"
cp "${manifests[@]}" "$repo_root/manifests/"

(
    cd "$repo_root"
    apt-ftparchive packages pool/main/l/linux-xanmod > "$binary_dir/Packages"
)
gzip -9 -c "$binary_dir/Packages" > "$binary_dir/Packages.gz"

apt-ftparchive \
    -o APT::FTPArchive::Release::Origin="xanmod-build" \
    -o APT::FTPArchive::Release::Label="XanMod QEMU kernel builds" \
    -o APT::FTPArchive::Release::Suite="stable" \
    -o APT::FTPArchive::Release::Codename="stable" \
    -o APT::FTPArchive::Release::Architectures="amd64" \
    -o APT::FTPArchive::Release::Components="main" \
    release "$dist_dir" > "$dist_dir/Release"

gpg --batch --yes --no-tty --armor --export "$key_id" > "$repo_root/apt-key.asc"

gpg_args=(--batch --yes --no-tty --default-key "$key_id")
if [[ -n "${APT_SIGNING_PASSPHRASE:-}" ]]; then
    gpg_args+=(--pinentry-mode loopback --passphrase "$APT_SIGNING_PASSPHRASE")
fi
gpg "${gpg_args[@]}" --clearsign -o "$dist_dir/InRelease" "$dist_dir/Release"
gpg "${gpg_args[@]}" --detach-sign --armor -o "$dist_dir/Release.gpg" "$dist_dir/Release"
gpg --batch --yes --verify "$dist_dir/InRelease"

echo "==> Published repository at $repo_root"
