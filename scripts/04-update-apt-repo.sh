#!/usr/bin/env bash
# 生成/更新轻量静态 Debian APT 仓库（适用于 GitHub Pages / 静态对象存储）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

usage() {
  cat <<'EOF'
用法: scripts/04-update-apt-repo.sh --repo-dir <dir> [--out-dir <dir>] [--suite <suite>] [--keep <N>]

选项:
  --repo-dir <dir>   APT 仓库根目录（如检出的 gh-pages 目录，必填）
  --out-dir <dir>    包含新构建 .deb 包的目录（默认读取 config.env 的 OUT_DIR）
  --suite <suite>    APT 发行版代号（默认: stable）
  --keep <N>         每个包名最多保留的历史版本数（默认: 2，避免 gh-pages 超限）
  --origin <name>    Release Origin 字段（默认: XanMod Cloud v3）
  --label <label>    Release Label 字段（默认: XanMod Cloud v3）
  -h, --help         显示帮助

环境变量（可选，用于 GPG 签名）:
  APT_GPG_KEY_ID     GPG 密钥 ID 或指纹（未设置时仅生成未签名 Release）
  APT_GPG_PASSPHRASE GPG 密钥口令（若密钥无口令可留空）
EOF
}

load_config

REPO_DIR=""
SUITE="${APT_SUITE:-stable}"
KEEP_VERSIONS="${APT_KEEP_VERSIONS:-2}"
ORIGIN="${APT_ORIGIN:-XanMod Cloud v3}"
LABEL="${APT_LABEL:-XanMod Cloud v3}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-dir) REPO_DIR="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --suite) SUITE="$2"; shift 2 ;;
    --keep) KEEP_VERSIONS="$2"; shift 2 ;;
    --origin) ORIGIN="$2"; shift 2 ;;
    --label) LABEL="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

[[ -n "${REPO_DIR}" ]] || die "必须通过 --repo-dir 指定 APT 仓库根目录"
[[ -d "${OUT_DIR}" ]] || die "未找到产物目录: ${OUT_DIR}"
require_cmd apt-ftparchive gzip dpkg-deb

mkdir -p "${REPO_DIR}"
REPO_DIR="$(cd "${REPO_DIR}" && pwd)"

POOL_DIR="${REPO_DIR}/pool/main"
DIST_DIR="${REPO_DIR}/dists/${SUITE}"
BIN_DIR="${DIST_DIR}/main/binary-amd64"

mkdir -p "${POOL_DIR}" "${BIN_DIR}"

shopt -s nullglob
DEBS=("${OUT_DIR}"/*.deb)
shopt -u nullglob
[[ "${#DEBS[@]}" -gt 0 ]] || die "在 ${OUT_DIR} 中未找到 .deb 文件"

COPIED=0
for deb in "${DEBS[@]}"; do
  base="$(basename "$deb")"
  if [[ "$base" == *"-dbg_"* || "$base" == linux-headers-* || "$base" == linux-libc-dev_* ]]; then
    log_info "跳过非内核镜像包: ${base}"
    continue
  fi
  cp -f "$deb" "${POOL_DIR}/${base}"
  COPIED=$((COPIED + 1))
done
[[ "${COPIED}" -gt 0 ]] || die "没有可发布到 APT 仓库的 .deb 文件"
log_info "已复制 ${COPIED} 个 .deb 到 ${POOL_DIR}"

# 按包类型与变体后缀分组裁剪旧版本，避免多变体共存时互相误删，同时控制仓库体积
if [[ "${KEEP_VERSIONS}" =~ ^[0-9]+$ && "${KEEP_VERSIONS}" -gt 0 ]]; then
  declare -A GROUP_FILES=()
  while IFS= read -r file_path; do
    [[ -n "${file_path}" ]] || continue
    base="$(basename "${file_path}")"
    if [[ "${base}" == linux-libc-dev_* ]]; then
      group="linux-libc-dev"
    elif [[ "${base}" =~ ^(linux-image|linux-headers)-[0-9]+\.[0-9]+(\.[0-9]+)?(-[^_]+)_ ]]; then
      pkg_kind="${BASH_REMATCH[1]}"
      variant_suffix="${BASH_REMATCH[3]}"
      # 去掉末尾的 -xanmodN 修订号，确保同一变体的 xanmod1/xanmod2 归入同一分组滚动裁剪
      variant_suffix="$(printf '%s' "${variant_suffix}" | sed -E 's/-xanmod[0-9]+$//')"
      group="${pkg_kind}${variant_suffix}"
    else
      continue
    fi
    GROUP_FILES["${group}"]+="${file_path}"$'\n'
  done < <(find "${POOL_DIR}" -maxdepth 1 -type f -name '*.deb' | sort -Vr)

  for group in "${!GROUP_FILES[@]}"; do
    mapfile -t matched < <(printf '%s' "${GROUP_FILES[${group}]}" | sed '/^$/d')
    if [[ "${#matched[@]}" -gt "${KEEP_VERSIONS}" ]]; then
      for old in "${matched[@]:${KEEP_VERSIONS}}"; do
        log_info "清理旧版本包 [${group}]: $(basename "$old")"
        rm -f "$old"
      done
    fi
  done
fi

log_info "生成 APT Packages 与 Release 索引..."
(
  cd "${REPO_DIR}"
  apt-ftparchive packages pool/main > "${BIN_DIR}/Packages"
  gzip -9c "${BIN_DIR}/Packages" > "${BIN_DIR}/Packages.gz"

  # 先清理旧 Release 及其签名，并写入临时文件再移动，避免 apt-ftparchive 将 Release 自身纳入校验列表
  rm -f "${DIST_DIR}/Release" "${DIST_DIR}/Release.gpg" "${DIST_DIR}/InRelease"
  RELEASE_TMP="$(mktemp "${REPO_DIR}/.Release.XXXXXX")"
  trap 'rm -f "${RELEASE_TMP}"' EXIT
  apt-ftparchive \
    -o "APT::FTPArchive::Release::Origin=${ORIGIN}" \
    -o "APT::FTPArchive::Release::Label=${LABEL}" \
    -o "APT::FTPArchive::Release::Suite=${SUITE}" \
    -o "APT::FTPArchive::Release::Codename=${SUITE}" \
    -o "APT::FTPArchive::Release::Architectures=amd64" \
    -o "APT::FTPArchive::Release::Components=main" \
    -o "APT::FTPArchive::Release::Description=XanMod Linux Cloud x86-64-v3 APT Repository" \
    release "${DIST_DIR}" > "${RELEASE_TMP}"
  mv -f "${RELEASE_TMP}" "${DIST_DIR}/Release"
  trap - EXIT
)

if [[ -n "${APT_GPG_KEY_ID:-}" ]]; then
  require_cmd gpg
  log_info "使用 GPG 密钥 ${APT_GPG_KEY_ID} 签名 Release..."
  GPG_ARGS=(--batch --yes --pinentry-mode loopback -u "${APT_GPG_KEY_ID}")
  if [[ -n "${APT_GPG_PASSPHRASE:-}" ]]; then
    GPG_ARGS+=(--passphrase "${APT_GPG_PASSPHRASE}")
  fi
  rm -f "${DIST_DIR}/Release.gpg" "${DIST_DIR}/InRelease"
  gpg "${GPG_ARGS[@]}" --armor --detach-sign --output "${DIST_DIR}/Release.gpg" "${DIST_DIR}/Release"
  gpg "${GPG_ARGS[@]}" --clearsign --output "${DIST_DIR}/InRelease" "${DIST_DIR}/Release"
  gpg --armor --export "${APT_GPG_KEY_ID}" > "${REPO_DIR}/archive.key"
else
  log_warn "未设置 APT_GPG_KEY_ID，将生成未签名仓库（客户端需配置 [trusted=yes]）"
fi

cat > "${REPO_DIR}/index.html" <<EOF
<!doctype html>
<html lang="zh-CN">
<head><meta charset="utf-8"><title>${LABEL}</title></head>
<body>
<h1>${LABEL}</h1>
<p>Debian Cloud x86-64-v3 XanMod 内核轻量 APT 仓库。</p>
<pre>
curl -fsSL https://&lt;YOUR_PAGES_HOST&gt;/archive.key | sudo gpg --dearmor -o /etc/apt/keyrings/xanmod-cloud-v3.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/xanmod-cloud-v3.gpg] https://&lt;YOUR_PAGES_HOST&gt; ${SUITE} main" | sudo tee /etc/apt/sources.list.d/xanmod-cloud-v3.list
sudo apt update
</pre>
</body>
</html>
EOF

log_info "APT 仓库元数据更新完成: ${REPO_DIR}"
