#!/bin/bash
# Builds a stock OpenBSD/arm64 test factory image from the release's
# install80.img. TEST ONLY: root and the user omakase have the password
# "omakase".
#
#   scripts/make-openbsd-test-image.sh [QEMU]
#
# Needs install80.img and SHA256 from an OpenBSD 8.0 arm64 mirror in
# .build/openbsd, and make runtime and make firmware. SHA256 is not checked
# against its signify signature here; check SHA256.sig by hand.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
qemu=${1:-$root/macos/.build/qemu-gpu-runtime/bin/qemu-system-aarch64}
media_dir="$root/.build/openbsd"
work="$root/.build/factory-work"
output="$root/.build/factory"
firmware="$root/macos/.build/firmware/edk2-aarch64-code.fd"
name=omakasebsd-test-arm64.img
disk_gib=8

fail() { echo "make-openbsd-test-image: $*" >&2; exit 1; }

[[ -x $qemu ]] || fail "no QEMU at $qemu"
[[ -f $firmware ]] || fail "no firmware; run make firmware"
expected=$(sed -n 's/^SHA256 (install80.img) = \([0-9a-f]\{64\}\)$/\1/p' "$media_dir/SHA256")
[[ -n $expected && $(shasum -a 256 "$media_dir/install80.img" | cut -d' ' -f1) == "$expected" ]] ||
  fail "install80.img is missing or does not match $media_dir/SHA256"

rm -rf "$work"
mkdir -p "$work" "$output"
cp "$firmware" "$work/code.fd"
mkfile -n 64m "$work/vars.fd"
cp -c "$media_dir/install80.img" "$work/media.img"
mkfile -n "${disk_gib}g" "$work/$name"

qemu_pid=
cleanup() { [[ -z $qemu_pid ]] || kill "$qemu_pid" 2>/dev/null || true; }
trap cleanup EXIT

started=$(date +%s)
"$qemu" -machine virt,gic-version=3 -accel hvf -cpu host -smp 4 -m 2048 \
  -drive if=pflash,format=raw,readonly=on,file="$work/code.fd" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -drive if=none,id=target,format=raw,file="$work/$name" -device virtio-blk-pci,drive=target \
  -drive if=none,id=media,format=raw,file="$work/media.img" -device virtio-blk-pci,drive=media,bootindex=0 \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
  -device virtio-rng-pci -display none -monitor none \
  -chardev socket,id=serial0,path="$work/serial.sock",server=on,wait=on \
  -serial chardev:serial0 >"$work/qemu.log" 2>&1 &
qemu_pid=$!

python3 -I "$root/scripts/openbsd-install-driver.py" "$work/serial.sock" "$work/install.log" sd0 sd1 ||
  fail "the installer did not finish; see $work/install.log"
for _ in $(seq 60); do kill -0 "$qemu_pid" 2>/dev/null || break; sleep 1; done
cleanup
qemu_pid=
grep -q INSTALL-FINISHED "$work/install.log" || fail "the installer did not finish; see $work/install.log"
echo "Installed in $(( $(date +%s) - started )) s"

mv -f "$work/$name" "$output/$name"
rm -f "$output/$name.zst"
zstd -q -T0 -19 "$output/$name" -o "$output/$name.zst"
disk_sha=$(shasum -a 256 "$output/$name" | cut -d' ' -f1)
[[ $(zstd -dc "$output/$name.zst" | shasum -a 256 | cut -d' ' -f1) == "$disk_sha" ]] ||
  fail "the compressed image does not decompress to the disk"
compressed_sha=$(shasum -a 256 "$output/$name.zst" | cut -d' ' -f1)
bytes=$(stat -f %z "$output/$name")
cat >"$output/factory.json" <<EOF
{
  "format": 1,
  "kind": "omakasebsd-factory",
  "platform": "arm64",
  "os": "OpenBSD 8.0",
  "built": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "boot": "uefi",
  "disk": { "path": "$name", "bytes": $bytes, "sha256": "$disk_sha" },
  "compressed": { "path": "$name.zst", "sha256": "$compressed_sha" }
}
EOF
(cd "$output" && shasum -a 256 "$name.zst" factory.json >SHA256SUMS)
mv -f "$work/install.log" "$output/install.log"
rm -rf "$work"
echo "Factory image: $output/$name.zst"
