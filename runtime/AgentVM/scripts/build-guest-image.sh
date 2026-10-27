#!/bin/bash
# Builds the agent's guest image (kernel Image + agent-rootfs.cpio.gz: Alpine, tools, every
# kernel module, agent-init and agentd) into $1.
# Every download is pinned: the kernel, boot initramfs and minirootfs by SHA-256 values
# kept in this file (never a downloaded checksum); packages by apk's own signature
# checks inside the builder VM, which only sees a fresh staging folder.
set -euo pipefail
OUT="${1:?usage: build-guest-image.sh <out-dir>}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
BASE=https://dl-cdn.alpinelinux.org/alpine/v3.20/releases/aarch64
KERNEL_SHA256=573d0eb4713fc7b631e7242a95fa9d048c60365993658b24d5106a69d0a0e7f2
INITRAMFS_SHA256=90f5159c2cbf81b5d6ad7b14a314815589a7077d0e8fa4e8aa0403c3fef458ae
MINIROOTFS=alpine-minirootfs-3.20.10-aarch64.tar.gz
MINIROOTFS_SHA256=61ac877fdbcee6914731bc22a4ed5668ea3470f201f97a7078931c48b71bbeec
# Every kernel module (vsock, ext4, ...) for the same kernel release, as a squashfs.
MODLOOP_SHA256=3bd7260becc8629d2692261c374256c5478d1667feec7897fe4318152c4ca62b
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
curl -fsSL -o vmlinuz-virt "$BASE/netboot/vmlinuz-virt"
curl -fsSL -o initramfs-virt "$BASE/netboot/initramfs-virt"
curl -fsSL -o "$MINIROOTFS" "$BASE/$MINIROOTFS"
curl -fsSL -o modloop-virt "$BASE/netboot/modloop-virt"
echo "$KERNEL_SHA256  vmlinuz-virt" | shasum -a 256 -c -
echo "$INITRAMFS_SHA256  initramfs-virt" | shasum -a 256 -c -
echo "$MINIROOTFS_SHA256  $MINIROOTFS" | shasum -a 256 -c -
echo "$MODLOOP_SHA256  modloop-virt" | shasum -a 256 -c -
# vmlinuz-virt is EFI zboot: the gzip payload's offset and size sit at bytes 8 and 12.
# -I: isolated mode, so nothing in the working folder can shadow a module.
python3 -I - <<'PY'
import gzip, struct
data = open("vmlinuz-virt", "rb").read()
assert data[4:8] == b"zimg", "not a zboot image"
offset, size = struct.unpack_from("<II", data, 8)
open("Image", "wb").write(gzip.decompress(data[offset:offset + size]))
PY
(cd "$HERE" && swift build -c release >/dev/null)
BIN="$(cd "$HERE" && swift build -c release --show-bin-path)/agentvm"
codesign -s - -f --entitlements "$HERE/agentvm.entitlements" "$BIN"
"$BIN" build-image "$WORK/Image" "$WORK/initramfs-virt" "$WORK/$MINIROOTFS" "$WORK/modloop-virt" \
    "$HERE/guest" "$WORK/out"
mkdir -p "$OUT"
install -m 0644 "$WORK/Image" "$OUT/Image"
install -m 0644 "$WORK/out/agent-rootfs.cpio.gz" "$OUT/agent-rootfs.cpio.gz"
echo "guest image ready: $OUT/Image $OUT/agent-rootfs.cpio.gz"
