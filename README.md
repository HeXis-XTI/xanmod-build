# XanMod Cloud x86-64-v3 构建脚本

用于拉取最新 [XanMod Linux](https://gitlab.com/xanmod/linux) 源码，叠加 [Debian 内核](https://salsa.debian.org/kernel-team/linux) 的 `cloud-amd64` flavor 配置，并构建 `x86-64-v3`（Haswell / Zen 及更新架构）变体的 Debian (`.deb`) 内核包。

## 目录结构

```text
.
├── .github/workflows/
│   └── build-and-publish.yml   # GitHub Actions 定时检查、多变体并行编译并发布到 Releases + gh-pages APT 仓库
├── variants/
│   ├── ivb-srf.env             # 激进优化变体（Intel oneAPI icx + Full LTO + -xIVYBRIDGE -mtune=sierraforest）
│   └── skl-clx.env             # 激进优化变体（Intel oneAPI icx + Full LTO + -xSKYLAKE -mtune=cascadelake）
├── build.sh                    # 一键构建主入口（支持多变体、分阶段执行与命令行覆盖）
├── config.env                  # 默认基线构建配置（x86-64-v3 + LLVM/Clang）
├── scripts/
│   ├── common.sh               # 公共日志、分支解析与工具链辅助函数
│   ├── 00-install-deps.sh      # 安装/检查构建依赖（含 Intel oneAPI icx）
│   ├── 01-fetch-sources.sh     # 浅克隆最新 XanMod 源码 + 稀疏克隆 Debian debian/config
│   ├── 02-configure.sh         # 合并配置、设置 x86-64 等级/LTO/ZSTD 模块压缩并校验
│   ├── 03-build.sh             # 使用 bindeb-pkg 编译打包并输出校验清单
│   ├── 04-update-apt-repo.sh   # 生成/更新静态 APT 仓库索引与 GPG 签名（按变体分组保留历史）
│   ├── depmod-zstd-batch.sh    # depmod 阶段单进程 --filelist 批量压缩 .ko 模块的包装脚本
│   └── icx-wrapper.sh          # Kbuild icx 包装脚本（--version 附加 [clang] 标识）
└── README.md
```

## 配置叠加策略

`scripts/02-configure.sh` 按以下顺序生成最终 `.config`：

1. **基础配置**：XanMod 上游 `CONFIGS/x86_64/config`（保留 XanMod 调度、BBRv3、MGLRU、sched_ext、le9uo 等特性）
2. **Debian Cloud 通用裁剪**：`debian/config/config.cloud`（裁剪桌面/裸机外设驱动，保留 VirtIO、NVMe、Xen、Hyper-V、AWS ENA、Azure MANA 等云平台驱动）
3. **Debian Cloud amd64 裁剪**：`debian/config/amd64/config.cloud-amd64`
4. **自定义片段（可选）**：若存在 `custom.config`（或 `--custom-config` 指定路径），自动叠加在最顶层
5. **变体与打包参数**：强制设置 `CONFIG_X86_64_VERSION=3`、`LOCALVERSION="-cloud-x64v3"`，清空签名证书路径后运行 `make olddefconfig` 并校验关键项

## 快速开始

在 Debian / Ubuntu (`x86_64`) 构建机上执行：

```bash
# 首次运行：安装构建依赖并执行完整构建（默认使用 LLVM/Clang，与 XanMod 官方一致）
./build.sh --install-deps
```

常用变体示例：

```bash
# 使用 Intel oneAPI icx + Full LTO 激进优化变体（-xIVYBRIDGE -mtune=sierraforest）
./build.sh --variant ivb-srf --install-deps

# 指定 XanMod LTS 分支与 Debian trixie 配置，且跳过 -dbg 包输出
./build.sh --branch 6.18 --debian-branch debian/trixie --skip-dbg

# 禁用 DEBUG_INFO 与 BTF（编译更快、磁盘占用更小，但会禁用依赖 BTF 的特性如 sched_ext）
./build.sh --no-debug

# 改用 GCC 编译
./build.sh --gcc

# 分阶段执行（便于在 configure 后手动 menuconfig 调整）
./build.sh --step fetch
./build.sh --step configure
./build.sh --step build
```

## 输出产物

构建完成后，默认输出到 `./out/`：

- `linux-image-*.deb` / `linux-headers-*.deb` / `linux-libc-dev_*.deb`（及未开启 `--skip-dbg` / `--no-debug` 时的 `linux-image-*-dbg_*.deb`）
- `config-<kernelrelease>`：最终生效的内核 `.config`
- `build-<pkgversion>.log`：完整编译日志
- `build-manifest.txt`：源码提交哈希、分支、工具链与构建参数记录
- `SHA256SUMS`：产物校验和

在目标 Debian 主机安装：

```bash
sudo dpkg -i out/linux-image-*_amd64.deb out/linux-headers-*_amd64.deb
```

## 注意事项

- **CPU 要求**：`x86-64-v3` 仅适用于支持 AVX2 / BMI2 / FMA 等指令集的宿主机或云实例（Intel Haswell / AMD Excavator·Zen 及更新）。
- **磁盘空间**：开启 `DEBUG_INFO`（默认，BTF 所需）时编译目录约需 25–35 GB 空闲空间；使用 `--no-debug` 可降至约 10 GB。
- **ZSTD 模块压缩**：默认通过 `scripts/depmod-zstd-batch.sh` 在 `depmod` 前以单个 `zstd --filelist` 进程批量压缩所有 `.ko` 模块（默认参数 `--ultra -22 -T0`，与内核镜像压缩级别一致，且不影响 `vmlinux` 压缩）；如需自定义压缩参数，可通过仓库 Variables 或环境变量覆盖 `MODULE_ZSTD_FLAGS`。

## GitHub Actions + GitHub Pages 轻量 APT 仓库

仓库内置 `.github/workflows/build-and-publish.yml`：每天自动检测 XanMod 上游最新提交，仅在有新提交时触发多变体并行编译，自动发布 GitHub Release（仅上传 `linux-image-*.deb`），并以 **orphan 单提交强制推送**更新 `gh-pages` 静态 APT 仓库（默认每个变体保留最新 1 个内核版本以杜绝长期体积膨胀，历史版本保留在 Releases 中），同时自动生成变体元包以原生支持 `apt upgrade` 与 `apt autoremove` 清理旧内核。

接入步骤：
1. 将本仓库推送到 GitHub 公开仓库（免费 Runner 无分钟数限制）。
2. 在仓库 **Settings → Pages** 中将 Source 设为 **Deploy from a branch** → `gh-pages`（`/`）。
3. （推荐）生成用于 APT 签名的 GPG 密钥对，将导出的私钥添加到 **Settings → Secrets and variables → Actions → Secrets**：
   - `APT_GPG_PRIVATE_KEY`：`gpg --armor --export-secret-keys <KEY_ID>` 的输出
   - `APT_GPG_PASSPHRASE`：密钥口令（若无口令可留空）
4. 在 **Actions** 页面手动触发一次 **Build & Publish XanMod Cloud APT Repo** 完成首次发布。
5. 在 Debian 客户端接入：

```bash
curl -fsSL https://hexis-xti.github.io/xanmod-build/archive.key | sudo gpg --dearmor -o /etc/apt/keyrings/xanmod-cloud.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/xanmod-cloud.gpg] https://hexis-xti.github.io/xanmod-build stable main" | sudo tee /etc/apt/sources.list.d/xanmod-cloud.list
sudo apt update
# 安装默认 x64v3 基线变体元包（或改用 linux-image-xanmod-ivb-srf / linux-image-xanmod-skl-clx）
sudo apt install linux-image-xanmod-cloud-x64v3
```

安装变体元包后，后续执行 `sudo apt upgrade` 会自动升级到新内核，重启进入新内核后执行 `sudo apt autoremove` 即可自动安全清理旧版本内核。
