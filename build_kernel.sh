#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

read -r VERSION PATCHLEVEL SUBLEVEL < <(awk -F' = ' '
  /^VERSION =/ {v=$2}
  /^PATCHLEVEL =/ {p=$2}
  /^SUBLEVEL =/ {s=$2}
  END {print v, p, s}
' Makefile)
KERNEL_VERSION="${VERSION}.${PATCHLEVEL}.${SUBLEVEL}"
if [[ "$KERNEL_VERSION" != "4.14.357" ]]; then
  echo "ERROR: expected source version 4.14.357, found $KERNEL_VERSION." >&2
  exit 20
fi
echo "Building actual kernel source version: $KERNEL_VERSION"

export ARCH=arm64
export ANDROID_MAJOR_VERSION=r
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y

if [[ -x "$ROOT/toolchain/clang/host/linux-x86/clang-r383902/bin/clang" ]]; then
  export CC="$ROOT/toolchain/clang/host/linux-x86/clang-r383902/bin/clang -no-integrated-as"
else
  command -v clang-14 >/dev/null 2>&1 || { echo "clang-14 is required" >&2; exit 21; }
  export CC="clang-14 -no-integrated-as"
fi

if [[ -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-gcc" && -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-ld" && -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-as" ]]; then
  export CROSS_COMPILE="$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-"
  export LD="${CROSS_COMPILE}ld"
  export AS="${CROSS_COMPILE}as"
else
  command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || { echo "AArch64 cross GCC is required" >&2; exit 22; }
  export CROSS_COMPILE=aarch64-linux-gnu-
  export LD=aarch64-linux-gnu-ld
  export AS=aarch64-linux-gnu-as
fi

# Linux 4.14 Kbuild forces Clang's external assembler. Route its prefix to
# the installed AArch64 binutils instead of the host x86 assembler.
CROSS_BIN="$(dirname "$(command -v aarch64-linux-gnu-as)")"
TOOLCHAIN_DIR="$ROOT/out/aarch64-binutils"
mkdir -p "$TOOLCHAIN_DIR"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-as" "$TOOLCHAIN_DIR/as"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-elfedit" "$TOOLCHAIN_DIR/aarch64-linux-gnu-elfedit"

echo "Target compiler: $CC; cross linker: $LD; cross assembler: $AS; Clang prefix: $TOOLCHAIN_DIR"
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= a41_defconfig
"$ROOT/scripts/config" --file "$ROOT/out/.config" --disable CC_STACKPROTECTOR_STRONG
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= olddefconfig
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= V=1 -j"$(nproc)" KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y

IMAGE="$ROOT/out/arch/arm64/boot/Image"
test -s "$IMAGE"
file "$IMAGE"
sha256sum "$IMAGE" | tee "$ROOT/out/Image.sha256"
