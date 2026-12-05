#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# Build the patched kernel after the included 4.14.357 LTS backport series is applied.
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
  export CC="$ROOT/toolchain/clang/host/linux-x86/clang-r383902/bin/clang"
else
  command -v clang-14 >/dev/null 2>&1 || { echo "clang-14 is required" >&2; exit 21; }
  export CC="clang-14 -integrated-as"
fi

if [[ -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-gcc" && -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-ld" && -x "$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-as" ]]; then
  export CROSS_COMPILE="$ROOT/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-"
  export LD="${CROSS_COMPILE}ld"
  export AS="${CROSS_COMPILE}as"
else
  command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || command -v aarch64-linux-gnu-gcc-13 >/dev/null 2>&1 || { echo "AArch64 cross GCC is required" >&2; exit 22; }
  export CROSS_COMPILE=aarch64-linux-gnu-
  export LD=aarch64-linux-gnu-ld
  export AS=aarch64-linux-gnu-as
fi

# Linux 4.14 Kbuild forces Clang's external assembler. Point Clang at the
# AArch64 GNU assembler rather than the host /usr/bin/as.
CROSS_BIN="$(dirname "$(command -v aarch64-linux-gnu-as)")"
TOOLCHAIN_DIR="$ROOT/out/aarch64-binutils"
mkdir -p "$TOOLCHAIN_DIR"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-as" "$TOOLCHAIN_DIR/as"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-elfedit" "$TOOLCHAIN_DIR/aarch64-linux-gnu-elfedit"
export PATH="$TOOLCHAIN_DIR:$PATH"

echo "Target compiler: $CC; cross linker: $LD; cross assembler: $AS; Clang prefix: $TOOLCHAIN_DIR"
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= a41_defconfig
# The legacy 4.14 Kbuild compiler probe rejects the strong stack protector with this CI Clang.
# Disable only STRONG; retain the regular stack protector if supported by the selected compiler.
"$ROOT/scripts/config" --file "$ROOT/out/.config" --disable CC_STACKPROTECTOR_STRONG
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= olddefconfig
make O="$ROOT/out" ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC=gcc LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= V=1 -j"$(nproc)" KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y
test -s "$ROOT/out/arch/arm64/boot/Image"
file "$ROOT/out/arch/arm64/boot/Image"
sha256sum "$ROOT/out/arch/arm64/boot/Image" | tee "$ROOT/out/Image.sha256"
