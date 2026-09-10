#!/usr/bin/env python3
"""Resolve and compose the Debian cloud kernel configuration.

The kernel configuration is maintained by Debian, not by this repository.
Every Debian kernel source package ships the configuration fragments
(``debian/config/...``), the tool that merges them (``debian/bin/kconfig.py``)
and ``debian/rules.gen``, which records the fragment list of every flavour.

This helper resolves the newest source version whose upstream part matches the
XanMod base version from the suite's Sources index, verifies the checksum that
the index publishes for that package, extracts the packaging files, reads the
fragment list for the requested flavour and merges the fragments together with
our overlay using Debian's own merge tool.
"""

from __future__ import annotations

import argparse
import hashlib
import lzma
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path

USER_AGENT = "xanmod-build/1.0 (kernel config resolver)"
RETRIES = 3
TIMEOUT = 120

# The source package also carries patches, documentation and templates.  Only
# the packaging state that describes the configuration is needed.
MEMBERS = (
    "debian/config/",
    "debian/lib/",
    "debian/bin/kconfig.py",
    "debian/rules.gen",
)


def fetch(url: str) -> bytes:
    last_error: Exception | None = None
    for attempt in range(1, RETRIES + 1):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
                return response.read()
        except Exception as error:  # noqa: BLE001 - reported after the last attempt
            last_error = error
            print(f"warning: {url}: attempt {attempt}/{RETRIES} failed: {error}", file=sys.stderr)
    raise SystemExit(f"error: cannot download {url}: {last_error}")


def parse_stanzas(text: str) -> list[dict[str, list[str]]]:
    """Parse an RFC822-style Debian index into stanzas of field -> lines."""
    stanzas: list[dict[str, list[str]]] = []
    stanza: dict[str, list[str]] = {}
    field = ""
    for line in text.splitlines():
        if not line.strip():
            if stanza:
                stanzas.append(stanza)
                stanza = {}
            field = ""
        elif line[0] in " \t":
            stanza.setdefault(field, []).append(line.strip())
        else:
            field, _, value = line.partition(":")
            stanza[field] = [value.strip()]
    if stanza:
        stanzas.append(stanza)
    return stanzas


def debian_version_gt(left: str, right: str) -> bool:
    """Compare Debian versions with dpkg, the reference implementation."""
    try:
        result = subprocess.run(
            ["dpkg", "--compare-versions", left, "gt", right], check=False
        )
    except FileNotFoundError:
        raise SystemExit("error: dpkg is required to compare Debian versions") from None
    return result.returncode == 0


def select_source(stanzas: list[dict[str, list[str]]], upstream: str) -> dict[str, list[str]]:
    candidates = [
        stanza
        for stanza in stanzas
        if stanza.get("Package") == ["linux"]
        and stanza["Version"][0].split("-")[0] == upstream
    ]
    if not candidates:
        versions = sorted(
            stanza["Version"][0]
            for stanza in stanzas
            if stanza.get("Package") == ["linux"]
        )
        raise SystemExit(
            f"error: no Debian kernel source for upstream {upstream}; available: "
            f"{', '.join(versions) or 'none'}"
        )
    best = candidates[0]
    for candidate in candidates[1:]:
        if debian_version_gt(candidate["Version"][0], best["Version"][0]):
            best = candidate
    return best


def select_debian_tarball(stanza: dict[str, list[str]]) -> tuple[str, int, str]:
    for entry in stanza.get("Checksums-Sha256", []):
        fields = entry.split()
        if len(fields) == 3 and fields[2].endswith(".debian.tar.xz"):
            return fields[2], int(fields[1]), fields[0]
    raise SystemExit(f"error: no debian.tar.xz listed for {stanza['Version'][0]}")


def extract(source: Path, root: Path) -> None:
    def wanted(member: tarfile.TarInfo) -> bool:
        return any(
            member.name == prefix or member.name.startswith(prefix) for prefix in MEMBERS
        )

    with tarfile.open(source, "r:xz") as archive:
        members = [member for member in archive.getmembers() if wanted(member)]
        if not members:
            raise SystemExit(f"error: {source} contains no packaging configuration")
        kwargs = {"filter": "data"} if sys.version_info >= (3, 12) else {}
        archive.extractall(root, members=members, **kwargs)


def flavour_fragments(rules_gen: Path, flavour: str) -> list[str]:
    """Read the fragment list that Debian's own build uses for this flavour."""
    lists = {
        match.group(1)
        for line in rules_gen.read_text(encoding="utf-8").splitlines()
        if f"FLAVOUR='{flavour}'" in line
        if (match := re.search(r"KCONFIG='([^']*)'", line))
    }
    if not lists:
        raise SystemExit(
            f"error: {rules_gen} does not describe flavour '{flavour}'; "
            "the Debian packaging layout changed and needs a human"
        )
    if len(lists) > 1:
        raise SystemExit(
            f"error: {rules_gen} lists conflicting fragment sets for '{flavour}': "
            f"{sorted(lists)}"
        )
    return lists.pop().split()


def resolve(root: Path, fragments: list[str]) -> list[Path]:
    paths = []
    for fragment in fragments:
        path = root / fragment
        if Path(fragment).is_absolute() or ".." in Path(fragment).parts:
            raise SystemExit(f"error: refusing path outside the source tree: {fragment}")
        if not path.is_file():
            raise SystemExit(f"error: {fragment} is missing from the source package")
        paths.append(path)
    return paths


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--kernel-version", required=True, metavar="X.Y.Z",
                        help="upstream kernel version to match, e.g. 7.2.3")
    parser.add_argument("--flavour", default="cloud-amd64",
                        help="Debian flavour to compose (default: cloud-amd64)")
    parser.add_argument("--suite", default="experimental",
                        help="Debian suite holding the source package")
    parser.add_argument("--mirror", default="https://deb.debian.org/debian",
                        help="Debian mirror to fetch from")
    parser.add_argument("--overlay", type=Path,
                        help="fragment merged on top of the Debian configuration")
    parser.add_argument("--output", type=Path, required=True,
                        help="path written for the composed configuration")
    parser.add_argument("--provenance", type=Path,
                        help="path written for the resolved source details")
    parser.add_argument("--build-salt",
                        help="value for CONFIG_BUILD_SALT, as Debian's build sets it")
    parser.add_argument("--keep-work-dir", action="store_true",
                        help="keep the extracted source package for inspection")
    args = parser.parse_args()

    work_dir = Path(tempfile.mkdtemp(prefix="debian-cloud-config.", dir=os.environ.get("TMPDIR")))
    try:
        print(f"==> Reading {args.mirror} (suite {args.suite})")
        index = fetch(f"{args.mirror}/dists/{args.suite}/main/source/Sources.xz")
        stanzas = parse_stanzas(lzma.decompress(index).decode("utf-8", errors="replace"))
        stanza = select_source(stanzas, args.kernel_version)
        version = stanza["Version"][0]
        directory = stanza["Directory"][0]
        filename, size, checksum = select_debian_tarball(stanza)
        url = f"{args.mirror}/{directory}/{filename}"
        print(f"==> Debian kernel source {version} ({args.suite})")

        tarball = work_dir / filename
        data = fetch(url)
        if len(data) != size:
            raise SystemExit(f"error: {filename}: expected {size} bytes, got {len(data)}")
        if hashlib.sha256(data).hexdigest() != checksum:
            raise SystemExit(f"error: {filename}: sha256 does not match the Sources index")
        tarball.write_bytes(data)

        root = work_dir / "source"
        root.mkdir()
        extract(tarball, root)

        fragments = flavour_fragments(root / "debian/rules.gen", args.flavour)
        paths = resolve(root, fragments)
        print(f"==> Flavour {args.flavour}: {' '.join(fragments)}")

        command = [
            sys.executable,
            str(root / "debian/bin/kconfig.py"),
            str(args.output.resolve()),
            *(str(path) for path in paths),
        ]
        if args.overlay:
            command.append(str(args.overlay.resolve()))
        if args.build_salt:
            command += ["-o", f'BUILD_SALT="{args.build_salt}"']

        environment = dict(os.environ, PYTHONPATH=str(root / "debian/lib/python"))
        args.output.parent.mkdir(parents=True, exist_ok=True)
        if subprocess.run(command, cwd=root, env=environment, check=False).returncode != 0:
            raise SystemExit("error: debian/bin/kconfig.py failed to merge the fragments")

        if args.provenance:
            args.provenance.parent.mkdir(parents=True, exist_ok=True)
            args.provenance.write_text(
                f"debian_suite={args.suite}\n"
                f"debian_source_version={version}\n"
                f"debian_source_file={filename}\n"
                f"debian_source_sha256={checksum}\n"
                f"debian_flavour={args.flavour}\n"
                f"debian_fragments={' '.join(fragments)}\n"
                f"overlay={args.overlay or ''}\n"
                f"overlay_sha256={sha256(args.overlay) if args.overlay else ''}\n",
                encoding="utf-8",
            )
        return 0
    finally:
        if args.keep_work_dir:
            print(f"==> Keeping {work_dir}")
        else:
            shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
