#!/usr/bin/env bash
# Build an integer-only LP64 firmware, kernel and userspace for both machines.
set -euo pipefail
export LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 KBUILD_BUILD_VERSION=1
repo=$(cd "$(dirname "$0")/.." && pwd)
out=$(realpath -m "${1:-$repo/build/linux64}")
cache=$(realpath -m "${2:-$repo/build/rv64-downloads}")
if [[ -n ${RV64_WORKDIR:-} ]]; then
    work=$RV64_WORKDIR
else
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
fi
mkdir -p "$work" "$out" "$cache"
work=$(realpath "$work")
jobs=${JOBS:-$(nproc)}
cross=${CROSS:-riscv64-unknown-elf-}
arch=rv64ima_zicsr_zifencei
if [[ -n ${LLVM_BINDIR:-} ]]; then export PATH="$LLVM_BINDIR:$PATH"; fi
export KBUILD_BUILD_TIMESTAMP='Thu Jan 1 00:00:00 UTC 1970' KBUILD_BUILD_USER=minimalcpu KBUILD_BUILD_HOST=builder
echo "RV64 source/build directory: $work"

source_tree() {
    local dir=$1 archive=$2 hash=$3 url=$4 mirror=${5:-} tmp
    if ! echo "$hash  $cache/$archive" | sha256sum --check --status 2>/dev/null; then
        tmp=$(mktemp "$cache/$archive.XXXXXX")
        local ok=0
        for url in "$url" "$mirror"; do
            [[ -n $url ]] || continue
            if curl --fail --location --connect-timeout 15 --max-time 600 --output "$tmp" "$url" &&
                echo "$hash  $tmp" | sha256sum --check --status; then ok=1; break; fi
        done
        if ((!ok)); then echo "Could not verify $archive" >&2; return 1; fi
        mv "$tmp" "$cache/$archive"
    fi
    if [[ ! -d $work/$dir ]]; then
        tmp=$(mktemp -d "$work/unpack.XXXXXX")
        tar -xf "$cache/$archive" -C "$tmp" --strip-components=1
        mv "$tmp" "$work/$dir"
    fi
}

source_tree linux linux-6.9.tar.xz 24fa01fb989c7a3e28453f117799168713766e119c5381dac30115f18f268149 \
    https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.9.tar.xz https://mirrors.tuna.tsinghua.edu.cn/kernel/v6.x/linux-6.9.tar.xz
cd "$work/linux"
make -s ARCH=riscv LLVM=1 KCONFIG_ALLCONFIG="$repo/sw/linux/rv64_kernel.config" allnoconfig
make -s -j"$jobs" ARCH=riscv LLVM=1 Image
make -s -j"$jobs" ARCH=riscv LLVM=1 headers_install INSTALL_HDR_PATH="$work/headers"

source_tree opensbi opensbi-1.6.tar.gz d11702103f177a2914e94eec57ce5ed820296d874f6b6525c4482e55d71a3667 \
    https://codeload.github.com/riscv-software-src/opensbi/tar.gz/refs/tags/v1.6
cd "$work/opensbi"
make -s -j"$jobs" LLVM=1 PLATFORM=generic PLATFORM_RISCV_XLEN=64 PLATFORM_RISCV_ISA="$arch" \
    PLATFORM_RISCV_ABI=lp64 FW_JUMP=n FW_PAYLOAD=n

source_tree musl musl-1.2.5.tar.gz a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4 \
    https://musl.libc.org/releases/musl-1.2.5.tar.gz https://mirrors.tuna.tsinghua.edu.cn/debian/pool/main/m/musl/musl_1.2.5.orig.tar.gz
cd "$work/musl"
CC="${cross}gcc -march=$arch -mabi=lp64" CROSS_COMPILE="$cross" \
    ./configure --target=riscv64-linux-musl --prefix="$work/sysroot" --disable-shared --enable-wrapper=gcc > "$work/musl-config.log"
make -s -j"$jobs"
make -s install
# The embedded GCC ships non-PIE crtbegin/crtend in its LP64 multilib.
# All userspace programs in this image are static, fixed-address executables.
printf '*lib:\n-lc\n\n' > "$work/static.specs"
sed -e 's@/Scrt1\.o@/crt1.o@g' -e 's/crtbeginS\.o/crtbegin.o/g' -e 's/crtendS\.o/crtend.o/g' \
    "$work/sysroot/lib/musl-gcc.specs" >> "$work/static.specs"
cat > "$work/userspace-cc" <<EOF
#!/bin/sh
exec "${cross}gcc" -march=$arch -mabi=lp64 -D__linux__ -specs="$work/static.specs" -Wl,--no-relax -idirafter "$work/headers/include" "\$@"
EOF
chmod +x "$work/userspace-cc"

source_tree busybox busybox-1.36.1.tar.bz2 b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314 \
    https://sources.buildroot.net/busybox/busybox-1.36.1.tar.bz2 https://busybox.net/downloads/busybox-1.36.1.tar.bz2
cd "$work/busybox"
bb=(make -s ARCH=riscv CROSS_COMPILE="$cross" CC="$work/userspace-cc")
"${bb[@]}" allnoconfig >/dev/null
"$work/linux/scripts/config" --disable SH_IS_NONE --enable SH_IS_ASH --enable ASH --enable STATIC \
    --enable ASH_ECHO --enable ASH_PRINTF --enable ASH_TEST --enable CAT --enable UNAME \
    --enable ECHO --enable PRINTF --enable MOUNT --enable LS --enable TEST
"${bb[@]}" oldconfig </dev/null >/dev/null
"${bb[@]}" -j"$jobs" busybox
python3 - busybox <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as binary:
    header = binary.read(64)
if (header[:6], struct.unpack_from("<H", header, 18)[0], struct.unpack_from("<I", header, 48)[0]) != (b"\x7fELF\x02\x01", 243, 0):
    sys.exit("Expected a RISC-V ELF64 LP64 binary with no compressed instructions")
PY

cat > "$work/init" <<'EOF'
#!/bin/sh
export PATH=/bin PS1='# '
/bin/mount -t proc proc /proc || exit 1
exec /bin/sh -i
EOF
manifest="$work/initramfs.list"
cat > "$manifest" <<EOF
dir /bin 0755 0 0
dir /dev 0755 0 0
dir /proc 0755 0 0
dir /tmp 01777 0 0
nod /dev/console 0600 0 0 c 5 1
nod /dev/null 0666 0 0 c 1 3
file /init $work/init 0755 0 0
file /bin/busybox $work/busybox/busybox 0755 0 0
EOF
for app in sh uname cat echo printf mount ls test '['; do
    echo "slink /bin/$app busybox 0777 0 0" >> "$manifest"
done
"$work/linux/usr/gen_init_cpio" -t 0 "$manifest" | gzip -n -9 > "$work/rootfs.gz"
# Publish only after all three components have built and the initramfs is complete.
stage=$(mktemp -d "$out/.images.XXXXXX")
cp "$work/opensbi/build/platform/generic/firmware/fw_dynamic.bin" "$work/linux/arch/riscv/boot/Image" "$work/rootfs.gz" "$stage/"
mv "$stage/fw_dynamic.bin" "$stage/Image" "$stage/rootfs.gz" "$out/"
rmdir "$stage"
(cd "$out" && sha256sum fw_dynamic.bin Image rootfs.gz)
