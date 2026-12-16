#!/bin/bash
#
# Launches the OmakaseBSD VM: an OpenBSD/arm64 disk that owns its boot (edk2
# UEFI firmware on pflash, then OpenBSD's own EFI boot loader). See
# docs/architecture.md and docs/factory-image.md.
#
#   run-qemu-gpu.sh [--ephemeral | --reset-storage | --reset-storage-only] [GUEST_DIR]
#
# The app reads the progress lines ("[qemu-gpu] Launch phase: …", "Launch
# progress: …", "Reset phase: …", "Ready. QMP: …") and maps "run-qemu-gpu: …"
# errors.

set -euo pipefail

usage() {
  echo "Usage: run-qemu-gpu.sh [--ephemeral | --reset-storage | --reset-storage-only] [GUEST_DIR]" >&2
  exit 64
}

fail() {
  echo "run-qemu-gpu: $*" >&2
  exit 1
}

storage_mode=persistent
reset_only=0
case ${1:-} in
  --ephemeral) storage_mode=ephemeral; shift ;;
  --reset-storage) storage_mode=reset; shift ;;
  --reset-storage-only) storage_mode=reset; reset_only=1; shift ;;
  --*) usage ;;
esac
(($# <= 1)) || usage

if ((reset_only)); then
  echo '[qemu-gpu] Reset phase: checking' >&2
else
  echo '[qemu-gpu] Launch phase: checking' >&2
fi

case ${OMAKASEBSD_VM_DRY_RUN:-0} in 0) dry_run=0 ;; 1) dry_run=1 ;; *) fail "OMAKASEBSD_VM_DRY_RUN must be 0 or 1" ;; esac

# The first-run form's answers (FirstRunSeed.swift): a small raw disk the
# guest reads on the first boot of a new VM and then overwrites with zeros
# (try/firstboot in the OmakaseBSD repository). It holds the password, so
# it is moved into the run directory, which is deleted when QEMU stops, and
# attached only to a VM created now. Its contents are never printed.
seed_source=${OMAKASEBSD_VM_SEED:-}
unset OMAKASEBSD_VM_SEED
if [[ -n $seed_source ]]; then
  [[ $seed_source == /* && -f $seed_source && ! -L $seed_source && -O $seed_source ]] ||
    fail "OMAKASEBSD_VM_SEED must be an absolute path to a file of this user"
fi
seed_disk=''
discard_seed() {
  [[ -z $seed_source ]] || rm -f "$seed_source"
  seed_source=''
}
take_seed() {
  [[ -n $seed_source ]] || return 0
  if ((dry_run)); then
    seed_disk="$work_dir/seed.img"
    return 0
  fi
  seed_disk="$work_dir/seed.img"
  mv -f "$seed_source" "$seed_disk" 2>/dev/null || cp "$seed_source" "$seed_disk" || seed_disk=''
  chmod 600 "$seed_disk" 2>/dev/null || true
  discard_seed
}

script_dir=$(cd "$(dirname "$0")" && pwd -P)
resources_dir=$(cd "$script_dir/.." && pwd -P)
contents_dir=$(cd "$resources_dir/.." && pwd -P)
app_bundle=$(cd "$contents_dir/.." && pwd -P)
guest_input=${1:-"$resources_dir/guest"}
qemu_bin="$resources_dir/runtime/bin/Try OmakaseBSD"
native_bridge="$contents_dir/MacOS/omakasebsd-vm-helper"
zstd_bin="$resources_dir/runtime/bin/zstd"
firmware_code=${OMAKASEBSD_SHELL_FIRMWARE:-"$resources_dir/firmware/edk2-aarch64-code.fd"}

[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]] || fail "requires an Apple Silicon Mac"
macos_major=$(sw_vers -productVersion | cut -d. -f1)
[[ $macos_major =~ ^[0-9]+$ ]] && ((macos_major >= 15)) || fail "requires macOS 15 or newer"
[[ -d $guest_input && ! -L $guest_input ]] || fail "guest directory is missing or unsafe: $guest_input"
guest_dir=$(cd "$guest_input" && pwd -P)

case ${OMAKASEBSD_VM_INSPECT_ONLY:-0} in
  0) codesign --verify --deep --strict "$app_bundle" >/dev/null 2>&1 ||
       fail "the installed app is damaged or has an invalid code signature" ;;
  1) ;;
  *) fail "OMAKASEBSD_VM_INSPECT_ONLY must be 0 or 1" ;;
esac
[[ -f $qemu_bin && -x $qemu_bin && -f $native_bridge && -x $native_bridge && -f $zstd_bin && -x $zstd_bin ]] ||
  fail "the bundled runtime is incomplete"
[[ -f $firmware_code && ! -L $firmware_code ]] || fail "the bundled UEFI firmware is missing: $firmware_code"

# --- the factory ---------------------------------------------------------------
factory="$guest_dir/factory.json"
[[ -f $factory && ! -L $factory ]] || fail "the guest directory has no factory.json"
factory_field() {
  /usr/bin/plutil -extract "$1" raw -o - "$factory" 2>/dev/null
}
[[ $(factory_field kind) == omakasebsd-factory && $(factory_field format) == 1 ]] ||
  fail "unsupported factory format"
[[ $(factory_field boot) == uefi ]] || fail "the factory does not boot through UEFI"
compressed_name=$(factory_field compressed.path)
compressed_sha=$(factory_field compressed.sha256)
disk_sha=$(factory_field disk.sha256)
disk_bytes=$(factory_field disk.bytes)
[[ $compressed_name =~ ^[A-Za-z0-9._-]+\.img\.zst$ && $compressed_sha =~ ^[0-9a-f]{64}$ &&
  $disk_sha =~ ^[0-9a-f]{64}$ && $disk_bytes =~ ^[1-9][0-9]*$ ]] || fail "the factory manifest is invalid"
# The bytes the decompressed disk occupies: the factory may say, from its
# blocks that are not all zeros; otherwise assume half the disk.
disk_data_bytes=$(factory_field disk.data_bytes) || disk_data_bytes=
[[ $disk_data_bytes =~ ^[0-9]{1,15}$ ]] && ((disk_data_bytes <= disk_bytes)) || disk_data_bytes=$((disk_bytes / 2))
compressed="$guest_dir/$compressed_name"
# A release app downloads the compressed factory instead of carrying it
# (FactoryImageDownload.swift) and names the verified copy here. It is only
# read when a new VM disk needs the factory.
if [[ ! -e $compressed && ! -L $compressed ]]; then
  compressed=${OMAKASEBSD_VM_FACTORY_IMAGE:-}
  [[ -z $compressed || ($compressed == /* && $compressed != *$'\n'*) ]] ||
    fail "OMAKASEBSD_VM_FACTORY_IMAGE must be an absolute path"
fi
factory_identity=$disk_sha

if [[ ${OMAKASEBSD_VM_INSPECT_ONLY:-0} == 1 ]]; then
  printf '%s\t%s\n' "$factory_identity" "$disk_bytes"
  exit 0
fi

# --- storage -----------------------------------------------------------------
volume_filesystem() {
  if [[ -n ${OMAKASEBSD_VM_TEST_FS_TYPE:-} ]]; then
    printf '%s\n' "$OMAKASEBSD_VM_TEST_FS_TYPE"
    return
  fi
  local device
  device=$(/bin/df -P "$1" 2>/dev/null | awk 'NR == 2 { print $1 }')
  [[ -n $device ]] || return 1
  # "<device> on <mount point> (<type>, …)"; the mount point may contain spaces.
  /sbin/mount | awk -v prefix="$device on " 'index($0, prefix) == 1 { print; exit }' |
    sed -E 's/.* \(([^,)]+)[,)].*/\1/'
}
free_bytes() {
  if [[ -n ${OMAKASEBSD_VM_TEST_FREE_BYTES:-} ]]; then
    printf '%s\n' "$OMAKASEBSD_VM_TEST_FREE_BYTES"
    return
  fi
  local kibibytes
  kibibytes=$(/bin/df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print $4 }')
  [[ $kibibytes =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$((kibibytes * 1024))"
}
require_free_space() { # path bytes
  local available
  available=$(free_bytes "$1") || fail "cannot determine free space on the volume holding $1"
  ((available >= $2)) ||
    fail "not enough free space for the OmakaseBSD VM: $(($2 / 1048576)) MiB required, $((available / 1048576)) MiB available"
}

# The storage folder's marker: a private regular file holding exactly the
# token. The app's folder picker applies the same rules
# (StorageLocationPolicy.hasValidRootMarker, StorageMarkerAgreementTests).
valid_root_marker() { # path
  [[ -f $1 && ! -L $1 && $(stat -f %u "$1") == "$(id -u)" && $(stat -f %Lp "$1") == 600 &&
    $(<"$1") == omakasebsd-vm-storage-root-v1 ]]
}

# Resolves and checks the storage folder and takes the persistent VM's lock.
open_storage() {
  state_root=${OMAKASEBSD_VM_STATE_ROOT:-"$HOME/Library/Application Support/Try OmakaseBSD/VM/v1"}
  [[ $state_root == /* && $state_root != *$'\n'* && $state_root != *$'\r'* ]] ||
    fail "the VM storage location must be an absolute single-line path"
  case ${state_root%/} in
    '' | /Users | /Volumes | /private | /private/tmp | /tmp) fail "refusing an unsafe VM storage location: $state_root" ;;
  esac
  umask 077
  mkdir -p "$state_root"
  chmod 700 "$state_root"
  state_root=$(cd "$state_root" && pwd -P)
  [[ $(stat -f %u "$state_root") == "$(id -u)" ]] || fail "the VM storage folder is not owned by this user: $state_root"

  # VM disks are sparse APFS clones; other filesystems would allocate every byte.
  filesystem=$(volume_filesystem "$state_root") || filesystem=''
  [[ -n $filesystem ]] || fail "cannot determine the filesystem holding $state_root"
  [[ $filesystem == apfs ]] || fail "the OmakaseBSD VM requires an APFS volume; $state_root is on $filesystem"

  # The app checks this marker before it stores its per-workspace settings here.
  root_marker="$state_root/.omakasebsd-vm-storage"
  if [[ ! -e $root_marker && ! -L $root_marker ]]; then
    (set -o noclobber; printf '%s\n' omakasebsd-vm-storage-root-v1 >"$root_marker") 2>/dev/null || true
  fi
  valid_root_marker "$root_marker" || fail "the VM storage folder has an invalid marker: $root_marker"
  vm_dir="$state_root/shell"
  factory_cache="$state_root/shell-factory"
  mkdir -p "$vm_dir" "$factory_cache"
  chmod 700 "$vm_dir" "$factory_cache"

  [[ -x /usr/bin/lockf ]] || fail "/usr/bin/lockf is required"
  # One persistent VM per storage folder. A disposable VM runs beside it.
  if [[ $storage_mode != ephemeral ]]; then
    exec 9>>"$vm_dir/lock"
    /usr/bin/lockf -s -t 0 9 || fail "this VM is already open"
  fi
  disk="$vm_dir/disk.img"
  vars="$vm_dir/efi-vars.fd"
  metadata="$vm_dir/vm.json"
  # Another app's newer core may have written a layout this one does not know.
  # It refuses that VM rather than migrating it.
  if [[ -f $metadata && ! -L $metadata ]]; then
    layout=$(/usr/bin/plutil -extract format raw -o - "$metadata" 2>/dev/null) || layout=1
    [[ $layout == 1 ]] || fail "this VM uses a storage layout this version does not know; update the app"
  fi
}

reset_vm() {
  rm -f "$disk" "$disk.partial" "$vars" "$metadata"
}

# A reset-only request needs none of the launch inputs below.
if ((reset_only)); then
  open_storage
  echo '[qemu-gpu] Reset phase: deleting' >&2
  reset_vm
  echo '[qemu-gpu] Reset phase: finishing' >&2
  echo '[qemu-gpu] Reset complete.' >&2
  exit 0
fi

# --- QEMU capabilities -------------------------------------------------------------
# The app's signature covers the runtime; these catch a development build
# staged without the project's QEMU patches.
for marker in TryOmakaseBSD.icns OMAKASEBSD_PRODUCT_ICON 'HVF free-page backing replacement failed'; do
  LC_ALL=C grep -aFq "$marker" "$qemu_bin" || fail "the bundled QEMU lacks the project patches; run make runtime"
done
qemu_devices=$("$qemu_bin" -device help 2>&1) || fail "cannot inspect the bundled QEMU"
require_qemu_device() {
  [[ $qemu_devices == *"name \"$1\""* ]] || fail "the bundled QEMU does not provide $1; run make runtime"
}
for device in bochs-display qemu-xhci usb-kbd virtio-balloon-pci virtio-blk-pci virtio-rng-pci; do
  require_qemu_device "$device"
done

# --- product -----------------------------------------------------------------
# QEMU owns the guest's window, so its Dock entry, icon and menus name the app
# that runs the VM.
product_name=${OMAKASEBSD_PRODUCT_NAME:-Try OmakaseBSD}
[[ ${#product_name} -le 1024 && $product_name != *[[:cntrl:]]* && $product_name =~ ^[^[:space:]](.*[^[:space:]])?$ ]] ||
  fail "OMAKASEBSD_PRODUCT_NAME must be a single-line name without surrounding spaces"
if [[ -n ${OMAKASEBSD_PRODUCT_ICON:-} ]]; then
  [[ $OMAKASEBSD_PRODUCT_ICON == /* && $OMAKASEBSD_PRODUCT_ICON != *[[:cntrl:]]* && -f $OMAKASEBSD_PRODUCT_ICON ]] ||
    fail "OMAKASEBSD_PRODUCT_ICON must be the absolute path of an icon file"
  export OMAKASEBSD_PRODUCT_ICON
elif [[ -f $resources_dir/TryOmakaseBSD.icns ]]; then
  export OMAKASEBSD_PRODUCT_ICON="$resources_dir/TryOmakaseBSD.icns"
fi

# --- resources ---------------------------------------------------------------
host_cpu_count=$(sysctl -n hw.logicalcpu)
((host_cpu_count >= 4)) || fail "the guest requires at least four host CPUs"
default_vcpu_count=$((host_cpu_count < 8 ? host_cpu_count : 8))
vcpu_count=${OMAKASEBSD_VM_CPUS-$default_vcpu_count}
[[ $vcpu_count =~ ^[1-9][0-9]{0,6}$ ]] && ((vcpu_count >= 4 && vcpu_count <= host_cpu_count)) ||
  fail "OMAKASEBSD_VM_CPUS must be between 4 and $host_cpu_count"
host_memory_mib=$(($(sysctl -n hw.memsize) / 1048576))
default_memory_mib=$((host_memory_mib >= 16384 ? 8192 : 4096))
memory_mib=${OMAKASEBSD_VM_MEMORY_MIB:-$default_memory_mib}
[[ $memory_mib =~ ^[0-9]{1,7}$ ]] || fail "OMAKASEBSD_VM_MEMORY_MIB must be a whole number of MiB"
memory_mib=$((10#$memory_mib))
((memory_mib >= 2048)) || fail "the guest requires at least 2048 MiB of memory"
((memory_mib <= 4096 || memory_mib + 4096 <= host_memory_mib)) ||
  fail "OMAKASEBSD_VM_MEMORY_MIB must leave the host at least 4096 MiB"

disk_capacity_gib=${OMAKASEBSD_VM_DISK_GIB:-}
if [[ -n $disk_capacity_gib ]]; then
  [[ $disk_capacity_gib =~ ^[1-9][0-9]{0,3}$ ]] && ((disk_capacity_gib <= 8192)) ||
    fail "OMAKASEBSD_VM_DISK_GIB must be a whole number of GiB from 1 to 8192"
fi

# --- network -----------------------------------------------------------------
source "$script_dir/qemu-port-forwarding.sh"
source "$script_dir/qemu-networking.sh"
qemu_network_validate
network_forwards=${OMAKASEBSD_VM_PORT_FORWARDS:-}
[[ $QEMU_NETWORK_MODE == nat ]] || network_forwards=
qemu_port_forwarding_configure "$network_forwards" || fail "$QEMU_PORT_FORWARDING_ERROR"
qemu_netdev=$QEMU_PORT_FORWARDING_NETDEV
port_forwarding_summary=$QEMU_PORT_FORWARDING_SUMMARY
[[ $QEMU_NETWORK_MODE == nat ]] || port_forwarding_summary='inactive in bridged mode'

keyboard=$("$native_bridge" --host-keyboard-geometry) || fail "cannot detect the Mac keyboard geometry"
case $keyboard in ansi | iso | jis) ;; *) fail "invalid keyboard geometry" ;; esac
# QEMU's Cocoa display maps the ISO section key from the geometry.
export OMAKASEBSD_KEYBOARD=$keyboard
# A non-Latin input method lets Caps Lock switch input source, as the Mac's
# 한/영 key on Korean Macs. Cocoa then mirrors the Mac input source into the
# guest. JIS Macs keep their かな/英数 keys.
unset OMAKASEBSD_CAPS_LOCK
if [[ $keyboard != jis ]]; then
  caps_lock_input=$("$native_bridge" --host-caps-lock-input 2>/dev/null) || caps_lock_input=
  case $caps_lock_input in
    hangul | input-method) export OMAKASEBSD_CAPS_LOCK=$caps_lock_input ;;
  esac
fi

# The pointer: an absolute USB tablet, or a relative USB mouse for guests whose
# input stack ignores absolute events. The mouse needs the window to capture
# the pointer (click in the window; the release key gives it back).
case ${OMAKASEBSD_VM_POINTER:-tablet} in
  tablet) pointer_device='usb-tablet,bus=vm-usb.0,id=vm-tablet' ;;
  mouse) pointer_device='usb-mouse,bus=vm-usb.0,id=vm-mouse' ;;
  *) fail "OMAKASEBSD_VM_POINTER must be tablet or mouse" ;;
esac
require_qemu_device "${pointer_device%%,*}"

# The network card: an emulated Intel 82574L (em(4) in OpenBSD), or virtio
# (vio(4)). vio stalled under a long inbound stream ("Guest moved used index",
# "device needs reset"), where em kept going.
case ${OMAKASEBSD_VM_NIC:-e1000e} in
  virtio) nic_model=virtio-net-pci ;;
  e1000e) nic_model=e1000e ;;
  *) fail "OMAKASEBSD_VM_NIC must be virtio or e1000e" ;;
esac
require_qemu_device "$nic_model"

# Experimental host USB passthrough: usb-host properties, either a device
# class (vendorid=0x05ac) or exact host ports. Anything else is refused rather
# than reinterpreted as further QEMU options.
usb_host_properties=${OMAKASEBSD_VM_USB_HOST:-}
if [[ -n $usb_host_properties ]]; then
  [[ $usb_host_properties =~ ^[a-z]+=[0-9A-Fa-fx.]+(,[a-z]+=[0-9A-Fa-fx.]+)*$ ]] ||
    fail "OMAKASEBSD_VM_USB_HOST must be usb-host properties, for example vendorid=0x05ac"
  require_qemu_device usb-host
  # Unpatched QEMU reads hostbus=0 as "any bus" and could take a twin.
  LC_ALL=C grep -aFq 'exact bus 0 matching' "$qemu_bin" ||
    fail "the bundled QEMU lacks exact USB bus matching; run make runtime"
fi

# Diagnostics for HVF memory-mapping crashes.
hvf_trace_log=${OMAKASEBSD_VM_HVF_TRACE_LOG:-}
[[ -z $hvf_trace_log || $hvf_trace_log == /* ]] || fail "OMAKASEBSD_VM_HVF_TRACE_LOG must be an absolute path"

# A second QMP socket for tests and screenshots (screendump), since the app
# holds the first one.
debug_qmp=${OMAKASEBSD_VM_DEBUG_QMP:-}
if [[ -n $debug_qmp ]]; then
  [[ $debug_qmp == /* && $debug_qmp != *,* && ${#debug_qmp} -lt 100 && -d ${debug_qmp%/*} ]] ||
    fail "OMAKASEBSD_VM_DEBUG_QMP must be an absolute socket path, without commas, in an existing folder"
fi

# --- machine ---------------------------------------------------------------------
qemu_machine='virt,gic-version=3'
qemu_accel=(-accel hvf)

case ${OMAKASEBSD_VM_IMMERSIVE:-1} in
  1) full_screen=on immersive=on ;;
  0) full_screen=off immersive=off ;;
  *) fail "OMAKASEBSD_VM_IMMERSIVE must be 0 or 1" ;;
esac

# Mac keycodes that stay with macOS while full grab owns the keyboard. Unset
# keeps the app's defaults (brightness, Mission Control, Spotlight,
# Dictation, Do Not Disturb); empty sends every dedicated key to the guest.
# A keycode with modifiers, such as 124+ctrl, is a shortcut that stays with
# macOS only while exactly those modifiers are held. QEMU separates options
# with commas, so the display option lists them with colons.
host_keys=${OMAKASEBSD_VM_HOST_KEYS-131,144,145,160,176,177,178}
cocoa_host_keys=""
if [[ -n $host_keys ]]; then
  host_keys_error="OMAKASEBSD_VM_HOST_KEYS must be comma-separated keycodes from 0 to 255, each with optional +ctrl, +opt, +shift or +cmd"
  host_key_pattern='[0-9]{1,3}(\+(ctrl|opt|shift|cmd))*'
  [[ $host_keys =~ ^$host_key_pattern(,$host_key_pattern)*$ ]] || fail "$host_keys_error"
  IFS=, read -r -a host_key_list <<<"$host_keys"
  host_shortcut_count=0
  for host_key in "${host_key_list[@]}"; do
    ((10#${host_key%%+*} <= 255)) || fail "$host_keys_error"
    [[ $host_key != *+* ]] || ((++host_shortcut_count))
  done
  ((host_shortcut_count <= 64)) ||
    fail "OMAKASEBSD_VM_HOST_KEYS can keep at most 64 shortcuts with macOS"
  LC_ALL=C grep -aFq 'host-keys must be keycodes' "$qemu_bin" ||
    fail "the bundled QEMU cannot leave the Mac's dedicated keys with macOS; run make runtime"
  if [[ $host_keys == *+* ]]; then
    LC_ALL=C grep -aFq 'optional +ctrl, +opt, +shift or +cmd' "$qemu_bin" ||
      fail "the bundled QEMU cannot leave shortcuts with macOS; run make runtime"
  fi
  cocoa_host_keys=",host-keys=${host_keys//,/:}"
fi

# Media transport keys go to the guest only when the Keyboard setting says so.
case ${OMAKASEBSD_VM_MEDIA_KEYS:-0} in
  0) cocoa_media_keys="" ;;
  1) cocoa_media_keys=",media-keys=on" ;;
  *) fail "OMAKASEBSD_VM_MEDIA_KEYS must be 0 or 1" ;;
esac
if [[ -n $cocoa_media_keys ]]; then
  LC_ALL=C grep -aFq 'media-keys=on|off' "$qemu_bin" ||
    fail "the bundled QEMU cannot send the Mac's media keys to the guest; run make runtime"
fi

# The guest draws its own pointer, so QEMU hides the Mac's over the VM.
# OMAKASEBSD_VM_HOST_CURSOR=1 keeps it, to check where a click lands.
case ${OMAKASEBSD_VM_HOST_CURSOR:-0} in
  0) cocoa_show_cursor=off ;;
  1) cocoa_show_cursor=on ;;
  *) fail "OMAKASEBSD_VM_HOST_CURSOR must be 0 or 1" ;;
esac

# The shortcut that gives macOS the keyboard and mouse until the guest is
# focused again, as a keycode with modifiers, such as 5+ctrl+opt. Unset or
# empty keeps QEMU's own Control-Option-G, which releases only the mouse.
release_key=${OMAKASEBSD_VM_RELEASE_KEY-}
cocoa_release_key=""
if [[ -n $release_key ]]; then
  release_key_error="OMAKASEBSD_VM_RELEASE_KEY must be one keycode from 0 to 255 with at least one of +ctrl, +opt, +shift or +cmd"
  [[ $release_key =~ ^[0-9]{1,3}(\+(ctrl|opt|shift|cmd))+$ ]] || fail "$release_key_error"
  ((10#${release_key%%+*} <= 255)) || fail "$release_key_error"
  LC_ALL=C grep -aFq 'release-key must be one keycode' "$qemu_bin" ||
    fail "the bundled QEMU cannot release the keyboard from a shortcut; run make runtime"
  cocoa_release_key=",release-key=$release_key"
fi

# The guest draws every pixel on the CPU, so the area of its display is
# capped by a pixel budget. A larger host area is divided by the smallest whole
# factor that fits the budget, so every guest pixel covers a whole number of
# Mac pixels and the picture stays sharp: 3440x1440 at 1x becomes 1720x720 at
# 2x. Fast Macs can raise the budget, up to the display's own pixels.
default_display_max_pixels=2304000
display_max_pixels=${OMAKASEBSD_VM_DISPLAY_MAX_PIXELS:-$default_display_max_pixels}
[[ $display_max_pixels =~ ^[1-9][0-9]{5,7}$ ]] && ((display_max_pixels >= 307200 && display_max_pixels <= 33177600)) ||
  fail "OMAKASEBSD_VM_DISPLAY_MAX_PIXELS must be a number of pixels from 307200 (640x480) to 33177600 (7680x4320)"
# QEMU's display applies the same rule when the window or screen changes size.
export OMAKASEBSD_DISPLAY_MAX_PIXELS=$display_max_pixels

# Prints "XRES YRES" for an area of WIDTH x HEIGHT pixels within the budget:
# divided by the smallest whole factor that fits, the width a multiple of 8,
# the height even, 640x480 at least.
fit_display() {
  awk -v w="$1" -v h="$2" -v max="$display_max_pixels" 'BEGIN {
    for (k = 1; int(w / k) * int(h / k) > max; k++) {}
    x = int(w / k / 8) * 8; y = int(h / k / 2) * 2
    if (x < 640) x = 640
    if (y < 480) y = 480
    print x, y
  }'
}

# Prints "WIDTH HEIGHT" in points for a window on a display whose usable area
# is WIDTH x HEIGHT points: 16:10, at most 1920x1200 and nine tenths of the
# area below the title bar, the width a multiple of 8 and the height even.
fit_window() {
  awk -v w="$1" -v h="$2" 'BEGIN {
    cw = int(w * 0.9); ch = int((h - 28) * 0.9)
    if (cw > 1920) cw = 1920
    if (ch > 1200) ch = 1200
    if (cw * 10 > ch * 16) cw = int(ch * 16 / 10); else ch = int(cw * 10 / 16)
    cw = int(cw / 8) * 8; ch = int(ch / 2) * 2
    if (cw < 640) cw = 640
    if (ch < 400) ch = 400
    print cw, ch
  }'
}

# The firmware sets the mode once at boot from the display's preferred size
# (EDID): the main display's full-screen area, or the window QEMU opens on it.
# Later the EDID follows the window and the screen (QEMU's ui_info), and the
# display memory holds the largest mode the budget allows.
display_xres=1920 display_yres=1080
unset OMAKASEBSD_WINDOW_SIZE
display_points=$("$native_bridge" --host-display-points 2>/dev/null) || display_points=
size=${display_points%%$'\n'*}
if [[ $size =~ ^([1-9][0-9]{2,4})x([1-9][0-9]{2,4})@([1-3])\ ([1-9][0-9]{2,4})x([1-9][0-9]{2,4})$ ]] &&
   ((BASH_REMATCH[1] <= 16384 && BASH_REMATCH[2] <= 16384)); then
  display_scale=${BASH_REMATCH[3]}
  if [[ $full_screen == on ]]; then
    read -r display_xres display_yres < <(fit_display \
      $((BASH_REMATCH[1] * display_scale)) $((BASH_REMATCH[2] * display_scale)))
  else
    read -r window_x window_y < <(fit_window "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}")
    export OMAKASEBSD_WINDOW_SIZE="${window_x}x${window_y}"
    read -r display_xres display_yres < <(fit_display \
      $((window_x * display_scale)) $((window_y * display_scale)))
  fi
elif [[ -n $size ]]; then
  echo "run-qemu-gpu: ignoring unexpected display size: $size" >&2
fi
display_largest_bytes=$((display_max_pixels * 4))
((display_xres * display_yres * 4 <= display_largest_bytes)) || display_largest_bytes=$((display_xres * display_yres * 4))
# The display's memory, in a power of two of MiB.
display_vgamem_mib=16
while ((display_vgamem_mib * 1048576 < display_largest_bytes)); do
  display_vgamem_mib=$((display_vgamem_mib * 2))
done
echo "[qemu-gpu] Display: ${display_xres}x${display_yres}${OMAKASEBSD_WINDOW_SIZE:+ in a ${OMAKASEBSD_WINDOW_SIZE}-point window}, budget $display_max_pixels pixels, ${display_vgamem_mib} MiB display memory" >&2

open_storage
if [[ $storage_mode == reset ]]; then
  reset_vm
  storage_mode=persistent
fi

# The decompressed factory is kept once per factory identity and cloned (APFS
# clonefile) for each new VM, so creating or resetting a VM costs no space. A
# disposable VM first tries to clone the storage folder's copy, and so does a
# VM whose storage the app keeps elsewhere for one session
# (OMAKASEBSD_VM_FACTORY_CACHE, the main storage folder's shell-factory).
factory_disk="$factory_cache/$factory_identity.img"
shared_factory=${OMAKASEBSD_VM_FACTORY_CACHE:-}
[[ -z $shared_factory || ($shared_factory == /* && $shared_factory != *$'\n'*) ]] ||
  fail "OMAKASEBSD_VM_FACTORY_CACHE must be an absolute path"
prepare_factory_disk() {
  [[ -f $factory_disk ]] && return 0
  if [[ -n $shared_factory ]]; then
    local shared="$shared_factory/$factory_identity.img"
    if [[ -f $shared && ! -L $shared ]] && cp -c "$shared" "$factory_disk.partial" 2>/dev/null; then
      mv -f "$factory_disk.partial" "$factory_disk"
      return 0
    fi
    rm -f "$factory_disk.partial"
  fi
  [[ -n $compressed && -f $compressed && ! -L $compressed ]] ||
    fail "the OmakaseBSD image has not been downloaded; open Try OmakaseBSD to download it"
  echo '[qemu-gpu] Preparing the OmakaseBSD factory disk (first launch only)...' >&2
  echo '[qemu-gpu] Launch phase: verifying' >&2
  local stale
  for stale in "$factory_cache"/*.img "$factory_cache"/*.partial; do
    [[ -e $stale ]] && rm -f "$stale"
  done
  # The decompressed disk is sparse: only its data takes space.
  require_free_space "$factory_cache" $((disk_data_bytes + 1073741824))
  local actual available
  actual=$(/usr/bin/shasum -a 256 "$compressed" | cut -d' ' -f1)
  [[ $actual == "$compressed_sha" ]] || fail "the OmakaseBSD factory image is damaged: $compressed"
  echo '[qemu-gpu] Launch phase: preparing' >&2
  # A failed decompression (most often a full disk) must not leave gigabytes
  # of partial disk behind.
  if ! decompress_factory_disk; then
    rm -f "$factory_disk.partial"
    available=$(free_bytes "$factory_cache") || available=0
    ((available >= 1073741824)) || fail "not enough free space to prepare the OmakaseBSD VM; free up some space and launch again"
    fail "could not decompress the factory disk"
  fi
  [[ $(stat -f %z "$factory_disk.partial") == "$disk_bytes" ]] || fail "the factory disk has the wrong size"
  chmod 600 "$factory_disk.partial"
  echo '[qemu-gpu] Launch phase: finishing' >&2
  # zstd leaves much of the filesystem's free space allocated on APFS where
  # data and zeros alternate; return those blocks (about half the disk).
  "$native_bridge" --sparsify "$factory_disk.partial" >/dev/null || true
  mv -f "$factory_disk.partial" "$factory_disk"
}

# The sparse output grows to its full size as zstd writes it, so its size
# measures progress.
decompress_factory_disk() {
  local size percent reported=-1 status=0
  "$zstd_bin" -q -d --sparse -f "$compressed" -o "$factory_disk.partial" &
  decompress_pid=$!
  while kill -0 "$decompress_pid" 2>/dev/null; do
    size=$(stat -f %z "$factory_disk.partial" 2>/dev/null) || size=0
    percent=$((size * 100 / disk_bytes))
    if ((percent > reported && percent < 100)); then
      echo "[qemu-gpu] Launch progress: $percent" >&2
      reported=$percent
    fi
    sleep 0.25
  done
  wait "$decompress_pid" || status=$?
  decompress_pid=''
  return "$status"
}

new_disk() { # destination
  prepare_factory_disk
  cp -c "$factory_disk" "$1" 2>/dev/null || fail "could not clone the factory disk (the VM storage must be on APFS)"
  chmod 600 "$1"
}

new_vars() { # destination
  /bin/dd if=/dev/null of="$1" bs=1 count=0 seek=67108864 2>/dev/null || fail "could not create the UEFI variable store"
  chmod 600 "$1"
}

# --- run directory -----------------------------------------------------------------
# Remove run directories left by a launcher that was killed, once neither it
# nor its QEMU is still alive.
reap_stale_work_dirs() {
  local candidate marker launcher_pid qemu_pid_file stale_qemu_pid live
  live=$(ps -U "$(id -u)" -o pid= 2>/dev/null) || return 0
  for candidate in /private/tmp/omakasebsd-vm.??????; do
    [[ -d $candidate && ! -L $candidate && $(stat -f %u "$candidate") == "$(id -u)" ]] || continue
    marker="$candidate/.run-qemu-gpu.owner"
    [[ -f $marker && ! -L $marker && $(<"$marker") =~ ^run-qemu-gpu:v2:([0-9]+)$ ]] || continue
    launcher_pid=${BASH_REMATCH[1]}
    stale_qemu_pid=''
    qemu_pid_file="$candidate/.qemu.pid"
    [[ -f $qemu_pid_file && ! -L $qemu_pid_file ]] && stale_qemu_pid=$(<"$qemu_pid_file")
    [[ -z $stale_qemu_pid || $stale_qemu_pid =~ ^[0-9]+$ ]] || continue
    if grep -qxE "[[:space:]]*($launcher_pid${stale_qemu_pid:+|$stale_qemu_pid})" <<<"$live"; then
      continue
    fi
    /bin/rm -rf "$candidate"
  done
}
reap_stale_work_dirs

work_dir=$(mktemp -d '/private/tmp/omakasebsd-vm.XXXXXX') || fail "could not create a private temporary directory"
printf 'run-qemu-gpu:v2:%s\n' "$$" >"$work_dir/.run-qemu-gpu.owner"
# Every exit from here on stops QEMU and the bridges and removes the work directory.
qemu_pid=""
decompress_pid=''
bridge_pids=()

terminate() { # pid attempts
  local pid=$1 attempt
  [[ $pid =~ ^[0-9]+$ ]] || return 0
  kill -TERM "$pid" 2>/dev/null || true
  for ((attempt = 0; attempt < $2; attempt++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  local status=$? pid
  trap - EXIT HUP INT TERM
  set +e
  [[ -z $qemu_pid ]] || terminate "$qemu_pid" 40
  [[ -z $decompress_pid ]] || terminate "$decompress_pid" 20
  for pid in ${bridge_pids[@]+"${bridge_pids[@]}"}; do
    terminate "$pid" 20
  done
  if declare -F qemu_network_stop >/dev/null && ! qemu_network_stop; then
    ((status != 0)) || status=1
  fi
  [[ -z ${seed_source:-} ]] || rm -f "$seed_source"
  case $work_dir in /private/tmp/omakasebsd-vm.??????) rm -rf "$work_dir" ;; esac
  exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# The Dock names a process without an app bundle after its resolved file, so
# QEMU starts from a bundle named after the product whose executable links to
# the signed binary. The binary keeps its path, so the bridges still recognise
# it. A name that cannot be a file name starts QEMU under the binary's own name.
make_product_app() { # app
  local plist="$1/Contents/Info.plist"
  mkdir -p "$1/Contents/MacOS" &&
    ln -s "$qemu_bin" "$1/Contents/MacOS/$product_name" &&
    /usr/bin/plutil -create xml1 "$plist" &&
    /usr/bin/plutil -insert CFBundleExecutable -string "$product_name" "$plist" &&
    /usr/bin/plutil -insert CFBundleName -string "$product_name" "$plist" &&
    /usr/bin/plutil -insert CFBundleDisplayName -string "$product_name" "$plist" &&
    /usr/bin/plutil -insert CFBundlePackageType -string APPL "$plist"
}
qemu_exec=$qemu_bin
case $product_name in
  "${qemu_bin##*/}" | */* | . | ..) ;;
  *)
    product_app="$work_dir/product/$product_name.app"
    if (($(printf '%s' "$product_name" | wc -c) <= 251)) && make_product_app "$product_app" 2>/dev/null; then
      qemu_exec="$product_app/Contents/MacOS/$product_name"
    fi
    ;;
esac

socket_dir="/tmp/${work_dir##*/}"

if [[ $storage_mode == ephemeral ]]; then
  # A disposable disk lives in the run directory and is deleted with it.
  shared_factory=$factory_cache
  factory_cache="$work_dir/factory"
  mkdir -m 700 "$factory_cache"
  factory_disk="$factory_cache/$factory_identity.img"
  working_disk="$work_dir/disk.img"
  working_vars="$work_dir/efi-vars.fd"
  new_disk "$working_disk"
  new_vars "$working_vars"
  take_seed
else
  if [[ ! -f $disk ]]; then
    new_disk "$disk.partial"
    new_vars "$vars"
    take_seed
    mv -f "$disk.partial" "$disk"
    printf '{"format":1,"kind":"omakasebsd-vm","factory":"%s","created":"%s"}\n' \
      "$factory_identity" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$metadata"
  fi
  [[ -f $vars ]] || new_vars "$vars"
  working_disk=$disk
  working_vars=$vars
fi

# The disk file grows sparsely; the space past the factory's partitions is
# the guest's to use (docs/factory-image.md).
if [[ -n $disk_capacity_gib ]]; then
  wanted=$((disk_capacity_gib * 1073741824))
  current=$(stat -f %z "$working_disk")
  # Disks never shrink; a setting below the current size keeps the disk as is.
  if ((wanted > current && !dry_run)); then
    # dd with count=0 sets the length at the seek offset: a sparse extension.
    /bin/dd if=/dev/null of="$working_disk" bs=1 count=0 seek="$wanted" 2>/dev/null || fail "could not grow the VM disk"
  fi
fi

QEMU_SELECTED_STORAGE_MODE=$storage_mode
QEMU_NETWORK_STATE_ROOT=$state_root

qmp_socket="$socket_dir/qmp.sock"

console_log="$vm_dir/console.log"
[[ $storage_mode == persistent ]] || console_log="$work_dir/console.log"
((dry_run)) || [[ ! -f $console_log ]] || mv -f "$console_log" "$console_log.1"

network_mac=$(qemu_network_mac) || fail "cannot prepare the VM network identity"
if [[ $QEMU_NETWORK_MODE == bridged ]]; then
  if ((dry_run)); then
    qemu_netdev='stream,id=vm-net,server=off,addr.type=unix,addr.path=/private/tmp/bridge-dry-run/network.sock'
  else
    qemu_network_start "$resources_dir" "$work_dir"
    qemu_netdev=$QEMU_NETWORK_NETDEV
  fi
fi

qemu_args=(
  -name "guest=${product_name//,/,,}"
  -machine "$qemu_machine"
  "${qemu_accel[@]}"
  -cpu 'host,pmu=off'
  -smp "$vcpu_count,sockets=1,cores=$vcpu_count,threads=1"
  -m "${memory_mib}M"
  -nodefaults
  # edk2 reads splash-time only with menu=on; 0 skips its 5 s boot-manager wait.
  -boot 'menu=on,splash-time=0'
  -action 'reboot=reset,shutdown=poweroff'
  -drive "if=pflash,format=raw,readonly=on,file=${firmware_code//,/,,}"
  -drive "if=pflash,format=raw,file=${working_vars//,/,,}"
  -netdev "$qemu_netdev"
  -device "$nic_model,id=vm-nic,netdev=vm-net,mac=$network_mac,romfile="
  -serial "file:${console_log//,/,,}"
  -monitor none
  -qmp "unix:$qmp_socket,server=on,wait=off"
  -drive "if=none,id=vm-root,file=${working_disk//,/,,},format=raw,media=disk,cache=writeback"
  -device 'virtio-blk-pci,drive=vm-root,serial=vm-root,bootindex=0'
  -device "bochs-display,id=vm-display,xres=$display_xres,yres=$display_yres,vgamem=${display_vgamem_mib}M,edid=on,romfile="
  -display "cocoa,show-cursor=$cocoa_show_cursor,zoom-to-fit=on,full-screen=$full_screen,full-grab=on,immersive=$immersive,swap-opt-cmd=off$cocoa_host_keys$cocoa_media_keys$cocoa_release_key"
  -device 'qemu-xhci,id=vm-usb,streams=off'
  -device 'usb-kbd,bus=vm-usb.0,id=vm-keyboard'
  -device "$pointer_device"
  -object 'rng-random,id=vm-rng,filename=/dev/urandom'
  -device 'virtio-rng-pci,rng=vm-rng'
  -device virtio-balloon-pci
  # The shared clipboard (ClipboardSharing.swift): a second network of the
  # VM's own that reaches nothing but the app. QEMU hands the guest's
  # connection to 10.254.254.100 port 7277 to a socket the app connects to
  # (try/clipboard.c and try/setup.sh in the OmakaseBSD repository). It is
  # apart from the VM's network, so it works the same in either mode.
  # OpenBSD has no virtio console on arm64, and QEMU's USB serial adapter
  # passed input from the Mac at a few kilobytes a second.
  -netdev "{\"type\":\"user\",\"id\":\"vm-clipboard\",\"net\":\"10.254.254.0/24\",\"restrict\":true,\"ipv6\":false,\"guestfwd\":[{\"str\":\"tcp:10.254.254.100:7277-unix:$socket_dir/clipboard.sock,server=on,wait=off\"}]}"
  -device 'virtio-net-pci,netdev=vm-clipboard,mac=52:54:00:0c:1b:0a,romfile='
)
# A seed that is not for a VM created now is not needed.
discard_seed
if [[ -n $seed_disk ]]; then
  qemu_args+=(
    -drive "if=none,id=vm-seed,file=${seed_disk//,/,,},format=raw,media=disk,cache=writethrough"
    -device 'virtio-blk-pci,drive=vm-seed,serial=vm-seed'
  )
fi
if [[ -n $usb_host_properties ]]; then
  qemu_args+=(
    -device "usb-host,bus=vm-usb.0,id=vm-usb-host,$usb_host_properties"
  )
fi
if [[ -n $debug_qmp ]]; then
  qemu_args+=(-qmp "unix:$debug_qmp,server=on,wait=off")
fi
if [[ -n $hvf_trace_log ]]; then
  qemu_args+=(-trace hvf_vm_map -trace hvf_vm_unmap -trace hvf_vm_protect -D "$hvf_trace_log")
fi
# QEMU holds the persistent VM's lock for as long as it runs.
[[ $storage_mode == ephemeral ]] || qemu_args+=(-add-fd 'fd=9,set=77,opaque=vm-persistent-lock')

if ((dry_run)); then
  printf '[qemu-gpu] dry-run command:' >&2
  printf ' %q' "$qemu_exec" "${qemu_args[@]}" >&2
  printf '\n[qemu-gpu] Caps Lock input: %s\n' "${OMAKASEBSD_CAPS_LOCK:-caps-lock}" >&2
  printf '[qemu-gpu] Product icon: %s\n' "${OMAKASEBSD_PRODUCT_ICON:-none}" >&2
  exit 0
fi

if [[ $storage_mode == persistent ]]; then
  echo "[qemu-gpu] Starting the persistent OmakaseBSD VM with $vcpu_count vCPUs and $memory_mib MiB RAM." >&2
  echo "[qemu-gpu] User data: $vm_dir" >&2
else
  echo "[qemu-gpu] Starting a disposable OmakaseBSD VM with $vcpu_count vCPUs and $memory_mib MiB RAM." >&2
fi
echo "[qemu-gpu] Port forwarding: $port_forwarding_summary" >&2
echo '[qemu-gpu] Launch phase: starting' >&2
"$qemu_exec" "${qemu_args[@]}" &
qemu_pid=$!
printf '%s\n' "$qemu_pid" >"$work_dir/.qemu.pid"

for ((attempt = 0; attempt < 200; attempt++)); do
  [[ -S $qmp_socket ]] && break
  kill -0 "$qemu_pid" 2>/dev/null || fail "QEMU exited before it was ready"
  sleep 0.05
done
[[ -S $qmp_socket ]] || fail "QEMU did not create its control socket"
"$native_bridge" --wait-for-qmp "$qemu_pid" "$qmp_socket" 9>&- || fail "QEMU's QMP monitor did not become ready"
echo "[qemu-gpu] Ready. QMP: $qmp_socket" >&2

if [[ $QEMU_NETWORK_MODE == bridged ]]; then
  "$native_bridge" --bridge-network-link "$qemu_pid" "$qmp_socket" "$QEMU_NETWORK_DIRECTORY/link-state" 9>&- &
  bridge_pids+=($!)
fi

is_running() {
  local state
  state=$(ps -p "$1" -o state= 2>/dev/null || true)
  [[ -n $state && $state != *Z* ]]
}

# Bash 3.2 has no `wait -n`; poll QEMU and the network session.
while is_running "$qemu_pid"; do
  if [[ $QEMU_NETWORK_MODE == bridged ]]; then
    if [[ -f $QEMU_NETWORK_DIRECTORY/failed ]]; then
      cat "$QEMU_NETWORK_DIRECTORY/log" >&2
      fail "the network helper stopped while the VM was running"
    fi
    [[ -d $QEMU_NETWORK_DIRECTORY && ! -f $QEMU_NETWORK_DIRECTORY/done ]] ||
      fail "the networking session ended while the VM was running"
  fi
  sleep 0.1
done

if wait "$qemu_pid"; then qemu_status=0; else qemu_status=$?; fi
qemu_pid=""
exit "$qemu_status"
