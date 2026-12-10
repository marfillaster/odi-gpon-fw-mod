#!/usr/bin/env bash
# Build modded ODI DFP-34X-2C2 firmware (modern Dropbear SSH + :8080 telemetry JSON)
# from a stock firmware tar.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
IMAGE_NAME="odi-gpon-fw-builder:trixie"

STOCK_TAR=""
ROOTFS_OVERRIDE=""
FWU_VER=""
OUT_DIR="$REPO_DIR/dist"
OUT_NAME=""
CACHE_DIR="$REPO_DIR/cache"
TOOLCHAIN_TGZ=""
DROPBEAR_BIN=""
REBUILD_TOOLCHAIN=0
REBUILD_DROPBEAR=0
RUNTIME="${CONTAINER_RUNTIME:-}"

usage() {
  cat <<'EOF'
Usage: ./build.sh --stock-tar <path-to-stock.tar> [options]

Options:
  --stock-tar <file>       Stock ODI firmware tar (e.g. M110_sfp_ODI_220923.tar) [required]
  --rootfs <file>          Optional stock rootfs override (e.g. mtd5.bin dumped from your stick's r0)
  --fwu-ver <string>       Override fwu_ver (default: keep stock fwu_ver, e.g. V1.7.1)
  --out-dir <dir>          Output directory (default: ./dist)
  --out-name <filename>    Output tar filename (default: <stock-stem>-dropbear-telemetry.tar)
  --cache-dir <dir>        Cache dir for toolchain and dropbearmulti (default: ./cache)
  --toolchain <file>       Prebuilt toolchain-mips1-muslsf.tgz (skips toolchain build)
  --dropbear-bin <file>    Prebuilt static dropbearmulti binary (skips toolchain + dropbear build)
  --rebuild-toolchain      Force rebuilding the MIPS-I musl-softtp toolchain
  --rebuild-dropbear       Force rebuilding dropbearmulti
  --runtime <name>         Container runtime: docker, podman, or container (auto-detected)
  -h, --help               Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --stock-tar)         STOCK_TAR="$2"; shift 2 ;;
    --rootfs)            ROOTFS_OVERRIDE="$2"; shift 2 ;;
    --fwu-ver)           FWU_VER="$2"; shift 2 ;;
    --out-dir)           OUT_DIR="$2"; shift 2 ;;
    --out-name)          OUT_NAME="$2"; shift 2 ;;
    --cache-dir)         CACHE_DIR="$2"; shift 2 ;;
    --toolchain)         TOOLCHAIN_TGZ="$2"; shift 2 ;;
    --dropbear-bin)      DROPBEAR_BIN="$2"; shift 2 ;;
    --rebuild-toolchain) REBUILD_TOOLCHAIN=1; shift ;;
    --rebuild-dropbear)  REBUILD_DROPBEAR=1; shift ;;
    --runtime)           RUNTIME="$2"; shift 2 ;;
    -h|--help)           usage; exit 0 ;;
    *)                   echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

[ -n "$STOCK_TAR" ] || { echo "ERROR: --stock-tar is required" >&2; usage; exit 1; }
[ -f "$STOCK_TAR" ] || { echo "ERROR: stock tar not found: $STOCK_TAR" >&2; exit 1; }

if [ -z "$OUT_NAME" ]; then
  base="$(basename "$STOCK_TAR" .tar)"
  OUT_NAME="${base}-dropbear-telemetry.tar"
fi

# Auto-detect container runtime
if [ -z "$RUNTIME" ]; then
  for rt in docker podman container; do
    if command -v "$rt" >/dev/null 2>&1; then
      RUNTIME="$rt"
      break
    fi
  done
fi
[ -n "$RUNTIME" ] || { echo "ERROR: no container runtime found (install docker, podman, or Apple container)" >&2; exit 1; }

if [ "$RUNTIME" = "container" ]; then
  container builder status >/dev/null 2>&1 || container builder start
fi

# Ensure builder image exists
if [ "$RUNTIME" = "container" ]; then
  if ! container image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
    echo "==> Building container image $IMAGE_NAME"
    container build -f "$REPO_DIR/Containerfile" -t "$IMAGE_NAME" "$REPO_DIR"
  fi
else
  if ! "$RUNTIME" image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
    echo "==> Building container image $IMAGE_NAME"
    "$RUNTIME" build -f "$REPO_DIR/Containerfile" -t "$IMAGE_NAME" "$REPO_DIR"
  fi
fi

# Stage input files into a temporary directory (directory bind mount works across docker, podman, and Apple container)
IN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/odi-gpon-in.XXXXXX")"
trap 'rm -rf "$IN_DIR"' EXIT

cp "$STOCK_TAR" "$IN_DIR/stock.tar"
ENV_ARGS=(
  -e "STOCK_TAR_NAME=stock.tar"
  -e "OUT_NAME=$OUT_NAME"
  -e "FWU_VER_OVERRIDE=$FWU_VER"
  -e "REBUILD_TOOLCHAIN=$REBUILD_TOOLCHAIN"
  -e "REBUILD_DROPBEAR=$REBUILD_DROPBEAR"
)

if [ -n "$ROOTFS_OVERRIDE" ]; then
  [ -f "$ROOTFS_OVERRIDE" ] || { echo "ERROR: rootfs override not found: $ROOTFS_OVERRIDE" >&2; exit 1; }
  cp "$ROOTFS_OVERRIDE" "$IN_DIR/rootfs-override"
  ENV_ARGS+=(-e "ROOTFS_OVERRIDE_NAME=rootfs-override")
fi

if [ -n "$TOOLCHAIN_TGZ" ]; then
  [ -f "$TOOLCHAIN_TGZ" ] || { echo "ERROR: toolchain tarball not found: $TOOLCHAIN_TGZ" >&2; exit 1; }
  cp "$TOOLCHAIN_TGZ" "$IN_DIR/toolchain-in.tgz"
  ENV_ARGS+=(-e "TOOLCHAIN_NAME=toolchain-in.tgz")
fi

if [ -n "$DROPBEAR_BIN" ]; then
  [ -f "$DROPBEAR_BIN" ] || { echo "ERROR: dropbearmulti binary not found: $DROPBEAR_BIN" >&2; exit 1; }
  cp "$DROPBEAR_BIN" "$IN_DIR/dropbearmulti-in"
  ENV_ARGS+=(-e "DROPBEAR_NAME=dropbearmulti-in")
fi

mkdir -p "$OUT_DIR" "$CACHE_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
CACHE_DIR="$(cd "$CACHE_DIR" && pwd)"

# Give Apple container plenty of CPU/RAM when compiling GCC/Dropbear
RUN_EXTRA=()
if [ "$RUNTIME" = "container" ]; then
  RUN_EXTRA=(--cpus 4 --memory 4g)
fi

"$RUNTIME" run --rm "${RUN_EXTRA[@]}" \
  -v "$REPO_DIR:/repo" \
  -v "$IN_DIR:/in" \
  -v "$OUT_DIR:/out" \
  -v "$CACHE_DIR:/cache" \
  "${ENV_ARGS[@]}" \
  "$IMAGE_NAME" \
  /bin/sh /repo/scripts/build-in-container.sh
