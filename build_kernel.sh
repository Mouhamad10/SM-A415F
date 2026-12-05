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

# Restore A41/Samsung vendor headers touched by the generic LTS patch series.
# Only restore paths that exist in the original A41 base commit.
BASE_COMMIT="$(git rev-parse HEAD~8)"
while IFS= read -r header; do
  if git cat-file -e "$BASE_COMMIT:$header" 2>/dev/null; then
    mkdir -p "$(dirname "$header")"
    git show "$BASE_COMMIT:$header" > "$header"
  fi
done <<'VENDOR_HEADERS'
include/linux/defex.h
include/linux/mfd/slsi/s2mu106/s2mu106.h
include/linux/muic/afc_gpio/gpio_afc_charger.h
include/linux/muic/common/muic.h
include/linux/muic/common/muic_interface.h
include/linux/muic/common/muic_notifier.h
include/linux/muic/common/muic_sysfs.h
include/linux/muic/slsi/s2mu106/s2mu106-muic-hv.h
include/linux/muic/slsi/s2mu106/s2mu106-muic.h
include/linux/muic/sm/sm5714/sm5714-muic.h
include/linux/phy/mediatek/mtk_usb_phy.h
include/linux/power_supply.h
include/linux/sec_debug.h
include/linux/sec_detect_conn.h
include/linux/input/input_booster.h
include/trace/events/random.h
include/linux/usb/typec/slsi/common/s2m_pdic_notifier.h
include/linux/usb/typec/slsi/common/usbpd.h
include/linux/usb/typec/slsi/common/usbpd_ext.h
include/linux/usb/typec/slsi/common/usbpd_msg.h
include/linux/usb/typec/slsi/s2mu106/usbpd-s2mu106.h
include/linux/vibrator/sec_vibrator.h
include/linux/vibrator/slsi/s2mu106/s2mu106_vibrator.h
include/sound/samsung/sec_audio_sysfs.h
include/trace/events/mtk_bt.h
include/trace/events/random.h
drivers/char/random.c
VENDOR_HEADERS


# Preserve the A41 SHA workspace size if a generic crypto header guard
# suppresses linux/cryptohash.h during the imported LTS build.
python3 - <<'PY'
from pathlib import Path
p = Path("drivers/char/random.c")
src = p.read_text()
needle = "#include <linux/cryptohash.h>"
if needle not in src:
    raise SystemExit("A41 random.c lost linux/cryptohash.h include")
fallback = chr(10).join(["#ifndef SHA_WORKSPACE_WORDS", "#define SHA_WORKSPACE_WORDS 16", "#endif"])
if "#define SHA_WORKSPACE_WORDS" not in src:
    src = src.replace(needle, needle + chr(10) + fallback, 1)
p.write_text(src)
PY

# The imported SipRand implementation uses constants normally provided
# by newer linux/prandom.h; A41 4.14 has no such header.
python3 - <<'PY'
from pathlib import Path
p = Path("lib/random32.c")
src = p.read_text()
needle = "#include <linux/random.h>"
if needle not in src:
    raise SystemExit("random32.c lost linux/random.h include")
defs = chr(10).join([
    "#ifndef PRND_K0",
    "#if BITS_PER_LONG == 64",
    "#define PRND_K0 (0x736f6d6570736575UL ^ 0x6c7967656e657261UL)",
    "#define PRND_K1 (0x646f72616e646f6dUL ^ 0x7465646279746573UL)",
    "#else",
    "#define PRND_K0 0x6c796765",
    "#define PRND_K1 0x74656462",
    "#endif",
    "#endif",
])
if "#define PRND_K0" not in src:
    src = src.replace(needle, needle + chr(10) + defs, 1)
p.write_text(src)
print("A41 SipRand compatibility: supplied architecture-width PRND key constants")
PY

# A41 base MUIC header is restored above; the donor duplicate enum is discarded.

# The ELTS cpuhotplug backport wires RNG callbacks that do not exist in
# Samsung's retained 4.14 random.c. Keep the legacy RNG implementation and
# omit only these optional CPU-hotplug refresh hooks.
python3 - <<'PY'
from pathlib import Path
import re
p = Path("kernel/cpu.c")
src = p.read_text()
for state in ("CPUHP_RANDOM_PREPARE", "CPUHP_AP_RANDOM_ONLINE"):
    pattern = r"(?ms)^[ \t]*\[" + state + r"\][ \t]*=[ \t]*\{.*?^[ \t]*\},[ \t]*\n"
    src, count = re.subn(pattern, "", src, count=1, flags=re.M | re.S)
    if count != 1:
        raise SystemExit(f"expected exactly one {state} initializer, found {count}")
if "random_prepare_cpu" in src or "random_online_cpu" in src:
    raise SystemExit("unresolved ELTS random CPU-hotplug callback remains")
p.write_text(src)
# The ELTS irq core changed the A41 two-argument randomness hook to a
# one-argument call. Preserve the original irq_flags input expected by 4.14.
irq = Path("kernel/irq/handle.c")
irq_src = irq.read_text()
old = "add_interrupt_randomness(desc->irq_data.irq);"
new = "add_interrupt_randomness(desc->irq_data.irq, flags);"
if irq_src.count(old) != 1:
    raise SystemExit(f"expected one legacy IRQ randomness call, found {irq_src.count(old)}")
irq.write_text(irq_src.replace(old, new, 1))
print("A41 IRQ randomness API compatibility: preserved irq_flags argument")
print("A41 legacy RNG compatibility: removed unsupported optional CPU-hotplug callbacks")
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
