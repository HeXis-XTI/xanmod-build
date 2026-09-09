#!/usr/bin/env python3
"""Collapse a full kernel config to a QEMU guest minimum.

The XanMod baseline enables thousands of optional modules.  This helper
keeps only an explicit driver allowlist and lets Kconfig resolve all
dependencies during ``olddefconfig``.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


MODULE_KEEP_PREFIXES = (
    "VIRTIO_",
    "VHOST_",
    "KVM_",
    "NF_TABLES",
    "NFT_",
    "NF_CONNTRACK",
    "NETFILTER_",
    "IP_NF_",
    "IP6_NF_",
    "NET_SCH_",
    "TCP_CONG_",
    "ZRAM_",
    "HW_RANDOM_VIRTIO",
    "SCSI_VIRTIO",
    "ATA_PIIX",
    "PATA_ACPI",
    "ATA_GENERIC",
    "SATA_AHCI",
    "BLK_DEV_NVME",
    "NVME_",
    "BLK_DEV_DM",
    "DM_",
    "BTRFS_",
    "EXT4_",
    "SERIAL_8250",
    "CRYPTO_AES_NI_INTEL",
    "VSOCKETS",
    "VSOCKETS_",
    "VIRTIO_VSOCKETS",
    "VHOST_VSOCK",
    "MODULE_COMPRESS",
    "RD_ZSTD",
    "KERNEL_ZSTD",
    "MODULE_DECOMPRESS",
)

MODULE_KEEP_EXACT = {
    "ZRAM",
    "KFIFO",
}

MODULE_DENY_PREFIXES = (
    "VIRTIO_VFIO",
    "VIRTIO_MMIO",
    "VIRTIO_DMA_SHARED_BUFFER",
    "VIRTIO_RTC",
    "VIRTIO_DEBUG",
    "VIRTIO_TEST",
    "VIRTIO_MEM",
    "VIRTIO_PMEM",
    "VIRTIO_FS",
    "VIRTIO_INPUT",
    "VIRTIO_VDPA",
    "VIRTIO_IOMMU",
)

Y_DENY_EXACT = {
    "ETHERNET",
    "XEN",
    "HYPERV",
    "VFIO",
    "DRM",
    "FB",
    "SOUND",
    "SND",
    "USB_SUPPORT",
    "HID",
    "INPUT",
    "BT",
    "WLAN",
    "NFC",
    "CAN",
    "MMC",
    "MTD",
    "CPU_FREQ",
    "THERMAL",
    "HWMON",
    "WATCHDOG",
    "I2C",
    "GPIO",
    "REGULATOR",
    "LEDS",
    "BACKLIGHT",
    "VIDEO",
    "MEDIA_SUPPORT",
    "STAGING",
    "INFINIBAND",
    "RDMA",
    "RFKILL",
    "CFG80211",
    "MAC80211",
    "IEEE802154",
    "9P_FS",
    "NET_9P",
    "VIRTIO_FS",
    "VIRTIO_PMEM",
    "VIRTIO_MEM",
    "VIRTIO_VDPA",
    "VIRTIO_MMIO",
    "VIRTIO_INPUT",
    "VIRTIO_IOMMU",
    "BT_VIRTIO",
    "VIRTIO_DEBUG",
}

Y_DENY_PREFIXES = (
    "INPUT_",
    "USB_",
    "HID_",
    "BT_",
    "WLAN_",
    "NFC_",
    "CAN_",
    "MMC_",
    "MTD_",
    "XEN_",
    "HYPERV_",
    "VFIO_",
    "DRM_",
    "FB_",
    "SND_",
    "CPU_FREQ_",
    "THERMAL_",
    "HWMON_",
    "WATCHDOG_",
    "I2C_",
    "GPIO_",
    "REGULATOR_",
    "LEDS_",
    "BACKLIGHT_",
    "VIDEO_",
    "MEDIA_",
    "STAGING_",
    "CFG80211_",
    "MAC80211_",
    "IEEE802154_",
    "RFKILL_",
    "FIREWIRE_",
    "NET_VENDOR_",
)


def parse_line(line: str) -> tuple[str, str] | None:
    line = line.strip()
    if line.startswith("# CONFIG_") and line.endswith(" is not set"):
        return line[len("# CONFIG_") : -len(" is not set")], "n"
    if line.startswith("CONFIG_"):
        match = re.match(r"^CONFIG_([A-Za-z0-9_]+)=(.+)$", line)
        if match:
            return match.group(1), match.group(2)
    return None


def read_config(path: Path) -> tuple[list[str], dict[str, str]]:
    order: list[str] = []
    values: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        parsed = parse_line(raw)
        if parsed is None:
            continue
        name, value = parsed
        if name not in values:
            order.append(name)
        values[name] = value
    return order, values


def format_line(name: str, value: str) -> str:
    if value == "n":
        return f"# CONFIG_{name} is not set"
    return f"CONFIG_{name}={value}"


def should_keep_module(name: str) -> bool:
    if any(name.startswith(prefix) for prefix in MODULE_DENY_PREFIXES):
        return False
    return name in MODULE_KEEP_EXACT or any(
        name.startswith(prefix) for prefix in MODULE_KEEP_PREFIXES
    )


def should_disable_builtin(name: str) -> bool:
    return name in Y_DENY_EXACT or any(
        name.startswith(prefix) for prefix in Y_DENY_PREFIXES
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True, type=Path)
    parser.add_argument("--fragment", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    order, base = read_config(args.base)
    frag_order, fragment = read_config(args.fragment)
    merged: dict[str, str] = {}

    for name in order:
        value = base[name]
        if value == "m" and not should_keep_module(name):
            merged[name] = "n"
        elif value == "y" and should_disable_builtin(name):
            merged[name] = "n"
        else:
            merged[name] = value

    for name in frag_order:
        merged[name] = fragment[name]

    output_order = order + [name for name in frag_order if name not in order]
    lines = [format_line(name, merged[name]) for name in output_order]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
