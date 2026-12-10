#!/bin/sh
# Build a MIPS-I big-endian soft-float static musl toolchain with a software
# thread pointer (no rdhwr) for the ODI DFP-34X-2C2 (Lexra RLX5281, Linux 2.6.30).
set -eu

MCM_REPO="${MCM_REPO:-https://github.com/richfelker/musl-cross-make.git}"
MCM_REV="${MCM_REV:-5e8042e}"
OUT_TGZ="${1:-/cache/toolchain-mips1-muslsf.tgz}"
WORK=/tmp/build-toolchain

rm -rf "$WORK" /opt/toolchain
mkdir -p "$WORK" "$(dirname "$OUT_TGZ")"

echo "==> Cloning musl-cross-make ($MCM_REV)"
git clone -q "$MCM_REPO" "$WORK/mcm"
git -C "$WORK/mcm" checkout -q "$MCM_REV"

cat > "$WORK/mcm/config.mak" <<'CFG'
TARGET = mips-linux-muslsf
OUTPUT = /opt/toolchain
COMMON_CONFIG += CFLAGS="-g0 -O2" CXXFLAGS="-g0 -O2" LDFLAGS="-s"
GCC_CONFIG += --with-arch=mips1 --with-float=soft --enable-languages=c --disable-libquadmath --disable-decimal-float --disable-libitm --disable-fixed-point --disable-lto
CFG

echo "==> Building mips-linux-muslsf toolchain (this takes several minutes)"
cd "$WORK/mcm"
make -j"$(nproc)" >"$WORK/toolchain-build.log" 2>&1
make install >>"$WORK/toolchain-build.log" 2>&1
/opt/toolchain/bin/mips-linux-muslsf-gcc -v 2>&1 | tail -1

echo "==> Rebuilding musl with software thread pointer (no rdhwr)"
MUSL_SRC=$(find "$WORK/mcm" -maxdepth 1 -type d -name 'musl-*' | head -1)
[ -n "$MUSL_SRC" ] || { echo "ERROR: musl source directory not found in $WORK/mcm" >&2; exit 1; }
rm -rf "$WORK/musl-softtp"
cp -rL "$MUSL_SRC" "$WORK/musl-softtp"
cd "$WORK/musl-softtp"
cp /repo/patches/musl-softtp/pthread_arch.h arch/mips/pthread_arch.h
cp /repo/patches/musl-softtp/__set_thread_area.c src/thread/mips/__set_thread_area.c
make distclean >/dev/null 2>&1 || true

export PATH="/opt/toolchain/bin:$PATH"
CC=mips-linux-muslsf-gcc CFLAGS="-O2 -g0" \
  ./configure --prefix=/opt/toolchain/mips-linux-muslsf --target=mips-linux-muslsf --disable-shared \
  >"$WORK/musl-softtp.log" 2>&1
make -j"$(nproc)" >>"$WORK/musl-softtp.log" 2>&1
make install >>"$WORK/musl-softtp.log" 2>&1

tar -C /opt -czf "$OUT_TGZ.tmp" toolchain
mv "$OUT_TGZ.tmp" "$OUT_TGZ"
echo "==> Toolchain saved to $OUT_TGZ"
