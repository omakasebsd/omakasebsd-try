#!/bin/bash
#
# Builds the edk2 UEFI firmware the VM boots through: ArmVirtQemu for
# AARCH64 from a pinned edk2 release, with QemuVideoDxe added so the
# bochs-display device has a framebuffer (GOP) from the firmware on. Stock
# ArmVirtQemu drives only ramfb and virtio-gpu.
#
# Output (same contract as the stock firmware): macos/.build/firmware/
#   edk2-aarch64-code.fd   64 MiB code flash
#   edk2-licenses.txt      edk2's license
#   SHA256SUMS
#
#   macos/build-uefi-firmware.sh
#
# Needs Homebrew's llvm@22 and lld@22 (one LLVM version: the build uses
# LTO) and acpica (iasl). Every download is
# checksum-pinned and kept in OMAKASEBSD_DOWNLOAD_CACHE when it is set.

set -euo pipefail

die() {
  echo "build-uefi-firmware: $*" >&2
  exit 1
}

log() {
  echo "[build-uefi-firmware] $*"
}

native_dir=$(cd "$(dirname "$0")" && pwd -P)
repo_dir=$(cd "$native_dir/.." && pwd -P)
output="$native_dir/.build/firmware"
patch_file="$native_dir/patches/edk2-armvirt-qemu-video.patch"
patch_sha256=92d205b8dbcf7f22f53e3523098cd80e05a1eec3d7b762e4eeb91f63a8d8b468

llvm_bin=${OMAKASEBSD_LLVM_BIN:-/opt/homebrew/opt/llvm@22/bin}
lld_bin=${OMAKASEBSD_LLD_BIN:-/opt/homebrew/opt/lld@22/bin}

# edk2-stable202611
edk2_commit=556dcfb466e9f05affeaff881d738807f8156d3c
edk2_sha256=c345d66ea5aa0ec366a0e1618e6d0d42aa5fec351d6dd778509da9753cd10ab9

# name, commit, path in the edk2 tree, archive URL, SHA-256
submodules() {
  cat <<EOF
brotli	db24a98aed38a16de78cc05ca15cdd8dc2a0d92d	MdeModulePkg/Library/BrotliCustomDecompressLib/brotli	https://codeload.github.com/google/brotli/tar.gz/db24a98aed38a16de78cc05ca15cdd8dc2a0d92d	113b9685dfc14dd2f3360d077283266eec2fbdfb0fe3e5600f11be151da0d68e
brotli	db24a98aed38a16de78cc05ca15cdd8dc2a0d92d	BaseTools/Source/C/BrotliCompress/brotli	https://codeload.github.com/google/brotli/tar.gz/db24a98aed38a16de78cc05ca15cdd8dc2a0d92d	113b9685dfc14dd2f3360d077283266eec2fbdfb0fe3e5600f11be151da0d68e
pylibfdt	f48b96548e2d8baef79ae2d5a2a2f8de3382260f	MdePkg/Library/BaseFdtLib/libfdt	https://codeload.github.com/devicetree-org/pylibfdt/tar.gz/f48b96548e2d8baef79ae2d5a2a2f8de3382260f	6db3a73c6ef75464b6eaa9bcf45af9c38a404fa2110e970ed2640a2564be2afc
public-mipi-sys-t	370b5944c046bab043dd8b133727b2135af7747a	MdePkg/Library/MipiSysTLib/mipisyst	https://codeload.github.com/MIPI-Alliance/public-mipi-sys-t/tar.gz/370b5944c046bab043dd8b133727b2135af7747a	9fda3b9a78343ab2be6f06ce6396536e7e065abac29b47c8eb2e42cbb4c4f00b
transfer-list-library	cc54d78fec7de17fac2ec892ca958d386e14b0d2	MdePkg/Library/ArmTransferListLib/libtl	https://codeload.github.com/TF-Shared/transfer-list-library/tar.gz/cc54d78fec7de17fac2ec892ca958d386e14b0d2	979f13269f80b7caeb2df4455dd73aee3c3d9f56cfb98591c88808f87eb87832
libspdm	f55cf6d48ec69b4ac60a63903e9c6a2cb0fd155d	SecurityPkg/DeviceSecurity/SpdmLib/libspdm	https://codeload.github.com/DMTF/libspdm/tar.gz/f55cf6d48ec69b4ac60a63903e9c6a2cb0fd155d	a815aa38874d2c82255f379a7ee1eb07cccbb439a7788ff14316fce52d61a516
openssl	8cf17aaeb4599f8af87fefd810b5b5fee90fe69e	CryptoPkg/Library/OpensslLib/openssl	https://codeload.github.com/openssl/openssl/tar.gz/8cf17aaeb4599f8af87fefd810b5b5fee90fe69e	03154360ff8808ac38da7530cd69d211e105683e077e9835e48161493c3d0050
mbedtls	0bebf8b8c7f07abe3571ded48a11aa907a1ffb20	CryptoPkg/Library/MbedTlsLib/mbedtls	https://codeload.github.com/ARMmbed/mbedtls/tar.gz/0bebf8b8c7f07abe3571ded48a11aa907a1ffb20	61ac65f6362f898677b2a4cf2a769b41e4aee0985cb45f046d3b719388e5be59
EOF
}

[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || die "this build requires an Apple Silicon Mac"
for tool in clang llvm-ar llvm-objcopy llvm-dwarfdump; do
  [[ -x $llvm_bin/$tool ]] || die "missing $llvm_bin/$tool (brew install llvm@22)"
done
[[ -x $lld_bin/ld.lld ]] || die "missing $lld_bin/ld.lld (brew install lld@22; clang and lld must be the same major version for LTO)"
command -v iasl >/dev/null || die "iasl is unavailable (brew install acpica)"
for tool in curl make python3 shasum tar patch cc; do
  command -v "$tool" >/dev/null || die "required tool is unavailable: $tool"
done
[[ -f $patch_file ]] || die "missing $patch_file"
[[ $(shasum -a 256 "$patch_file" | cut -d' ' -f1) == "$patch_sha256" ]] || \
  die "the edk2 patch does not match its pin"

# edk2 records each module's build path in the firmware; a fixed path outside
# the home folder keeps the user's name and the checkout's place out of it.
scratch=/tmp/try-omakasebsd-edk2
rm -rf "$scratch"
mkdir -m 700 "$scratch"
trap 'rm -rf "$scratch"' EXIT

download_cache=${OMAKASEBSD_DOWNLOAD_CACHE:-}

fetch() { # name url sha256 output
  local name=$1 url=$2 sha=$3 out=$4
  if [[ -n $download_cache && -f $download_cache/$name &&
        $(shasum -a 256 "$download_cache/$name" | cut -d' ' -f1) == "$sha" ]]; then
    cp "$download_cache/$name" "$out"
    return
  fi
  log "Downloading $name"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$out" "$url"
  [[ $(shasum -a 256 "$out" | cut -d' ' -f1) == "$sha" ]] || die "$name does not match its pin"
  if [[ -n $download_cache ]]; then
    mkdir -p "$download_cache" && cp "$out" "$download_cache/$name.partial" &&
      mv -f "$download_cache/$name.partial" "$download_cache/$name" || true
  fi
}

edk2_archive="$scratch/edk2-$edk2_commit.tar.gz"
fetch "edk2-$edk2_commit.tar.gz" \
  "https://codeload.github.com/tianocore/edk2/tar.gz/$edk2_commit" "$edk2_sha256" "$edk2_archive"
tar -xzf "$edk2_archive" -C "$scratch"
edk2="$scratch/edk2-$edk2_commit"
[[ -f $edk2/edksetup.sh ]] || die "the edk2 archive is incomplete"

while IFS=$'\t' read -r name commit path url sha; do
  archive="$scratch/$name-$commit.tar.gz"
  [[ -f $archive ]] || fetch "$name-$commit.tar.gz" "$url" "$sha" "$archive"
  mkdir -p "$edk2/$path"
  tar -xzf "$archive" -C "$edk2/$path" --strip-components=1
done < <(submodules)

patch -d "$edk2" -p1 -f -s -i "$patch_file"

export PATH="$llvm_bin:$lld_bin:/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v python3)"):$(dirname "$(command -v iasl)")"
export WORKSPACE="$edk2"
# The edk2 commit time, so the image does not carry the build time.
export SOURCE_DATE_EPOCH=1794923653
export PYTHON_COMMAND=python3
export CLANG_BIN="$llvm_bin/"
export CLANGDWARF_BIN="$llvm_bin/"
export LLD_BIN="$lld_bin/"

log "Building BaseTools"
make -C "$edk2/BaseTools/Source/C" -j "$(sysctl -n hw.ncpu)" >"$scratch/basetools.log" 2>&1 || {
  tail -40 "$scratch/basetools.log" >&2
  die "BaseTools did not build"
}

log "Building ArmVirtQemu (AARCH64, RELEASE, CLANGDWARF)"
(
  cd "$edk2"
  set +u
  # shellcheck disable=SC1091
  source edksetup.sh >/dev/null
  set -u
  build -a AARCH64 -t CLANGDWARF -b RELEASE -p ArmVirtPkg/ArmVirtQemu.dsc \
    -n "$(sysctl -n hw.ncpu)" \
    -D NETWORK_HTTP_BOOT_ENABLE=FALSE -D NETWORK_TLS_ENABLE=FALSE \
    -D TPM2_ENABLE=FALSE -D SECURE_BOOT_ENABLE=FALSE \
    --pcd gEfiMdePkgTokenSpaceGuid.PcdDebugPrintErrorLevel=0x80000000
)

code="$edk2/Build/ArmVirtQemu-AARCH64/RELEASE_CLANGDWARF/FV/QEMU_EFI.fd"
[[ -f $code ]] || die "the build did not produce QEMU_EFI.fd"
mkdir -p "$output"
cp "$code" "$output/edk2-aarch64-code.fd.partial"
size=$(stat -f %z "$output/edk2-aarch64-code.fd.partial")
((size <= 67108864)) || die "QEMU_EFI.fd is larger than 64 MiB"
truncate -s 64m "$output/edk2-aarch64-code.fd.partial"
mv -f "$output/edk2-aarch64-code.fd.partial" "$output/edk2-aarch64-code.fd"
chmod 0644 "$output/edk2-aarch64-code.fd"
install -m 0644 "$edk2/License.txt" "$output/edk2-licenses.txt"
(cd "$output" && shasum -a 256 edk2-aarch64-code.fd edk2-licenses.txt >SHA256SUMS)
log "UEFI firmware with bochs-display support built in $output"
