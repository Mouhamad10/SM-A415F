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
export CC="clang-14 -no-integrated-as"
export CROSS_COMPILE=aarch64-linux-gnu-
export LD=aarch64-linux-gnu-ld
export AS=aarch64-linux-gnu-as
export HOSTCC=gcc
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y

# Route Clang's external assembler to the AArch64 GNU binutils for both C
# inline assembly and the VDSO .S files (never the host x86 assembler).
CROSS_BIN="$(dirname "$(command -v aarch64-linux-gnu-as)")"
TOOLCHAIN_DIR="$ROOT/out/aarch64-binutils"
mkdir -p "$TOOLCHAIN_DIR"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-as" "$TOOLCHAIN_DIR/as"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-elfedit" "$TOOLCHAIN_DIR/aarch64-linux-gnu-elfedit"
export GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/"
export GCC_TOOLCHAIN=

CROSS_BIN="$(dirname "$(command -v aarch64-linux-gnu-as)")"
TOOLCHAIN_DIR="$ROOT/out/aarch64-binutils"
mkdir -p "$TOOLCHAIN_DIR"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-as" "$TOOLCHAIN_DIR/as"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-elfedit" "$TOOLCHAIN_DIR/aarch64-linux-gnu-elfedit"

# Force Clang's external assembler to use AArch64 GNU as, not host /usr/bin/as.
CROSS_BIN="$(dirname "$(command -v aarch64-linux-gnu-as)")"
TOOLCHAIN_DIR="$ROOT/out/aarch64-binutils"
mkdir -p "$TOOLCHAIN_DIR"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-as" "$TOOLCHAIN_DIR/as"
ln -sf "$CROSS_BIN/aarch64-linux-gnu-elfedit" "$TOOLCHAIN_DIR/aarch64-linux-gnu-elfedit"

echo "Kernel: $KERNEL_VERSION"
echo "Compiler: $(clang-14 --version | head -n1)"
echo "Assembler: $(aarch64-linux-gnu-as --version | head -n1)"
echo "Linker: $(aarch64-linux-gnu-ld --version | head -n1)"
echo "Clang external assembler prefix: $TOOLCHAIN_DIR"

make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= a41_defconfig
scripts/config --file out/.config --disable CC_STACKPROTECTOR_STRONG
make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= olddefconfig

# Restore vendor headers removed by the imported LTS patch series.
BASE_COMMIT="$(git rev-parse HEAD~8)"
for header in include/linux/defex.h include/linux/mfd/slsi/s2mu106/s2mu106.h; do
  if [[ ! -s "$header" ]]; then
    mkdir -p "$(dirname "$header")"
    git show "$BASE_COMMIT:$header" > "$header"
  fi
done

# Reconcile ALSA with the vmalloc API after the imported LTS series.
# Newer kernels removed the explicit pgprot argument; PAGE_KERNEL is default.
python3 - <<'PY'
from pathlib import Path
import re
vh = Path("include/linux/vmalloc.h").read_text()
pcm = Path("sound/core/pcm_memory.c")
src = pcm.read_text()
decl = re.search(r"extern\s+void\s*\*__vmalloc\s*\(([^;]+)\);", vh, re.S)
if not decl:
    raise SystemExit("cannot determine __vmalloc declaration")
args = [x.strip() for x in decl.group(1).replace("\n", " ").split(",")]
old = "runtime->dma_area = __vmalloc(size, gfp_flags, PAGE_KERNEL);"
new = "runtime->dma_area = __vmalloc(size, gfp_flags);"
if len(args) == 2 and old in src:
    src = src.replace(old, new, 1)
    pcm.write_text(src)
elif len(args) == 3 and old in src:
    pass
elif len(args) == 2 and new in src:
    pass
else:
    raise SystemExit(f"unexpected __vmalloc API/call mismatch: declaration has {len(args)} args")
print(f"ALSA __vmalloc compatibility verified: declaration has {len(args)} args")
PY

# GNU binutils 2.38 rejects the comma-separated optional argument form
# used by this legacy vDSO macro. Normalize only this macro to GAS syntax.
python3 - <<'PY'
from pathlib import Path
p = Path("arch/arm64/kernel/vdso/gettimeofday.S")
s = p.read_text()
s = s.replace(".macro clock_gettime_return, shift=0", ".macro clock_gettime_return shift=0")
s = s.replace("clock_gettime_return, shift=1", "clock_gettime_return shift=1")
p.write_text(s)
if ".macro clock_gettime_return shift=0" not in s:
    raise SystemExit("vDSO macro normalization did not apply")
if "clock_gettime_return, shift=1" in s:
    raise SystemExit("vDSO macro call normalization incomplete")
print("vDSO GAS macro syntax normalized")
PY

# Keep the vendor mount layout conditional; only rewrite the member access
# when this configuration uses the pointer-based KDP_NS representation.
if grep -Eq '^CONFIG_(KDP_NS|RUSTUH_KDP_NS)=y' out/.config; then
  sed -i 's/child->mnt\.mnt_flags/child->mnt->mnt_flags/g' fs/namespace.c
fi

make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= V=1 -j"$(nproc)" KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y

IMAGE=out/arch/arm64/boot/Image
test -s "$IMAGE"
file "$IMAGE"
sha256sum "$IMAGE" | tee out/Image.sha256
