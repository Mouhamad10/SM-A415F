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

command -v clang-14 >/dev/null 2>&1 || { echo "clang-14 is required" >&2; exit 21; }
command -v aarch64-linux-gnu-as >/dev/null 2>&1 || { echo "AArch64 binutils are required" >&2; exit 22; }
command -v aarch64-linux-gnu-ld >/dev/null 2>&1 || { echo "AArch64 linker is required" >&2; exit 23; }

export ARCH=arm64
export ANDROID_MAJOR_VERSION=r
export CC=clang-14
export CROSS_COMPILE=aarch64-linux-gnu-
export LD=aarch64-linux-gnu-ld
export AS=aarch64-linux-gnu-as
export HOSTCC=gcc
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y

echo "Kernel: $KERNEL_VERSION"
echo "Compiler: $(clang-14 --version | head -n1)"
echo "Assembler: $(aarch64-linux-gnu-as --version | head -n1)"
echo "Linker: $(aarch64-linux-gnu-ld --version | head -n1)"

make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" a41_defconfig
scripts/config --file out/.config --disable CC_STACKPROTECTOR_STRONG
make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" olddefconfig

# Restore vendor headers removed by the imported LTS patch series.
BASE_COMMIT="$(git rev-parse HEAD~8)"
for header in include/linux/defex.h include/linux/mfd/slsi/s2mu106/s2mu106.h; do
  if [[ ! -s "$header" ]]; then
    mkdir -p "$(dirname "$header")"
    git show "$BASE_COMMIT:$header" > "$header"
  fi
done

# Keep the vendor mount layout conditional; only rewrite the member access
# when this configuration uses the pointer-based KDP_NS representation.
if grep -Eq '^CONFIG_(KDP_NS|RUSTUH_KDP_NS)=y' out/.config; then
  sed -i 's/child->mnt\.mnt_flags/child->mnt->mnt_flags/g' fs/namespace.c
fi

make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" V=1 -j"$(nproc)" KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y

IMAGE=out/arch/arm64/boot/Image
test -s "$IMAGE"
file "$IMAGE"
sha256sum "$IMAGE" | tee out/Image.sha256
