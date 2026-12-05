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
scripts/config --file out/.config --enable BATTERY_SAMSUNG
make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= olddefconfig
grep -qx 'CONFIG_BATTERY_SAMSUNG=y' out/.config || { echo "CONFIG_BATTERY_SAMSUNG must be enabled for A41 S2MU106 vendor properties" >&2; exit 24; }

# Restore vendor headers removed or overwritten by the imported LTS series.
BASE_COMMIT="$(git rev-parse HEAD~8)"
# power_supply.h carries Samsung-specific LSI property ranges used by the
# A41 S2MU106 power-meter driver; keep the exact device-vendor API.
git show "$BASE_COMMIT:include/linux/power_supply.h" > include/linux/power_supply.h
# The LTS donor added a duplicate SLSI LSI-property enum to this A41 vendor header.
git show "$BASE_COMMIT:include/linux/muic/common/muic.h" > include/linux/muic/common/muic.h
# Restore the A41 S2MU106 API exactly; the donor LTS headers are not authoritative.
git show "$BASE_COMMIT:include/linux/mfd/slsi/s2mu106/s2mu106.h" > include/linux/mfd/slsi/s2mu106/s2mu106.h
for header in include/linux/defex.h; do
  if [[ ! -s "$header" ]]; then
    mkdir -p "$(dirname "$header")"
    git show "$BASE_COMMIT:$header" > "$header"
  fi
  test -s "$header"
done

# MUIC and S2MU106 headers can both declare the same Samsung LSI enum.
# Give the shared enum a single-definition guard without changing its values.
python3 - <<'PY'
from pathlib import Path
import re
guard = "SAMSUNG_POWER_SUPPLY_LSI_PROPERTY_DEFINED"
for name in ("include/linux/mfd/slsi/s2mu106/s2mu106.h",
             "include/linux/muic/common/muic.h"):
    p = Path(name)
    if not p.exists():
        continue
    src = p.read_text()
    if "enum power_supply_lsi_property" not in src or guard in src:
        continue
    pattern = r"enum\\s+power_supply_lsi_property\\s*\\{.*?\\n\\};"
    def wrap(m):
        return ("#ifndef " + guard + "\\n#define " + guard + "\\n" +
                m.group(0) + "\\n#endif /* " + guard + " */")
    src, count = re.subn(pattern, wrap, src, count=1, flags=re.S)
    if count != 1:
        raise SystemExit(f"could not guard LSI enum in {name}")
    p.write_text(src)
    print(f"guarded shared LSI enum in {name}")
PY

# Reconcile ALSA with the vmalloc API after the imported LTS series.
# PAGE_KERNEL is the default protection in the two-argument 4.14.357 API.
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
elif len(args) == 2 and new in src:
    pass
elif len(args) == 3 and old in src:
    pass
else:
    raise SystemExit(f"unexpected __vmalloc API/call mismatch: declaration has {len(args)} args")
print(f"ALSA __vmalloc compatibility verified: declaration has {len(args)} args")
PY

# A41 config enables pointer-based KDP namespace mounts.
if grep -Eq '^CONFIG_(KDP_NS|RUSTUH_KDP_NS)=y' out/.config; then
  sed -i 's/child->mnt\.mnt_flags/child->mnt->mnt_flags/g' fs/namespace.c
fi

make O=out ARCH=arm64 CC="$CC" CROSS_COMPILE="$CROSS_COMPILE" HOSTCC="$HOSTCC" LD="$LD" AS="$AS" GCC_TOOLCHAIN_DIR="$TOOLCHAIN_DIR/" GCC_TOOLCHAIN= V=1 -j"$(nproc)" KCFLAGS="-w -DCONFIG_BATTERY_SAMSUNG=1" CONFIG_SECTION_MISMATCH_WARN_ONLY=y

IMAGE=out/arch/arm64/boot/Image
test -s "$IMAGE"
file "$IMAGE"
sha256sum "$IMAGE" | tee out/Image.sha256
