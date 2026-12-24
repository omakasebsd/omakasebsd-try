#!/bin/bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: macos/build-qemu-gpu-runtime.sh [--archive-dir DIR]

Build the pinned, patched QEMU for macOS 15.0 with the Cocoa display
(without OpenGL), then relocate, sign, validate, and atomically stage it at:
  macos/.build/qemu-gpu-runtime

The build is Apple-Silicon/HVF-only. It enables Cocoa, SLIRP user networking
and libusb passthrough. It has no OpenGL, VirGL, audio or virtio-9p: the
OpenBSD guest renders in software on bochs-display. All downloaded source
archives and wheels are immutable and checksum-pinned; scratch sources are
removed on every exit.

Set OMAKASEBSD_RUNTIME_BUILD_JOBS to a positive integer to bound compilation.
With --archive-dir, reuse already-downloaded pinned archives from DIR. Every
archive is copied into private scratch space and checksum-verified before use.
EOF
}

# Use the guarded array expansions below: Bash 3.2 treats an empty array as
# unbound under nounset, even when it has been initialized.
ninja_jobs=()
if [[ -n ${OMAKASEBSD_RUNTIME_BUILD_JOBS:-} ]]; then
  [[ $OMAKASEBSD_RUNTIME_BUILD_JOBS =~ ^[1-9][0-9]{0,5}$ ]] || {
    echo 'qemu-source-build: OMAKASEBSD_RUNTIME_BUILD_JOBS must be a positive integer' >&2
    exit 64
  }
  ninja_jobs=(-j "$OMAKASEBSD_RUNTIME_BUILD_JOBS")
fi

archive_cache=
while (($#)); do
  case "$1" in
    --archive-dir)
      (($# >= 2)) || { usage >&2; exit 64; }
      [[ -z $archive_cache ]] || { usage >&2; exit 64; }
      archive_cache=$2
      shift 2
      ;;
    --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 64
      ;;
  esac
done

native_dir=$(cd "$(dirname "$0")" && pwd -P)
patch_dir="$native_dir/patches"
prepare_runtime="$native_dir/prepare-qemu-gpu-runtime.sh"
pinned_bottles="$native_dir/pinned-runtime-bottles.sh"
scratch_parent="$native_dir/.build"

# The Cocoa patches build on each other, so they stay in this order. The
# texture-borrowing, GPU-resolution, multi-display and guest-layout patches
# only carry GL and virtio-gpu code that this build compiles out; the later
# Cocoa patches apply on top of them.
qemu_patches() {
  cat <<'EOF'
qemu-texture-borrowing-11.1.patch b8e107ecd82813854bac7f6bb110722f52937d64b6f98611c4dd02842977fc2f
qemu-gpu-spike-resolution-fix.patch b554e1ef9910d0891d69ee0fe84e479559c057dc28291e36e1524031808fc69f
qemu-cocoa-product-identity.patch 85eaafda1d0f71b8cb8348cdc8135b42cd719b6e62847734b0004ca4b511df8d
qemu-cocoa-dynamic-display.patch 1ce59350b6b8e6842bc0c9ca34c97f54cb75e85e2d7b35e5b483858654c4d693
qemu-cocoa-immersive-mode.patch 2462463932f7db0d659f754f7f9c182884564dbcd7d4b8e523f1b57f0bd9fe5b
qemu-cocoa-full-grab-focus.patch 4da9a9fd3017b2a9abcdacd449ad6907fd1cd415328598f3a35b895b15b0b072
qemu-cocoa-full-grab-reenable.patch e331f329afd45d61b130037119bd4099e0f618b42313f0f712ca40ab251b3de7
qemu-cocoa-host-keys.patch c069aeee434ad7e21862fd8ede341b622a5e0235a174c39e095ed5175c5fe921
qemu-cocoa-media-keys.patch eb26c8ea01f8a7dcd1508e73a326aa6dcc440afae51e77e38acaf5c04ab2fecf
qemu-cocoa-pause-ownership.patch 1a5729b36eb3e437395d41883a10c3c652df71d289d5df84d95aebd49c78a8f0
qemu-darwin-strchrnul-compat.patch ec1048dd0e8ebe53bf7e8a3bca9bf2f5f4336cd607d4cd077437470e9a32094a
qemu-hvf-free-page-reclaim.patch 5d422130996b99145d017d4429df660a07c757388ef7d52cba389766c18b0acf
qemu-hvf-mapped-sections.patch 2991378d565faeaf114bb5948bfa9ad05c39b078e4e1f4c2a674c3283800fab0
qemu-hvf-dirty-log-page-align.patch deb9b7fd7f5ed9f2abda5726c32790920e7d7a694e6f81361fb246bbefdf0119
qemu-cocoa-pinch-zoom.patch 618c17eef1c2ab97d48ed82b58d9fa2b727ea3f26a0d30225199ac97985a9f06
qemu-cocoa-precise-scroll.patch 54252b3b19358aa7e2c75d5f50775a7f488ef2d8b4db8723ba4768b56316a78f
qemu-cocoa-iso-section-grave-swap.patch 57f33a5fb08fb90a7813b13bb7037a13198e4d7db230085b1faa28b284cf2387
qemu-cocoa-injected-text.patch 18d64d52f715d0cf1b2b6d1761059371e1859ee61faf3cc4800e2effc1ed4dd1
qemu-usb-host-exact-bus.patch 5e39159171295c566d014a1ef2744130f80fa02b742c349fa47373b00ae697ec
qemu-cocoa-minimum-guest-size.patch f01e20999bf87821639c93f3489eb093b292c48b107a14ba4fbdad5cbf5840a5
qemu-cocoa-no-app-nap.patch af5f7c5c04da1293dcfcd752c60bfd258357bd72427492ea81c834ededa39967
qemu-darwin-main-loop-qos.patch a8e7dbdf602b9451123fe55a6a714c816dbcc5c94811d85dbbaedda473647e49
qemu-cocoa-notch.patch 6b66cd1110dd497db93163ac888d8fbf0cf34d517ea0f1022c99d0629bc3c52f
qemu-cocoa-command-chord-hold.patch d2a6cc3827ddac15f5baa063b36ab857b9571221ca1ce4ef25896cae914ff9f6
qemu-cocoa-touch-scroll.patch e4aa6c3661ee9265724a6236153630ed3870ef5e6f21e5cfe7af3023b6c870e4
qemu-cocoa-korean-caps-lock.patch 2de69757123f964dcd9a2ebda8de29ac9218f9638e2e30b73a740a6de0b6a355
qemu-cocoa-pointer-mapping.patch 1c6980ae5f57b23214cfce48780ffef12d18404790ab293307b3ca888ed04547
qemu-cocoa-pointer-keeps-modifiers.patch 26da2f6937cd36f79cb2b94ef273009cce95140a1fd825917ac57b98ea13edec
qemu-cocoa-multi-display.patch 9cf821bbc00ee9ae94c67e68bd5b6bd50b8448c83e67ca3d1840987e09bb06e5
qemu-cocoa-guest-layout.patch db7a452e8c473ddd9885c892acd995dac790bea7af5f826cfa613d88cc5ab295
qemu-cocoa-host-shortcuts.patch 4b86b2a182595c7d8d3722d008f4cf823ddcab0688f28640a4c6592e574894f7
qemu-cocoa-release-key.patch d82f09081a86a4cc653db64bc50be5554576b92c77ff22bccae5b95e1498b16d
qemu-cocoa-without-opengl.patch 1b8e6dea966819eaa8a00f7c557630f91cee22dce5ff7b82dfbe0bdf3d07caf2
qemu-omakasebsd-identity.patch b0b8d81bccf66a2e5b7fc0afd2a9aedac5fb88ba4ce0831b6a59a9c827fc44d7
qemu-cocoa-quit-powers-down.patch 9a21327a8b3eeb3550009fe446174cba2498a4693455a52ff210923323bffb5b
qemu-bochs-display-follows-window.patch 013a4ae29822af5c104acb7b3be12505eb0862efdbe3ccbc796fd0296695488c
qemu-cocoa-whole-pixel-scaling.patch 1e74b1ca2b891274d738e180ff39cf0a6fce187c90873554a516fa07e9060fdf
qemu-cocoa-guest-draws-pointer.patch 4d2dfa260d8caf30361d8a820457b0b95d4b33329c2f3a748a1b4be02ee97559
qemu-cocoa-top-bar.patch c8847c0398b1d644d57920074ef7db6b997f192f5eca79e0298e7d3f4fd739dd
EOF
}

slirp_patches() {
  cat <<'EOF'
libslirp-darwin-icmp-matching.patch 6f950af012259578bbabef29531cfded3e2426314519509e6902e24531289a0e
libslirp-ipv4-udp-translation.patch 0a9fc08ad2da35009ba2ff5447b00dadf02f18b17941509c6b2b96e73acda4bc
libslirp-darwin-async-close.patch f9e456afb54f50dbc5dafe5d5215b4e5848b8fab70eacab1e1931f7de39951b1
EOF
}

qemu_commit=c3d48b7d1e89604920e5b81b91140c2ad39a1943
qemu_root="qemu-$qemu_commit"
qemu_archive_name="$qemu_root.tar.gz"
qemu_url="https://gitlab.com/qemu-project/qemu/-/archive/$qemu_commit/$qemu_archive_name"
qemu_sha256=7563781d7dec46f11509801e027f852597235d29ca7afa44a07ed9d8b108b8cd

# Pin the commit behind v4.9.7 so a moved tag cannot change the source archive.
slirp_commit=ce12dcddf710a71dc0de6450ec95edbadf8e9f66
slirp_source_root="libslirp-$slirp_commit"
slirp_archive_name="$slirp_source_root.tar.gz"
slirp_url="https://gitlab.com/qemu-project/libslirp/-/archive/$slirp_commit/$slirp_archive_name"
slirp_sha256=8980b037e16d9964b87945298568d4266bf6b8b7ea5a6eb28ce1b09112a38056
meson_root=meson-1.9.0
meson_archive_name="$meson_root.tar.gz"
meson_url="https://github.com/mesonbuild/meson/releases/download/1.9.0/$meson_archive_name"
meson_sha256=cd27277649b5ed50d19875031de516e270b22e890d9db65ed9af57d18ebc498d
macos_deployment_target=15.0

keycodemap_commit=f5772a62ec52591ff6870b7e8ef32482371f22c6
keycodemap_root="keycodemapdb-$keycodemap_commit"
keycodemap_archive_name="$keycodemap_root.tar.gz"
keycodemap_url="https://gitlab.com/qemu-project/keycodemapdb/-/archive/$keycodemap_commit/$keycodemap_archive_name"
keycodemap_sha256=d014b53382dbb17b8196ad12f50de7f20d0ef1b9f7d54b0be51a6cbb14209195

# git.kernel.org refuses scripted snapshot downloads; GitHub's mirror serves
# the byte-identical archive for the same commit.
dtc_commit=b6910bec11614980a21e46fbccc35934b671bd81
dtc_root="dtc-$dtc_commit"
dtc_archive_name="$dtc_root.tar.gz"
dtc_url="https://codeload.github.com/dgibson/dtc/tar.gz/$dtc_commit"
dtc_sha256=e115f987eec23a1ba25150a46ced1675de3716072d3b4905afb3a9cda0f007c7

ninja_version=1.13.0
ninja_archive_name=ninja-1.13.0-py3-none-macosx_10_9_universal2.whl
ninja_url="https://files.pythonhosted.org/packages/3c/74/d02409ed2aa865e051b7edda22ad416a39d81a84980f544f8de717cab133/$ninja_archive_name"
ninja_sha256=fa2a8bfc62e31b08f83127d1613d10821775a0eb334197154c4d6067b7068ff1

setuptools_archive_name=setuptools-84.0.0-py3-none-any.whl
setuptools_url="https://files.pythonhosted.org/packages/95/9c/c510029fc6ef33a6275cd2c5d3cecd6613dfd6aa401d57c54f1c18852ccf/$setuptools_archive_name"
setuptools_sha256=51a52592b3b99e102b609654876bd65f19f999935166d1352678931132b0c670

# wheel 0.48 resolves `packaging` at install time and mkvenv runs offline, so
# the vendored set must carry it; no Mac ships it with the system Python.
packaging_archive_name=packaging-26.3-py3-none-any.whl
packaging_url="https://files.pythonhosted.org/packages/63/34/ba1c580383c9eada3711951fef0795c80b829a078d72188184bcab9dd527/$packaging_archive_name"
packaging_sha256=d7193f7c8e4e93f444fde0262bf90af30e16fa0ad0ad44cb553c87339b23cd1c

wheel_archive_name=wheel-0.48.0-py3-none-any.whl
wheel_url="https://files.pythonhosted.org/packages/2e/29/69cfbb602cd91690c55d38ba9fe53e6a7e76a6fa647bf38f19c138d25449/$wheel_archive_name"
wheel_sha256=3217dcc807155e45db462d7ef2431f5ddda0d7273b700d05a67b271ceb1287ab

pip_archive_name=pip-26.2.1-py3-none-any.whl
pip_url="https://files.pythonhosted.org/packages/f3/6e/1736e5b4ae2b778ef2f81c47d797de9f891d4d8acb047a24ca37a60294dd/$pip_archive_name"
pip_sha256=71138adf1f4ca900cdb7d289c21b7494329f2332b6d85f0e1c42108c0384ed3e

die() {
  echo "qemu-source-build: $*" >&2
  exit 1
}

log() {
  echo "[qemu-source-build] $*"
}

[[ -f $pinned_bottles && ! -L $pinned_bottles ]] || {
  echo "qemu-source-build: missing pinned bottle manifest: $pinned_bottles" >&2
  exit 1
}
# shellcheck source=macos/pinned-runtime-bottles.sh
source "$pinned_bottles"

for tool in awk bash chmod curl ditto file grep install mkdir mktemp patch \
  pkg-config python3 rm sed shasum sw_vers tar uname; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool is unavailable: $tool"
done
for tool in /usr/bin/ar /usr/bin/ranlib; do
  [[ -x $tool ]] || die "required tool is unavailable: $tool"
done

[[ $(uname -s) == Darwin ]] || die "this source build requires macOS"
[[ $(uname -m) == arm64 ]] || die "this source build requires Apple Silicon (arm64)"
macos_major=$(sw_vers -productVersion | awk -F. '{ print $1 }')
[[ $macos_major =~ ^[0-9]+$ ]] || die "could not determine the macOS version"
((macos_major >= 15)) || die "the pinned bottles require macOS 15 or newer"
[[ -x $prepare_runtime && ! -L $prepare_runtime ]] || \
  die "missing runtime preparation script: $prepare_runtime"
if [[ -n $archive_cache ]]; then
  [[ $archive_cache == /* ]] || die "--archive-dir must be an absolute path"
  [[ -d $archive_cache && ! -L $archive_cache ]] || \
    die "--archive-dir must name a regular directory: $archive_cache"
fi

work_dir=
remove_work_dir() {
  local path=$1
  [[ -n $path && ( -e $path || -L $path ) ]] || return 0
  [[ $path == "$scratch_parent"/qemu-source-build.* ]] || \
    die "refusing to remove unexpected scratch path: $path"
  rm -rf -- "$path"
}

cleanup() {
  local exit_status=$?
  trap - EXIT HUP INT TERM
  [[ -z $work_dir ]] || remove_work_dir "$work_dir" || true
  exit "$exit_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$scratch_parent"
work_dir=$(mktemp -d "$scratch_parent/qemu-source-build.XXXXXX")
archive_dir="$work_dir/archives"
listing_dir="$work_dir/listings"
source_parent="$work_dir/source"
dependency_root="$work_dir/dependencies"
tool_root="$work_dir/tools"
mkdir -p "$archive_dir" "$listing_dir" "$source_parent" "$dependency_root" "$tool_root"

download_and_verify() {
  local label=$1
  local url=$2
  local expected_sha=$3
  local output=$4
  local actual_sha

  if pinned_download_from_cache "$expected_sha" "$output"; then
    log "Using the downloaded $label"
    return
  fi
  log "Downloading $label"
  # GitLab refuses some curl versions' default User-Agent.
  curl --fail --location --silent --show-error --user-agent curl/8 \
    --proto '=https' --tlsv1.2 --retry 3 --retry-all-errors --connect-timeout 20 \
    --output "$output" "$url"
  actual_sha=$(shasum -a 256 "$output" | awk '{ print $1 }')
  [[ $actual_sha == "$expected_sha" ]] || \
    die "$label checksum mismatch: expected $expected_sha, got $actual_sha"
  pinned_download_to_cache "$output"
}

obtain_and_verify() {
  local label=$1
  local url=$2
  local expected_sha=$3
  local output=$4
  local cached
  local actual_sha

  if [[ -z $archive_cache ]]; then
    download_and_verify "$label" "$url" "$expected_sha" "$output"
    return
  fi

  cached="$archive_cache/${output##*/}"
  [[ -f $cached && ! -L $cached ]] || \
    die "archive cache is missing a regular ${output##*/}"
  actual_sha=$(shasum -a 256 "$cached" | awk '{ print $1 }')
  [[ $actual_sha == "$expected_sha" ]] || \
    die "$label cache checksum mismatch: expected $expected_sha, got $actual_sha"
  log "Using cached $label"
  install -m 0644 "$cached" "$output"
}

verify_file_sha() {
  local label=$1
  local path=$2
  local expected=$3
  local actual

  [[ -f $path && ! -L $path ]] || die "missing $label: $path"
  actual=$(shasum -a 256 "$path" | awk '{ print $1 }') || \
    die "could not hash $label"
  [[ $actual == "$expected" ]] || \
    die "$label checksum mismatch: expected $expected, got $actual"
}

apply_pinned_patches() {
  local target=$1
  local name
  local sha

  while read -r name sha; do
    verify_file_sha "$name" "$patch_dir/$name" "$sha"
    patch -d "$target" -p1 -f -s -i "$patch_dir/$name" || die "$name does not apply"
  done
}

validate_tar_root() {
  local label=$1
  local archive=$2
  local expected_root=$3
  local listing=$4
  local member

  tar -tzf "$archive" >"$listing" || die "$label is not a readable gzip tar archive"
  [[ -s $listing ]] || die "$label archive is empty"
  while IFS= read -r member; do
    member=${member#./}
    case "$member" in
      ""|/*|..|../*|*/..|*/../*) die "$label contains an unsafe path: $member" ;;
    esac
    case "$member" in
      "$expected_root"|"$expected_root/"|"$expected_root/"*) ;;
      *) die "$label contains a path outside $expected_root: $member" ;;
    esac
  done <"$listing"
}

slirp_archive="$archive_dir/$slirp_archive_name"
meson_archive="$archive_dir/$meson_archive_name"
qemu_archive="$archive_dir/$qemu_archive_name"
keycodemap_archive="$archive_dir/$keycodemap_archive_name"
dtc_archive="$archive_dir/$dtc_archive_name"
ninja_archive="$archive_dir/$ninja_archive_name"
setuptools_archive="$archive_dir/$setuptools_archive_name"
wheel_archive="$archive_dir/$wheel_archive_name"
packaging_archive="$archive_dir/$packaging_archive_name"
pip_archive="$archive_dir/$pip_archive_name"

obtain_and_verify "libslirp source" "$slirp_url" "$slirp_sha256" "$slirp_archive"
obtain_and_verify "Meson" "$meson_url" "$meson_sha256" "$meson_archive"
obtain_and_verify "QEMU $qemu_commit" "$qemu_url" "$qemu_sha256" "$qemu_archive"
obtain_and_verify "keycodemapdb $keycodemap_commit" "$keycodemap_url" "$keycodemap_sha256" "$keycodemap_archive"
obtain_and_verify "dtc $dtc_commit" "$dtc_url" "$dtc_sha256" "$dtc_archive"
obtain_and_verify "Ninja $ninja_version" "$ninja_url" "$ninja_sha256" "$ninja_archive"
while IFS=$'\t' read -r formula version archive_name archive_root archive_sha; do
  pinned_bottle_obtain \
    "$formula" "$formula $version" "$archive_sha" \
    "$archive_dir/$archive_name" "$archive_cache"
  pinned_bottle_validate_archive \
    "$formula $version" "$archive_dir/$archive_name" "$archive_root"
done < <(pinned_core_bottle_manifest)

obtain_and_verify "setuptools" "$setuptools_url" "$setuptools_sha256" "$setuptools_archive"
obtain_and_verify "wheel" "$wheel_url" "$wheel_sha256" "$wheel_archive"
obtain_and_verify "packaging" "$packaging_url" "$packaging_sha256" "$packaging_archive"
obtain_and_verify "pip" "$pip_url" "$pip_sha256" "$pip_archive"

validate_tar_root "QEMU $qemu_commit" "$qemu_archive" "$qemu_root" "$listing_dir/qemu.txt"
validate_tar_root "keycodemapdb" "$keycodemap_archive" "$keycodemap_root" "$listing_dir/keycodemapdb.txt"
validate_tar_root "dtc" "$dtc_archive" "$dtc_root" "$listing_dir/dtc.txt"
validate_tar_root "libslirp source" "$slirp_archive" "$slirp_source_root" "$listing_dir/slirp.txt"
validate_tar_root "Meson" "$meson_archive" "$meson_root" "$listing_dir/meson.txt"

tar -xzf "$slirp_archive" -C "$source_parent"
tar -xzf "$meson_archive" -C "$tool_root"
log "Applying the libslirp patches"
slirp_patches | apply_pinned_patches "$source_parent/$slirp_source_root"
tar -xzf "$qemu_archive" -C "$source_parent"
while IFS=$'\t' read -r formula version archive_name archive_root archive_sha; do
  tar -xzf "$archive_dir/$archive_name" -C "$dependency_root"
done < <(pinned_core_bottle_manifest)

source_dir="$source_parent/$qemu_root"
[[ -f $source_dir/configure && -f $source_dir/ui/cocoa.m ]] || \
  die "QEMU source archive is incomplete"

install -m 0644 "$setuptools_archive" "$wheel_archive" "$pip_archive" \
  "$packaging_archive" "$source_dir/python/wheels/"

mkdir -p "$source_dir/subprojects/keycodemapdb" "$source_dir/subprojects/dtc"
tar -xzf "$keycodemap_archive" -C "$source_dir/subprojects/keycodemapdb" --strip-components=1
tar -xzf "$dtc_archive" -C "$source_dir/subprojects/dtc" --strip-components=1

log "Applying the QEMU patches"
qemu_patches | apply_pinned_patches "$source_dir"

glib_root="$dependency_root/$PINNED_GLIB_ROOT"
pixman_root="$dependency_root/$PINNED_PIXMAN_ROOT"
slirp_root="$dependency_root/$PINNED_LIBSLIRP_ROOT"
libusb_root="$dependency_root/$PINNED_LIBUSB_ROOT"
gettext_root="$dependency_root/$PINNED_GETTEXT_ROOT"
pcre2_root="$dependency_root/$PINNED_PCRE2_ROOT"
zstd_root="$dependency_root/$PINNED_ZSTD_ROOT"
lz4_root="$dependency_root/$PINNED_LZ4_ROOT"
xz_root="$dependency_root/$PINNED_XZ_ROOT"
for directory in \
  "$glib_root" "$pixman_root" "$slirp_root" "$libusb_root" \
  "$gettext_root" "$pcre2_root" "$zstd_root" "$lz4_root" "$xz_root"; do
  [[ -d $directory && ! -L $directory ]] || die "missing extracted dependency: $directory"
done

# Bottle pkg-config files contain Homebrew relocation placeholders. Point only
# this private build at the verified extracted headers and libraries.
for pc_file in "$glib_root"/lib/pkgconfig/*.pc; do
  sed -i '' \
    -e "s|@@HOMEBREW_CELLAR@@/$PINNED_GLIB_ROOT|$glib_root|g" \
    -e "s|@@HOMEBREW_PREFIX@@/opt/gettext|$gettext_root|g" \
    "$pc_file"
done
for pc_file in "$pixman_root"/lib/pkgconfig/*.pc; do
  sed -i '' "s|@@HOMEBREW_CELLAR@@/$PINNED_PIXMAN_ROOT|$pixman_root|g" "$pc_file"
done
for pc_file in "$slirp_root"/lib/pkgconfig/*.pc; do
  sed -i '' "s|@@HOMEBREW_CELLAR@@/$PINNED_LIBSLIRP_ROOT|$slirp_root|g" "$pc_file"
done
for pc_file in "$pcre2_root"/lib/pkgconfig/*.pc; do
  sed -i '' "s|@@HOMEBREW_CELLAR@@/$PINNED_PCRE2_ROOT|$pcre2_root|g" "$pc_file"
done
for pc_file in "$libusb_root"/lib/pkgconfig/*.pc; do
  sed -i '' "s|@@HOMEBREW_CELLAR@@/$PINNED_LIBUSB_ROOT|$libusb_root|g" "$pc_file"
done

ditto -x -k "$ninja_archive" "$tool_root"
ninja="$tool_root/ninja-$ninja_version.data/scripts/ninja"
[[ -f $ninja && ! -L $ninja ]] || die "pinned Ninja wheel is missing its executable"
chmod 0755 "$ninja"

pkg_config_libdir="$glib_root/lib/pkgconfig:$pixman_root/lib/pkgconfig:$slirp_root/lib/pkgconfig:$pcre2_root/lib/pkgconfig:$libusb_root/lib/pkgconfig"
private_libraries="$glib_root/lib:$pixman_root/lib:$slirp_root/lib:$gettext_root/lib:$pcre2_root/lib:$libusb_root/lib"

require_private_pkg_version() {
  local package=$1
  local expected=$2
  local actual

  actual=$(env PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$pkg_config_libdir" \
    pkg-config --modversion "$package" 2>/dev/null) || \
    die "private dependency set is missing pkg-config dependency: $package $expected"
  [[ $actual == "$expected" ]] || \
    die "$package version mismatch: expected $expected, got $actual"
}

require_private_pkg_version glib-2.0 2.88.3
require_private_pkg_version pixman-1 0.46.4
require_private_pkg_version slirp 4.9.7
require_private_pkg_version libusb-1.0 1.0.30

# GNU ar from Homebrew binutils writes archives Apple's linker rejects.
export AR=/usr/bin/ar RANLIB=/usr/bin/ranlib

# Build against the same pinned private GLib used by QEMU; never use host libraries.
slirp_build="$source_parent/$slirp_source_root/build"
meson="$tool_root/$meson_root/meson.py"
log "Building patched libslirp 4.9.7 for macOS $macos_deployment_target"
env MACOSX_DEPLOYMENT_TARGET="$macos_deployment_target" \
  PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$pkg_config_libdir" \
  DYLD_LIBRARY_PATH="$private_libraries" \
  PATH="$(dirname "$ninja"):$PATH" \
  CFLAGS="-mmacosx-version-min=$macos_deployment_target -Werror=unguarded-availability-new -ffile-prefix-map=$source_parent=src" \
  LDFLAGS="-mmacosx-version-min=$macos_deployment_target -Wl,-headerpad_max_install_names" \
  python3 "$meson" setup "$slirp_build" "$source_parent/$slirp_source_root" \
    --prefix="$slirp_root" --libdir=lib --buildtype=release --wrap-mode=nodownload
"$ninja" ${ninja_jobs[@]+"${ninja_jobs[@]}"} -C "$slirp_build"
# The explicit build above completed the test binaries using our private Ninja.
env DYLD_LIBRARY_PATH="$slirp_build:$private_libraries" \
  python3 "$meson" test -C "$slirp_build" --no-rebuild --print-errorlogs
python3 "$meson" install -C "$slirp_build" --no-rebuild

build_dir="$source_dir/build"
mkdir "$build_dir"
log "Configuring QEMU 11.1.1 (HVF-only, Cocoa without OpenGL, SLIRP, libusb) for macOS $macos_deployment_target and newer"
(
  cd "$build_dir"
  env MACOSX_DEPLOYMENT_TARGET="$macos_deployment_target" \
    PKG_CONFIG_PATH= \
    PKG_CONFIG_LIBDIR="$pkg_config_libdir" \
    DYLD_LIBRARY_PATH="$private_libraries" \
    DYLD_FALLBACK_LIBRARY_PATH="$private_libraries" \
    ../configure \
      --prefix=/opt/try-omakasebsd-qemu \
      --target-list=aarch64-softmmu \
      --without-default-features \
      --enable-system \
      --enable-hvf \
      --disable-tcg \
      --enable-cocoa \
      --disable-opengl \
      --enable-pixman \
      --enable-slirp \
      --enable-fdt=internal \
      --audio-drv-list= \
      --enable-libusb \
      --disable-debug-info \
      --disable-werror \
      --disable-download \
      --disable-containers \
      --container-command=false \
      --extra-cflags="-mmacosx-version-min=$macos_deployment_target -Werror=unguarded-availability-new -ffile-prefix-map=$source_dir=qemu" \
      --extra-ldflags="-mmacosx-version-min=$macos_deployment_target" \
      --ninja="$ninja"
)

config_host="$build_dir/config-host.h"
[[ -f $config_host && ! -L $config_host ]] || die "QEMU configure did not create config-host.h"
if grep -Eq '^[[:space:]]*#define[[:space:]]+HAVE_STRCHRNUL([[:space:]]+1)?[[:space:]]*$' \
  "$config_host"; then
  die "QEMU incorrectly enabled the macOS 15.4-only strchrnul API"
fi
python3 - \
  "$build_dir/compile_commands.json" \
  "-mmacosx-version-min=$macos_deployment_target" \
  '-Werror=unguarded-availability-new' <<'PY'
import json
import shlex
import sys

path, deployment_flag, availability_flag = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as source:
        commands = json.load(source)
except (OSError, UnicodeError, json.JSONDecodeError) as error:
    raise SystemExit(f"qemu-source-build: cannot audit compile commands: {error}")
if not isinstance(commands, list) or not commands:
    raise SystemExit("qemu-source-build: compile command database is empty")
missing = []
for record in commands:
    if not isinstance(record, dict):
        missing.append("<invalid record>")
        continue
    arguments = record.get("arguments")
    if not isinstance(arguments, list):
        command = record.get("command")
        arguments = shlex.split(command) if isinstance(command, str) else []
    if deployment_flag not in arguments or availability_flag not in arguments:
        missing.append(str(record.get("file", "<unknown source>")))
if missing:
    examples = ", ".join(missing[:5])
    raise SystemExit(
        f"qemu-source-build: compatibility flags are missing from "
        f"{len(missing)} compile commands ({examples})"
    )
print(f"[qemu-source-build] Audited compatibility flags in {len(commands)} compile commands")
PY

log "Building qemu-system-aarch64"
env MACOSX_DEPLOYMENT_TARGET="$macos_deployment_target" \
  PKG_CONFIG_PATH= \
  PKG_CONFIG_LIBDIR="$pkg_config_libdir" \
  DYLD_LIBRARY_PATH="$private_libraries" \
  DYLD_FALLBACK_LIBRARY_PATH="$private_libraries" \
  "$ninja" ${ninja_jobs[@]+"${ninja_jobs[@]}"} -C "$build_dir" qemu-system-aarch64

qemu_binary="$build_dir/qemu-system-aarch64"
description=$(file -b "$qemu_binary")
[[ $description == *Mach-O* && $description == *arm64* ]] || \
  die "source build did not produce an arm64 Mach-O QEMU binary"

log "Relocating, capability-gating, signing, and publishing the runtime"
"$prepare_runtime" \
  --source-qemu "$qemu_binary" \
  --source-slirp "$slirp_root/lib/libslirp.0.dylib" \
  --archive-dir "$archive_dir"

log "Pinned patched runtime is ready; scratch source and archives will now be removed"
