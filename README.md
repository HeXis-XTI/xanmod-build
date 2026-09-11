# XanMod QEMU kernel build

This repository builds a minimal XanMod kernel for generic QEMU/libvirt guests
with the Intel oneAPI compiler, packages it as a Debian image, and publishes a
signed apt repository through GitHub Pages.

## Variants

| Variant | Purpose | Architecture flags |
|---|---|---|
| `ivb` | Ivy Bridge guest | `-xIVYBRIDGE -mtune=ivybridge` |
| `csl` | Cascade Lake guest | `-xCASCADELAKE -mtune=cascadelake` |
| `srf-ivb` | Sierra Forest scheduling on Ivy Bridge ISA | `-xIVYBRIDGE -mtune=sierraforest` |

The first release does not build `zen2`; its AMD compiler workaround is intentionally
deferred.

## Kernel configuration

The configuration is maintained by Debian, not by this repository.
`scripts/debian-cloud-config.py` resolves the Debian kernel source version whose
upstream part matches `KERNEL_TAG` from the source index of the suite, verifies
the checksum the index publishes for that package, reads the fragment list of
the `cloud-amd64` flavour out of `debian/rules.gen`, and merges the fragments
with Debian's own `debian/bin/kconfig.py`.  `configs/debian-cloud.overlay` holds
the few changes that are specific to this build: no 32-bit emulation and no
16-bit segments, no CPU mitigations, no debug information (the targets have
little disk space), ThinLTO, and the compression of both the initramfs and the
modules, which are pinned to xz so a change of the upstream defaults cannot
turn compression off or switch the algorithm.

None of the composition is hard-coded here.  The fragment list comes from the
source package, and the merge tool ships with the fragments it consumes, so a
new Debian packaging layout arrives with the next `KERNEL_TAG` bump instead of
silently changing what we build.  If the resolver finds no source version for
our kernel or no fragment list for the flavour, the build stops and needs a
human.

`scripts/build-variant.sh` also asserts the resulting configuration, so a
silent change of the base cannot drop guest support, the Btrfs root filesystem
or the storage drivers, disable LTO or change the pinned compression settings.
Every build records what it used in
`manifest-<variant>.txt` (`debian_source_version`, `debian_source_sha256`,
`overlay_sha256`, ...), and the published repository keeps those manifests in
`manifests/` next to the packages they describe.

## Workflow

Push a `v*` tag or run `workflow_dispatch` in GitHub. The workflow fetches the
pinned XanMod tag `7.2.3-xanmod1`, composes the configuration for each variant
from the Debian sources, builds all three variants, and deploys the apt
repository to GitHub Pages. Nothing in the kernel tree is patched.

Variants differ only in the instruction set they are compiled for, so all of
that lives in `scripts/icx-clang.py`, which is used as `CC`. It

* rewrites the first line of `--version` so the kernel Makefile loads
  `scripts/Makefile.clang`, which icx's own version banner would not trigger;
* replaces the value of the kernel's `-march=` option with `XANMOD_CC_ARCH`,
  keeping the position the kernel chose for it, so the kernel's `-mno-sse ...`
  policy and its per-file overrides keep working;
* removes the `-mtune` options the kernel passes and appends `XANMOD_CC_TUNE`
  instead, so the variant's scheduling model is the only one in effect;
* raises every command whose effective optimization level is `-Os`, `-O2` or
  `-O3` to `-O3` with icx's `-fintel-advanced-optim` and
  `-floopopt-pipeline=full` (passed through `-Xclang`).  Commands that ask for
  another level, `-O0` for the fault injection tests for instance, are left
  alone;
* translates the `-flto`/`-flto=` options of `CONFIG_LTO_CLANG` into icx's
  `-ipo`, keeping the objects as LLVM bitcode for `ld.lld`'s ThinLTO pipeline;
* translates the options icx's driver rejects: it only warns (#10430) and
  compiles without `-mfunction-return=thunk-extern`, so the wrapper hands that
  option to the LLVM frontend as `-Xclang -mfunction-return=thunk-extern` and
  the configured `MITIGATION_RETHUNK` is real;
* adds `-no-intel-lib=libirc`. Without it, icx lowers `memcpy()`/`memset()` to
  its private `_intel_fast_memcpy`/`_intel_fast_memset` runtime symbols, which
  are absent from the kernel and make `modpost` reject the modules. The libirc
  option is driver-level, so some compile-only rules report it as unused;
  `-Wno-unused-command-line-argument` keeps Kbuild's warning-as-error setting
  from turning that into a build failure.

The workflow matrix holds the two flags per variant: `arch` becomes
`XANMOD_CC_ARCH` (`-xIVYBRIDGE`, `-xCASCADELAKE`, or `-march=znver2`) and `tune`
becomes `XANMOD_CC_TUNE` (`-mtune=ivybridge`, `-mtune=cascadelake` or
`-mtune=sierraforest`); every variant sets both.

## Client setup

After the first successful publish:

```sh
curl -fsSL https://hexis-ys.github.io/xanmod-build/apt-key.asc \
  | sudo gpg --dearmor -o /etc/apt/keyrings/xanmod.gpg
echo 'deb [signed-by=/etc/apt/keyrings/xanmod.gpg] https://hexis-ys.github.io/xanmod-build/ stable main' \
  | sudo tee /etc/apt/sources.list.d/xanmod.list > /dev/null
sudo apt-get update
sudo apt-get install linux-image-7.2.3-ivb-xanmod1
```

## GitHub settings

1. Enable Pages and select **GitHub Actions** as the source.
2. Add the armored private key to `APT_SIGNING_KEY`.
3. Optionally add the key fingerprint to `APT_SIGNING_KEY_ID` and, if the key is
   passphrase-protected, `APT_SIGNING_PASSPHRASE`.

## Local build prerequisites

Install the Intel oneAPI compiler, `initramfs-tools`, `dpkg-dev`, `debhelper`,
`libdw-dev`, `libelf-dev`, `libssl-dev`, and the usual kernel build
dependencies. Then run:

```sh
git clone --depth 1 --branch 7.2.3-xanmod1 \
  https://gitlab.com/xanmod/linux.git /tmp/xanmod-kernel
XANMOD_CC_ARCH=-xIVYBRIDGE XANMOD_CC_TUNE=-mtune=ivybridge \
  bash scripts/build-variant.sh \
  --kernel /tmp/xanmod-kernel \
  --variant ivb \
  --artifacts ./out
```
