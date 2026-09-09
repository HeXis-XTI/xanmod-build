# XanMod QEMU kernel build

This repository builds a minimal XanMod kernel for generic QEMU/libvirt guests
with the Intel oneAPI compiler, packages it as a Debian image, and publishes a
signed apt repository through GitHub Pages.

## Variants

| Variant | Purpose | Architecture flags |
|---|---|---|
| `ivb` | Ivy Bridge guest | `-xIVYBRIDGE` |
| `csl` | Cascade Lake guest | `-xCASCADELAKE` |
| `srf` | Sierra Forest scheduling on Ivy Bridge ISA | `-xIVYBRIDGE -mtune=sierraforest` |

The first release does not build `zen2`; its AMD compiler workaround is intentionally
deferred.

## Workflow

Push a `v*` tag or run `workflow_dispatch` in GitHub. The workflow fetches the
pinned XanMod tag `7.2.3-xanmod1`, applies the local Kbuild transformation, builds
all three variants, and deploys the apt repository to GitHub Pages.

The `scripts/prepare-kernel.sh` step replaces the conditional clang include in the
upstream `Makefile` with an unconditional `include scripts/Makefile.clang`. It is a
deterministic script, not a separate patch file, and fails fast if the upstream
block changes. It also switches the `lib/test_fortify` build-time log rule from
`if_changed_dep` to `if_changed`, because icx does not leave the dependency file
that fixdep expects for that self-test; FORTIFY_SOURCE itself remains enabled.

The compiler flags also pass `-no-intel-lib=libirc`. Without it, icx lowers
`memcpy()`/`memset()` to its private `_intel_fast_memcpy`/`_intel_fast_memset`
runtime symbols, which are absent from the kernel and make `modpost` reject the
modules. Restricting libirc keeps the kernel's own implementations in use.
The libirc option is driver-level, so some compile-only rules report it as
unused; `-Wno-unused-command-line-argument` prevents Kbuild's warning-as-error
setting from turning that diagnostic into a build failure.
The icx driver rejects `-mfunction-return=thunk-extern`, although its bundled
LLVM frontend supports it. Since Kconfig only checks the driver exit status,
the build passes the same switch through `-Xclang` to ensure the configured
`MITIGATION_RETHUNK` is actually applied.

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
bash scripts/prepare-kernel.sh /tmp/xanmod-kernel
bash scripts/build-variant.sh \
  --kernel /tmp/xanmod-kernel \
  --variant ivb \
  --arch -xIVYBRIDGE \
  --tune '' \
  --artifacts ./out
```
