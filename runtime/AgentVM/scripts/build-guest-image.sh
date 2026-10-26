#!/bin/bash
# Builds the agent's guest image (kernel Image + agent-rootfs.cpio.gz) into $1.
# Every download is verified: the kernel and boot initramfs against pinned SHA-256
# values, the minirootfs against Alpine's published .sha256, and packages by apk's
# own signature checks inside the builder VM.
set -euo pipefail
OUT="${1:?usage: build-guest-image.sh <out-dir>}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
BASE=https://dl-cdn.alpinelinux.org/alpine/v3.20/releases/aarch64
KERNEL_SHA256=573d0eb4713fc7b631e7242a95fa9d048c60365993658b24d5106a69d0a0e7f2
INITRAMFS_SHA256=90f5159c2cbf81b5d6ad7b14a314815589a7077d0e8fa4e8aa0403c3fef458ae
mkdir -p "$OUT" && cd "$OUT"
curl -fsSL -o vmlinuz-virt "$BASE/netboot/vmlinuz-virt"
curl -fsSL -o initramfs-virt "$BASE/netboot/initramfs-virt"
echo "$KERNEL_SHA256  vmlinuz-virt" | shasum -a 256 -c -
echo "$INITRAMFS_SHA256  initramfs-virt" | shasum -a 256 -c -
# vmlinuz-virt is EFI zboot: the gzip payload's offset and size sit at bytes 8 and 12.
python3 - <<'PY'
import gzip, struct
data = open("vmlinuz-virt", "rb").read()
assert data[4:8] == b"zimg", "not a zboot image"
offset, size = struct.unpack_from("<II", data, 8)
open("Image", "wb").write(gzip.decompress(data[offset:offset + size]))
PY
MR=$(curl -fsSL "$BASE/latest-releases.yaml" | awk '/file: alpine-minirootfs-.*aarch64.tar.gz/{print $2; exit}')
curl -fsSL -o "$MR" "$BASE/$MR" && curl -fsSL -o "$MR.sha256" "$BASE/$MR.sha256"
shasum -a 256 -c "$MR.sha256"
(cd "$HERE" && swift build -c release >/dev/null)
BIN="$(cd "$HERE" && swift build -c release --show-bin-path)/agentvm"
codesign -s - -f --entitlements "$HERE/agentvm.entitlements" "$BIN"
"$BIN" build-image "$OUT/Image" "$OUT/initramfs-virt" "$OUT/$MR" "$OUT"
echo "guest image ready: $OUT/Image $OUT/agent-rootfs.cpio.gz"
