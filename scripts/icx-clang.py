#!/usr/bin/env python3
"""Run Intel's icx as the clang-based compiler the kernel build expects.

The kernel Makefile loads scripts/Makefile.clang only when the first line of
``$(CC) --version`` contains "clang".  icx is LLVM based and answers every other
compiler probe the way clang does, but its version banner does not mention
clang, so the kernel would skip that file.  Rewriting that one line removes the
need to patch the kernel source.

The instruction set of a build comes from the environment, not from code in
this repository:

* ``XANMOD_CC_ARCH`` replaces the value of the ``-march=`` option that the
  kernel passes (``-xIVYBRIDGE``, ``-march=znver2``, ...).  Replacing the flag in
  place keeps the position the kernel chose for it, so its own ``-mno-sse ...``
  policy and its per-file overrides keep working.
* ``XANMOD_CC_TUNE`` is appended to every invocation.

Variants are therefore a workflow matrix entry.  Anything else this build has
to tell icx about the kernel lives in ``TRANSLATIONS`` and ``COMMON`` below.
Set ``XANMOD_CC_LOG`` to a path to append every command line to it.
"""

import os
import subprocess
import sys

# icx's driver rejects the option that arch/x86/Makefile passes while
# CONFIG_MITIGATION_RETHUNK is enabled, although the bundled LLVM frontend
# implements it: the driver only warns (#10430) and compiles without return
# thunks, so the configured mitigation would be silently absent.  Hand the
# option to the frontend explicitly instead.
TRANSLATIONS = {
    "-mfunction-return=thunk-extern": ("-Xclang", "-mfunction-return=thunk-extern"),
}

# Needed on every invocation: without -no-intel-lib=libirc, icx lowers
# memcpy()/memset() to Intel's runtime library, which the kernel does not link
# against, and Kbuild turns the resulting driver warnings into errors
# (scripts/Makefile.clang asks for that).
COMMON = (
    "-no-intel-lib=libirc",
    "-diag-disable=10430",
    "-Wno-unused-command-line-argument",
)

# Invocations that only ask the compiler a question run unchanged, otherwise a
# probe could report on options that the probed feature never sees.
QUERY_FLAGS = (
    "--version", "-dumpversion", "-dumpmachine", "-dumpspecs", "-print-", "-###",
)

# arch/x86/boot compiles 16-bit code with -march=i386; the variant flags
# describe a 64-bit target and must not touch it.
NON_64BIT_FLAGS = ("-m16", "-m32")


def find_real_compiler() -> str:
    override = os.environ.get("ICX_REAL")
    if override:
        return override
    wrapper = os.path.realpath(__file__)
    for directory in os.environ.get("PATH", "").split(os.pathsep):
        candidate = os.path.join(directory, "icx")
        if os.access(candidate, os.X_OK) and os.path.realpath(candidate) != wrapper:
            return candidate
    raise SystemExit("error: icx is not in PATH; set ICX_REAL to its location")


def report_version(real: str, args: list[str]) -> int:
    result = subprocess.run(
        [real, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False
    )
    lines = result.stdout.decode("utf-8", errors="replace").splitlines()
    if lines and "clang" not in lines[0]:
        lines[0] += " (clang-based)"
    sys.stdout.write("\n".join(lines) + "\n")
    return result.returncode


def customize(args: list[str]) -> list[str]:
    arch = os.environ.get("XANMOD_CC_ARCH", "").split()
    if any(arg in NON_64BIT_FLAGS for arg in args):
        arch = []

    customized = []
    for arg in args:
        if arch and arg.startswith("-march="):
            customized.extend(arch)
        else:
            customized.extend(TRANSLATIONS.get(arg, (arg,)))
    customized.extend(os.environ.get("XANMOD_CC_TUNE", "").split())
    customized.extend(COMMON)
    return customized


def main(argv: list[str]) -> int:
    args = argv[1:]
    real = find_real_compiler()
    if "--version" in args:
        return report_version(real, args)
    if any(arg.startswith(QUERY_FLAGS) for arg in args):
        os.execv(real, [real, *args])

    args = customize(args)
    if log_path := os.environ.get("XANMOD_CC_LOG"):
        with open(log_path, "a", encoding="utf-8") as handle:
            handle.write(" ".join(args) + "\n")
    os.execv(real, [real, *args])
    return 1  # unreachable: execv only returns when it fails


if __name__ == "__main__":
    sys.exit(main(sys.argv))
