#!/bin/sh
# Build static MIPS-I soft-float musl dropbearmulti (dropbear, dropbearkey, scp).
set -eu

DROPBEAR_REPO="${DROPBEAR_REPO:-https://github.com/mkj/dropbear.git}"
DROPBEAR_REV="${DROPBEAR_REV:-c5c9b90e}"
TOOLCHAIN_TGZ="${1:-/cache/toolchain-mips1-muslsf.tgz}"
OUT_BIN="${2:-/cache/dropbearmulti}"
WORK=/tmp/build-dropbear

if [ ! -x /opt/toolchain/bin/mips-linux-muslsf-gcc ]; then
  [ -f "$TOOLCHAIN_TGZ" ] || { echo "ERROR: toolchain tarball not found: $TOOLCHAIN_TGZ" >&2; exit 1; }
  echo "==> Unpacking toolchain from $TOOLCHAIN_TGZ"
  rm -rf /opt/toolchain
  mkdir -p /opt
  tar -C /opt -xzf "$TOOLCHAIN_TGZ"
fi

rm -rf "$WORK"
mkdir -p "$WORK" "$(dirname "$OUT_BIN")"

echo "==> Cloning Dropbear ($DROPBEAR_REV)"
git clone -q "$DROPBEAR_REPO" "$WORK/db"
git -C "$WORK/db" checkout -q "$DROPBEAR_REV"

cd "$WORK/db"
cp /repo/patches/dropbear/localoptions.h localoptions.h

export PATH="/opt/toolchain/bin:$PATH"
echo "==> Configuring and building dropbearmulti"
CC=mips-linux-muslsf-gcc \
CFLAGS="-Os -ffunction-sections -fdata-sections" \
LDFLAGS="-Wl,--gc-sections" \
  ./configure \
    --host=mips-linux-musl \
    --enable-static \
    --disable-zlib \
    --disable-openpty \
    --disable-lastlog \
    --disable-utmp \
    --disable-utmpx \
    --disable-wtmp \
    --disable-wtmpx \
    --disable-pututline \
    --disable-pututxline \
    >"$WORK/configure.log" 2>&1

make -j"$(nproc)" PROGRAMS="dropbear dropbearkey scp" MULTI=1 STATIC=1 >"$WORK/build.log" 2>&1
mips-linux-muslsf-strip dropbearmulti

echo "==> Checking ISA constraints (zero rdhwr required)"
python3 /repo/scripts/isa_check.py --fail-rdhwr dropbearmulti

echo "==> Smoke-testing dropbearmulti under qemu-mips"
qemu-mips ./dropbearmulti dropbear -V 2>&1 | head -2

cp dropbearmulti "$OUT_BIN.tmp"
chmod 755 "$OUT_BIN.tmp"
mv "$OUT_BIN.tmp" "$OUT_BIN"
file "$OUT_BIN"
ls -lh "$OUT_BIN"
