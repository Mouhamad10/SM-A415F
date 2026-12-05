#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# Refuse to publish a mislabeled image from the older 4.14.186 tree.
read -r VERSION PATCHLEVEL SUBLEVEL < <(awk -F' = ' '
  /^VERSION =/ {v=$2}
  /^PATCHLEVEL =/ {p=$2}
  /^SUBLEVEL =/ {s=$2}
  END {print v, p, s}
' Makefile)
KERNEL_VERSION="${VERSION}.${PATCHLEVEL}.${SUBLEVEL}"
if [[ "$KERNEL_VERSION" != "4.14.357" ]]; then
  echo "ERROR: expected kernel 4.14.357, repository Makefile reports $KERNEL_VERSION." >&2
  echo "Refusing to build an incorrectly labeled A41 image." >&2
  exit 20
fi

export ARCH=arm64
export ANDROID_MAJOR_VERSION=r
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y

# Prefer the repository toolchain when it exists; otherwise use CI-installed LLVM.
if [[ -x "$ROOT/toolchain/clang/host/linux-x86/clang-r383902/bin/clang" ]]; then
  export CC="$ROOT/toolchain/clang/host/linux-x86/clang-r383902/bin/clang"
else
  command -v clang-14 >/dev/null 2>&1 || { echo "clang-14 is required" >&2; exit 21; }
  export CC=clang-14
fi

if [[ -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-gcc" ]]; then
  export CROSS_COMPILE="$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-"
else
  command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || { echo "aarch64-linux-gnu-gcc is required" >&2; exit 22; }
  export CROSS_COMPILE=aarch64-linux-gnu-
fi

make O="$ROOT/out" a41_defconfig
make O="$ROOT/out" -j"$(nproc)" KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y
test -s "$ROOT/out/arch/arm64/boot/Image"
install -D "$ROOT/out/arch/arm64/boot/Image" "$ROOT/arch/arm64/boot/Image"
gzip -9 -n -c "$ROOT/arch/arm64/boot/Image" > "$ROOT/arch/arm64/boot/Image.gz"
