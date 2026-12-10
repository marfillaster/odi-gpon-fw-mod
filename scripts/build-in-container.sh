#!/bin/sh
# End-to-end firmware mod builder, executed inside the builder container.
# Expects mounts: /repo (this repo), /in (input stock files), /out (dist), /cache (toolchain/dropbear cache).
set -eu

STOCK_TAR="/in/${STOCK_TAR_NAME:?STOCK_TAR_NAME required}"
ROOTFS_OVERRIDE="${ROOTFS_OVERRIDE_NAME:+/in/$ROOTFS_OVERRIDE_NAME}"
FWU_VER_OVERRIDE="${FWU_VER_OVERRIDE:-}"
OUT_NAME="${OUT_NAME:-odi-modded.tar}"
REBUILD_TOOLCHAIN="${REBUILD_TOOLCHAIN:-0}"
REBUILD_DROPBEAR="${REBUILD_DROPBEAR:-0}"

TOOLCHAIN_TGZ="${TOOLCHAIN_NAME:+/in/$TOOLCHAIN_NAME}"
TOOLCHAIN_TGZ="${TOOLCHAIN_TGZ:-/cache/toolchain-mips1-muslsf.tgz}"
DROPBEAR_BIN="${DROPBEAR_NAME:+/in/$DROPBEAR_NAME}"
DROPBEAR_BIN="${DROPBEAR_BIN:-/cache/dropbearmulti}"

# ODI DFP-34X-2C2 MTD partition sizes (from /proc/mtd)
K_PART_SIZE=1359872  # 0x14c000 (k0/k1: mtd4/mtd6)
R_PART_SIZE=2572288  # 0x274000 (r0/r1: mtd5/mtd7)

WORK=/tmp/fw-work
STAGE="$WORK/stage"
STOCK_DIR="$WORK/stock"
STOCK_ETC="$WORK/stock-etc"
STOCK_ROOT="$WORK/stockroot"

rm -rf "$WORK"
mkdir -p "$STAGE" "$STOCK_DIR" "$STOCK_ETC" "$STOCK_ROOT" /out /cache

# 1. Toolchain & Dropbear
if [ -n "${DROPBEAR_NAME:-}" ]; then
  echo "==> Using provided dropbearmulti: $DROPBEAR_BIN"
  python3 /repo/scripts/isa_check.py --fail-rdhwr "$DROPBEAR_BIN"
elif [ "$REBUILD_DROPBEAR" = "0" ] && [ "$REBUILD_TOOLCHAIN" = "0" ] && [ -f "$DROPBEAR_BIN" ]; then
  echo "==> Using cached dropbearmulti: $DROPBEAR_BIN"
  python3 /repo/scripts/isa_check.py --fail-rdhwr "$DROPBEAR_BIN"
else
  if [ "$REBUILD_TOOLCHAIN" = "1" ] || [ ! -f "$TOOLCHAIN_TGZ" ]; then
    sh /repo/scripts/build-toolchain.sh "$TOOLCHAIN_TGZ"
  fi
  sh /repo/scripts/build-dropbear.sh "$TOOLCHAIN_TGZ" "$DROPBEAR_BIN"
fi

# 2. Unpack stock tar
echo "==> Unpacking stock firmware tar: $STOCK_TAR"
tar -xf "$STOCK_TAR" -C "$STOCK_DIR"
for req in fwu.sh rootfs uImage fwu_ver; do
  [ -f "$STOCK_DIR/$req" ] || { echo "ERROR: stock tar missing $req" >&2; exit 1; }
done

STOCK_ROOTFS="$STOCK_DIR/rootfs"
if [ -n "$ROOTFS_OVERRIDE" ]; then
  echo "==> Using rootfs override: $ROOTFS_OVERRIDE"
  STOCK_ROOTFS="$ROOTFS_OVERRIDE"
fi

# 3. Extract stock etc/services, etc/inetd.conf, and BusyBox/libs for verification
echo "==> Extracting stock /etc/services, /etc/inetd.conf, and BusyBox"
unsquashfs -q -f -d "$STOCK_ETC" "$STOCK_ROOTFS" etc/services etc/inetd.conf
unsquashfs -q -f -d "$STOCK_ROOT" "$STOCK_ROOTFS" bin/busybox lib

# Patch etc/services and etc/inetd.conf from stock
python3 - "$STOCK_ETC/etc/services" "$STOCK_ETC/etc/inetd.conf" "$WORK/services" "$WORK/inetd.conf" <<'PY'
import re, sys

svc_in, inetd_in, svc_out, inetd_out = sys.argv[1:5]

svc = open(svc_in, 'r', encoding='utf-8').read()
if not svc.endswith('\n'):
    svc += '\n'
if not re.search(r'(?m)^ssh-legacy\s+2022/tcp\b', svc):
    svc += 'ssh-legacy\t2022/tcp\n'
if not re.search(r'(?m)^webcache\s+8080/tcp\b', svc):
    svc += 'webcache\t8080/tcp\n'
open(svc_out, 'w', encoding='utf-8').write(svc)

inetd_lines = open(inetd_in, 'r', encoding='utf-8').read().splitlines()
out = []
saw_ssh = False
saw_legacy = False
saw_webcache = False
for line in inetd_lines:
    stripped = line.strip()
    if stripped.startswith('ssh ') or stripped.startswith('ssh\t'):
        out.append('ssh     stream tcp nowait root /bin/dropbear -i -D /var/config/ssh')
        saw_ssh = True
    elif stripped.startswith('ssh-legacy ') or stripped.startswith('ssh-legacy\t'):
        out.append('ssh-legacy stream tcp nowait root /bin/dropbear-0.48 -i')
        saw_legacy = True
    elif stripped.startswith('webcache ') or stripped.startswith('webcache\t'):
        out.append('webcache stream tcp nowait root /bin/telemetry-http')
        saw_webcache = True
    else:
        out.append(line)

if not saw_ssh:
    out.append('ssh     stream tcp nowait root /bin/dropbear -i -D /var/config/ssh')
if not saw_legacy:
    out.append('ssh-legacy stream tcp nowait root /bin/dropbear-0.48 -i')
if not saw_webcache:
    out.append('webcache stream tcp nowait root /bin/telemetry-http')

open(inetd_out, 'w', encoding='utf-8').write('\n'.join(out) + '\n')
PY

# 4. Build modded squashfs via pseudo-file (preserves stock device nodes & permissions without root)
echo "==> Generating and patching squashfs pseudo-file"
unsquashfs -q -pf "$WORK/stock.pf" "$STOCK_ROOTFS"
python3 /repo/scripts/patch_rootfs.py \
  "$WORK/stock.pf" \
  "$WORK/mod.pf" \
  "$DROPBEAR_BIN" \
  /repo/overlay/telemetry-http \
  /repo/overlay/rc36 \
  "$WORK/inetd.conf" \
  "$WORK/services"

echo "==> Repacking squashfs (LZMA, 1 MiB blocks, -tailends)"
mksquashfs - "$STAGE/rootfs" -pf "$WORK/mod.pf" -comp lzma -b 1048576 -noappend -tailends -quiet

# Diff rootfs listings
unsquashfs -lls "$STOCK_ROOTFS" | awk 'NR>3' > "$WORK/stock.lls"
unsquashfs -lls "$STAGE/rootfs" | awk 'NR>3' > "$WORK/mod.lls"
diff -u "$WORK/stock.lls" "$WORK/mod.lls" > /out/rootfs-diff.txt || true

# 5. Stage firmware files and verify partition size limits
cp "$STOCK_DIR/fwu.sh" "$STAGE/fwu.sh"
cp "$STOCK_DIR/uImage" "$STAGE/uImage"
if [ -n "$FWU_VER_OVERRIDE" ]; then
  printf '%s\n' "$FWU_VER_OVERRIDE" > "$STAGE/fwu_ver"
else
  cp "$STOCK_DIR/fwu_ver" "$STAGE/fwu_ver"
fi

UIMAGE_SZ=$(stat -c%s "$STAGE/uImage")
ROOTFS_SZ=$(stat -c%s "$STAGE/rootfs")
echo "==> Partition size check: uImage=${UIMAGE_SZ}/${K_PART_SIZE}, rootfs=${ROOTFS_SZ}/${R_PART_SIZE}"
[ "$UIMAGE_SZ" -le "$K_PART_SIZE" ] || { echo "ERROR: uImage exceeds k0/k1 partition ($K_PART_SIZE B)" >&2; exit 1; }
[ "$ROOTFS_SZ" -le "$R_PART_SIZE" ] || { echo "ERROR: rootfs exceeds r0/r1 partition ($R_PART_SIZE B)" >&2; exit 1; }

# 6. Write md5.txt in vendor order and pack GNU tar
cd "$STAGE"
chmod 755 fwu.sh rootfs uImage fwu_ver
: > md5.txt
for f in fwu.sh rootfs uImage fwu_ver; do
  md5sum "$f" >> md5.txt
done
chmod 644 md5.txt
touch -d '2022-09-23 11:36:40' fwu.sh rootfs uImage fwu_ver md5.txt

OUT_TAR="/out/$OUT_NAME"
tar --format=gnu --owner=root:0 --group=root:0 --numeric-owner \
  -cf "$OUT_TAR" fwu.sh rootfs uImage fwu_ver md5.txt

# 7. Verify tar with the stick's own BusyBox 1.12.4 under qemu-mips (exact fwu.sh logic)
echo "==> Verifying tar with stick BusyBox 1.12.4 (qemu-mips)"
BB="qemu-mips -L $STOCK_ROOT $STOCK_ROOT/bin/busybox"
$BB tar -tvf "$OUT_TAR"
mkdir -p "$WORK/verify"
cd "$WORK/verify"
$BB tar -xf "$OUT_TAR" md5.txt
for img in uImage rootfs; do
  $BB tar -xf "$OUT_TAR" "$img" -O | $BB md5sum | $BB sed "s/-/$img/g" > rt.txt
  grep "$img" md5.txt > cmp.txt
  $BB diff rt.txt cmp.txt
  echo "    $img md5 OK (fwu.sh check)"
done

# 8. Export raw flash images + 0xFF-padded partition MD5s for direct MTD flashing
cp "$STAGE/uImage" /out/uImage
cp "$STAGE/rootfs" /out/rootfs

python3 - "$STAGE/uImage" "$K_PART_SIZE" "$STAGE/rootfs" "$R_PART_SIZE" "$OUT_TAR" "$STAGE/fwu_ver" <<'PY' > /out/FLASH-MD5SUMS.txt
import hashlib, os, sys

uimg, ksz, rfs, rsz, tarpath, verpath = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4]), sys.argv[5], sys.argv[6]

def padded_md5(path, part_size):
    data = open(path, 'rb').read()
    h = hashlib.md5(data)
    rem = part_size - len(data)
    chunk = b'\xff' * 65536
    while rem > 0:
        n = min(rem, len(chunk))
        h.update(chunk[:n])
        rem -= n
    return len(data), hashlib.md5(data).hexdigest(), h.hexdigest()

def sha256(path):
    return hashlib.sha256(open(path, 'rb').read()).hexdigest()

usz, umd5, upad = padded_md5(uimg, ksz)
rsz_actual, rmd5, rpad = padded_md5(rfs, rsz)
ver = open(verpath).read().strip()

print(f"# fwu_ver: {ver}")
print(f"# tar sha256: {sha256(tarpath)}  {os.path.basename(tarpath)}")
print(f"# raw image md5:")
print(f"{umd5}  uImage  ({usz} bytes)")
print(f"{rmd5}  rootfs  ({rsz_actual} bytes)")
print(f"# 0xFF-padded partition md5 (compare with `md5sum /dev/mtd6` and `md5sum /dev/mtd7`):")
print(f"{upad}  /dev/mtd6  (k1, 0x{ksz:x} bytes)")
print(f"{rpad}  /dev/mtd7  (r1, 0x{rsz:x} bytes)")
PY

echo ""
echo "==> Done! Outputs in /out:"
cat /out/FLASH-MD5SUMS.txt
