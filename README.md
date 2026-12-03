# XanMod Cloud x86-64-v3 构建脚本

用于拉取最新 [XanMod Linux](https://gitlab.com/xanmod/linux) 源码，叠加 [Debian 内核](https://salsa.debian.org/kernel-team/linux) 的 `cloud-amd64` flavor 配置，并构建 `x86-64-v3`（Haswell / Zen 及更新架构）变体的 Debian (`.deb`) 内核包。

## 目录结构

```text
.
├── build.sh                    # 一键构建主入口（支持分阶段执行与命令行覆盖）
├── config.env                  # 默认构建配置
├── scripts/
│   ├── common.sh               # 公共日志、分支解析与工具链辅助函数
│   ├── 00-install-deps.sh      # 安装/检查 Debian/Ubuntu 构建依赖
│   ├── 01-fetch-sources.sh     # 浅克隆最新 XanMod 源码 + 稀疏克隆 Debian debian/config
│   ├── 02-configure.sh         # 合并配置、强制 x86-64-v3 并执行 olddefconfig 与校验
│   └── 03-build.sh             # 使用 bindeb-pkg 编译打包并输出校验清单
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
