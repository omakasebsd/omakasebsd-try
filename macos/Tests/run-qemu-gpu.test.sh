#!/bin/bash
#
# Contract test for run-qemu-gpu.sh: a fake app bundle with shimmed QEMU,
# helper and zstd, driven mostly through the dry-run path. Checks the UEFI
# boot, the OpenBSD devices, storage layout, resets, disposable VMs, input
# validation and the progress lines the app reads. Runs no VM.

set -euo pipefail
# An unexpected failure (such as a launch whose error output is captured)
# would otherwise end the test without a word.
trap 'printf "run-qemu-gpu.test: unexpected failure at line %s\n" "$LINENO" >&2' ERR

test_dir=$(cd "$(dirname "$0")" && pwd -P)
macos_dir=$(cd "$test_dir/.." && pwd -P)

fail() {
  printf 'run-qemu-gpu.test: %s\n' "$*" >&2
  exit 1
}

assert_contains() {
  [[ $1 == *"$2"* ]] || fail "expected output to contain [$2], got [$1]"
}

assert_not_contains() {
  [[ $1 != *"$2"* ]] || fail "expected output not to contain [$2]"
}

test_root=$(mktemp -d '/private/tmp/omakasebsd-vm-test.XXXXXX')
stale_runs=()
trap '/bin/rm -rf "$test_root" ${stale_runs[@]+"${stale_runs[@]}"}' EXIT HUP INT TERM

app="$test_root/Try OmakaseBSD.app"
resources="$app/Contents/Resources"
shims="$test_root/bin"
mkdir -p "$app/Contents/MacOS" "$resources/guest" "$resources/firmware" \
  "$resources/runtime/bin" "$resources/scripts" "$shims"
cp "$macos_dir/run-qemu-gpu.sh" "$macos_dir/qemu-port-forwarding.sh" "$macos_dir/qemu-networking.sh" \
  "$macos_dir/network-identity.py" "$resources/scripts/"
chmod 755 "$resources/scripts/run-qemu-gpu.sh"

cat >"$app/Contents/MacOS/omakasebsd-vm-helper" <<'SH'
#!/bin/bash
case $1 in
  --host-keyboard-geometry) echo "${FAKE_KEYBOARD-jis}" ;;
  --host-caps-lock-input) printf '%s\n' "${FAKE_CAPS_LOCK_INPUT-}" ;;
  --host-display-points) printf '%b\n' "${FAKE_DISPLAY_POINTS-1512x982@2 1512x945}" ;;
  --sparsify) exit 0 ;;
  *) exit 1 ;;
esac
SH
# The fake QEMU carries the project's patch markers, answers -device help and
# records every other invocation. It never starts: a real launch fails with
# "QEMU exited before it was ready" after the storage work is done.
write_qemu() { # extra-markers...
  cat >"$resources/runtime/bin/Try OmakaseBSD" <<SH
#!/bin/bash
# TryOmakaseBSD.icns OMAKASEBSD_PRODUCT_ICON HVF free-page backing replacement failed $*
if [[ "\$*" == "-device help" ]]; then
  for device in bochs-display qemu-xhci usb-kbd usb-tablet usb-mouse virtio-balloon-pci virtio-blk-pci \\
    virtio-net-pci e1000e virtio-rng-pci usb-host; do
    printf 'name "%s", bus PCI\n' "\$device"
  done
  exit 0
fi
printf '%s\n' "\$*" >>"$test_root/qemu-invocations"
printf '%s -> %s\n' "\$0" "\$(readlink "\$0")" >>"$test_root/qemu-executables"
info="\$(dirname "\$0")/../Info.plist"
if [[ -f \$info ]]; then
  for key in CFBundleExecutable CFBundleName CFBundleDisplayName CFBundlePackageType; do
    printf '%s=%s\n' "\$key" "\$(/usr/bin/plutil -extract "\$key" raw -o - "\$info")" >>"$test_root/qemu-executables"
  done
fi
exit 1
SH
  chmod 755 "$resources/runtime/bin/Try OmakaseBSD"
}
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'
# The fake factory is stored uncompressed; "decompressing" copies it.
cat >"$resources/runtime/bin/zstd" <<'SH'
#!/bin/bash
while (($#)); do
  case $1 in
    -o) out=$2; shift 2 ;;
    -*) shift ;;
    *) in=$1; shift ;;
  esac
done
if [[ -n ${FAKE_ZSTD_FAIL:-} ]]; then
  printf 'partial' >"$out"
  exit 1
fi
if [[ -n ${FAKE_ZSTD_HALFWAY:-} ]]; then
  head -c $(($(stat -f %z "$in") / 2)) "$in" >"$out"
  sleep 1
fi
cp "$in" "$out"
SH
printf '#!/bin/sh\nexit 0\n' >"$shims/codesign"
# The launcher sizes the VM from the host. Report a 10-core, 16 GiB Mac, so
# the result does not depend on the machine running the test.
cat >"$shims/sysctl" <<'SH'
#!/bin/bash
case $* in
  "-n hw.logicalcpu") echo 10 ;;
  "-n hw.memsize") echo 17179869184 ;;
  *) exec /usr/sbin/sysctl "$@" ;;
esac
SH
chmod 755 "$app/Contents/MacOS/omakasebsd-vm-helper" "$resources/runtime/bin/zstd" "$shims/codesign" "$shims/sysctl"

dd if=/dev/zero of="$resources/guest/omakasebsd-arm64.img.zst" bs=1048576 count=4 2>/dev/null
sha=$(shasum -a 256 "$resources/guest/omakasebsd-arm64.img.zst" | cut -d' ' -f1)
cat >"$resources/guest/factory.json" <<JSON
{"format":1,"kind":"omakasebsd-factory","boot":"uefi",
 "disk":{"path":"omakasebsd-arm64.img","bytes":4194304,"sha256":"$sha"},
 "compressed":{"path":"omakasebsd-arm64.img.zst","sha256":"$sha"}}
JSON
printf 'firmware' >"$resources/firmware/edk2-aarch64-code.fd"

state="$test_root/state"
launch_env=()
launch() { # args...
  env PATH="$shims:$PATH" OMAKASEBSD_VM_STATE_ROOT="$state" OMAKASEBSD_VM_DRY_RUN=1 \
    OMAKASEBSD_VM_CPUS=4 OMAKASEBSD_VM_MEMORY_MIB=2048 ${launch_env[@]+"${launch_env[@]}"} \
    "$resources/scripts/run-qemu-gpu.sh" "$@" 2>&1 | LC_ALL=C sed 's/\\//g'
  return "${PIPESTATUS[0]}"
}
qemu_ran() {
  [[ -s $test_root/qemu-invocations ]]
}

# Inspect-only reports the factory identity and size for build-app.sh.
record=$(env OMAKASEBSD_VM_INSPECT_ONLY=1 "$resources/scripts/run-qemu-gpu.sh")
[[ $record == "$sha"$'\t'4194304 ]] || fail "unexpected inspect record: $record"

# --- a first persistent launch creates the VM from the factory -----------------
launch_env=(OMAKASEBSD_VM_PORT_FORWARDS=tcp:2222:22 OMAKASEBSD_VM_DISK_GIB=1)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "[qemu-gpu] Launch phase: checking"
assert_contains "$output" "[qemu-gpu] Launch phase: verifying"
assert_contains "$output" "[qemu-gpu] Launch phase: preparing"
assert_contains "$output" "[qemu-gpu] Launch phase: finishing"
assert_contains "$output" "if=pflash,format=raw,readonly=on,file=$resources/firmware/edk2-aarch64-code.fd"
assert_contains "$output" "if=pflash,format=raw,file=$state/shell/efi-vars.fd"
assert_contains "$output" "-boot menu=on,splash-time=0"
assert_not_contains "$output" " -kernel "
assert_not_contains "$output" " -append "
assert_contains "$output" "hostfwd=tcp:127.0.0.1:2222-:22"
assert_not_contains "$output" "virtualization=on"
assert_not_contains "$output" "-smbios"
# The OpenBSD guest's devices: no virtio-gpu, virtio input, virtio-serial,
# sound or 9p, which it has no drivers for.
for device in 'bochs-display,id=vm-display,xres=1512,yres=982,vgamem=16M,edid=on,romfile=' \
  'usb-kbd,bus=vm-usb.0,id=vm-keyboard' 'usb-tablet,bus=vm-usb.0,id=vm-tablet' \
  'virtio-blk-pci,drive=vm-root,serial=vm-root,bootindex=0' 'virtio-rng-pci,rng=vm-rng' \
  '-device virtio-balloon-pci ' "-serial file:$state/shell/console.log"; do
  assert_contains "$output" "$device"
done
for device in virtio-gpu virtio-keyboard virtio-tablet virtio-serial virtconsole virtio-9p intel-hda \
  -audiodev -fsdev 'gl=on'; do
  assert_not_contains "$output" "$device"
done
assert_contains "$output" "-add-fd fd=9,set=77,opaque=vm-persistent-lock"
# The app accepts only this QMP path shape (QEMUGPULauncher.qmpSocketPath).
[[ $output =~ unix:/tmp/omakasebsd-vm\.[A-Za-z0-9]{6}/qmp\.sock, ]] || fail "the QMP socket path is not one the app accepts"
[[ -f $state/shell/disk.img && -f $state/shell/efi-vars.fd && -f $state/shell/vm.json && -f $state/shell-factory/$sha.img ]] ||
  fail "the persistent VM was not created"
# A dry run never grows the disk.
[[ $(stat -f %z "$state/shell/disk.img") == 4194304 ]] || fail "a dry run grew the disk"
[[ $(stat -f %z "$state/shell/efi-vars.fd") == 67108864 ]] || fail "the variable store is not 64 MiB"
[[ $(stat -f %Lp "$state/shell/disk.img") == 600 && $(stat -f %Lp "$state") == 700 ]] || fail "the VM is not private"
[[ $(<"$state/.omakasebsd-vm-storage") == omakasebsd-vm-storage-root-v1 ]] || fail "no storage-root marker"
qemu_ran && fail "a dry run started QEMU"

# QEMU's reboot, shutdown and monitor policy: one QMP controller, no debugger.
[[ $(grep -o -- "-action reboot=reset,shutdown=poweroff" <<<"$output" | wc -l | tr -d ' ') == 1 ]] ||
  fail "QEMU must reset on reboot and power off on shutdown"
[[ $(grep -o -- " -qmp " <<<"$output" | wc -l | tr -d ' ') == 1 ]] || fail "QEMU must expose exactly one QMP socket"
assert_contains "$output" "-monitor none"
for forbidden in -no-reboot -no-shutdown ' -gdb ' ' -s '; do
  assert_not_contains "$output" "$forbidden"
done
assert_contains "$output" "-device qemu-xhci,id=vm-usb,streams=off"
assert_not_contains "$output" "usb-host"
# Unset keeps the app's defaults: brightness, Mission Control, Spotlight,
# Dictation, Do Not Disturb.
assert_contains "$output" "swap-opt-cmd=off,host-keys=131:144:145:160:176:177:178 "
assert_not_contains "$output" "media-keys="
# The guest draws its own pointer; the Mac's stays only on request.
assert_contains "$output" "-display cocoa,show-cursor=off,"
output=$(OMAKASEBSD_VM_HOST_CURSOR=1 launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "-display cocoa,show-cursor=on,"
output=$(OMAKASEBSD_VM_HOST_CURSOR=yes launch) && fail "an invalid OMAKASEBSD_VM_HOST_CURSOR was accepted"
assert_contains "$output" "OMAKASEBSD_VM_HOST_CURSOR must be 0 or 1"
output=$(launch)

# --- Caps Lock follows the Mac input source only on a non-JIS Mac with an input method --
assert_contains "$output" "Caps Lock input: caps-lock"
output=$(FAKE_KEYBOARD=ansi FAKE_CAPS_LOCK_INPUT=hangul launch)
assert_contains "$output" "Caps Lock input: hangul"
output=$(FAKE_KEYBOARD=ansi FAKE_CAPS_LOCK_INPUT=input-method launch)
assert_contains "$output" "Caps Lock input: input-method"
output=$(FAKE_CAPS_LOCK_INPUT=input-method launch)
assert_contains "$output" "Caps Lock input: caps-lock"
output=$(FAKE_KEYBOARD=iso FAKE_CAPS_LOCK_INPUT=hangul launch)
assert_contains "$output" "Caps Lock input: hangul"
output=$(FAKE_CAPS_LOCK_INPUT=hangul launch)
assert_contains "$output" "Caps Lock input: caps-lock"
output=$(FAKE_KEYBOARD=ansi FAKE_CAPS_LOCK_INPUT=other OMAKASEBSD_CAPS_LOCK=hangul launch)
assert_contains "$output" "Caps Lock input: caps-lock"

# --- the window, the Dock and the menus follow the product -----------------------------
assert_contains "$output" " -name guest=Try OmakaseBSD "
assert_contains "$output" "Product icon: none"
printf 'icon' >"$resources/TryOmakaseBSD.icns"
printf 'icon' >"$test_root/Installer.icns"
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "Product icon: $resources/TryOmakaseBSD.icns"
output=$(OMAKASEBSD_PRODUCT_NAME='OmakaseBSD, Installer' OMAKASEBSD_PRODUCT_ICON="$test_root/Installer.icns" launch)
assert_contains "$output" "/product/OmakaseBSD, Installer.app/Contents/MacOS/OmakaseBSD, Installer -name guest=OmakaseBSD,, Installer "
assert_contains "$output" "Product icon: $test_root/Installer.icns"
output=$(OMAKASEBSD_PRODUCT_NAME='OmakaseBSD/Installer' launch)
assert_contains "$output" "$resources/runtime/bin/Try OmakaseBSD -name guest=OmakaseBSD/Installer "
# 64 flags are 512 bytes, over the 255-byte limit for a file name.
flags=$(printf '\xf0\x9f\x87\xa7\xf0\x9f\x87\xb7%.0s' {1..64})
output=$(OMAKASEBSD_PRODUCT_NAME=$flags launch)
assert_contains "$output" "$resources/runtime/bin/Try OmakaseBSD -name "
assert_not_contains "$output" "/product/"
# The bundle adds .app, so 252 bytes no longer fit.
long_name=$(printf 'x%.0s' {1..252})
output=$(OMAKASEBSD_PRODUCT_NAME=$long_name launch)
assert_contains "$output" "$resources/runtime/bin/Try OmakaseBSD -name guest=$long_name "
output=$(OMAKASEBSD_PRODUCT_NAME='OmakaseBSD & <Co>' launch)
assert_contains "$output" "/product/OmakaseBSD & <Co>.app/Contents/MacOS/OmakaseBSD & <Co> -name "
for icon in Installer.icns "$test_root/missing.icns" "$test_root"; do
  output=$(OMAKASEBSD_PRODUCT_ICON=$icon launch) && fail "the product icon $icon was accepted"
  assert_contains "$output" "OMAKASEBSD_PRODUCT_ICON must be the absolute path of an icon file"
done
for name in ' OmakaseBSD' 'OmakaseBSD ' $'OmakaseBSD\nInstaller'; do
  output=$(OMAKASEBSD_PRODUCT_NAME=$name launch) && fail "the product name [$name] was accepted"
  assert_contains "$output" "OMAKASEBSD_PRODUCT_NAME must be a single-line name"
done
rm "$resources/TryOmakaseBSD.icns"

# --- a storage layout from a newer core is refused, not migrated --------------------
cp "$state/shell/vm.json" "$test_root/vm.json"
printf '{"format":2,"kind":"omakasebsd-vm"}\n' >"$state/shell/vm.json"
output=$(launch) && fail "an unknown storage layout launched"
assert_contains "$output" "this VM uses a storage layout this version does not know"
mv "$test_root/vm.json" "$state/shell/vm.json"

# --- a second QMP socket only when asked for, at a safe path ---------------------
assert_not_contains "$(launch)" "-qmp unix:/private/tmp/debug"
assert_contains "$(OMAKASEBSD_VM_DEBUG_QMP=/private/tmp/debug-qmp.sock launch)" "-qmp unix:/private/tmp/debug-qmp.sock,server=on,wait=off"

# --- the pointer and the network card can be switched -----------------------------
output=$(launch)
assert_contains "$output" "-device usb-tablet,bus=vm-usb.0,id=vm-tablet "
assert_contains "$output" "-device e1000e,id=vm-nic,netdev=vm-net,"
assert_not_contains "$output" "virtio-net-pci,id=vm-nic"
# The clipboard's own network: isolated, with a fixed address for the guest
# to find it by, and the app's socket beside the QMP socket.
assert_contains "$output" '"restrict":true'
assert_contains "$output" "tcp:10.254.254.100:7277-unix:/tmp/omakasebsd-vm."
assert_contains "$output" "-device virtio-net-pci,netdev=vm-clipboard,mac=52:54:00:0c:1b:0a,romfile="
output=$(OMAKASEBSD_VM_POINTER=mouse OMAKASEBSD_VM_NIC=virtio launch)
assert_contains "$output" "-device usb-mouse,bus=vm-usb.0,id=vm-mouse "
assert_not_contains "$output" "usb-tablet"
assert_contains "$output" "-device virtio-net-pci,id=vm-nic,netdev=vm-net,"
assert_not_contains "$output" "e1000e"

# --- the display: whole Mac pixels per guest pixel, within a pixel budget -------
# Full screen on a Retina panel: 3024x1964 pixels, halved.
output=$(launch)
assert_contains "$output" "bochs-display,id=vm-display,xres=1512,yres=982,vgamem=16M,"
assert_contains "$output" "Display: 1512x982, budget 2304000 pixels, 16 MiB display memory"
# A window: 16:10 in nine tenths of the usable area, its first mode in pixels.
output=$(OMAKASEBSD_VM_IMMERSIVE=0 launch)
assert_contains "$output" "xres=1320,yres=824,vgamem=16M,"
assert_contains "$output" "Display: 1320x824 in a 1320x824-point window"
for points in '' '3024x1964;reboot' '99999x1964@1 1x1' '30x20' '1512x982'; do
  output=$(FAKE_DISPLAY_POINTS=$points launch)
  assert_contains "$output" "xres=1920,yres=1080,vgamem=16M,"
done
assert_contains "$(FAKE_DISPLAY_POINTS='99999x1964@1 1x1' launch)" "ignoring unexpected display size"
# A 1x display above the budget is halved, not scaled by a fraction.
assert_contains "$(FAKE_DISPLAY_POINTS='3440x1440@1 3440x1387' launch)" "xres=1720,yres=720,vgamem=16M,"
output=$(FAKE_DISPLAY_POINTS='3440x1440@1 3440x1387' OMAKASEBSD_VM_IMMERSIVE=0 launch)
assert_contains "$output" "xres=1920,yres=1200,vgamem=16M,"
assert_contains "$output" "in a 1920x1200-point window"
assert_contains "$(FAKE_DISPLAY_POINTS='2560x1440@1 2560x1415' launch)" "xres=1280,yres=720,vgamem=16M,"
assert_contains "$(FAKE_DISPLAY_POINTS='1920x1200@1 1920x1175' launch)" "xres=1920,yres=1200,vgamem=16M,"
# The budget can be raised, to the display's own pixels, or lowered; the
# memory holds the largest mode the budget allows.
output=$(FAKE_DISPLAY_POINTS='3440x1440@1 3440x1387\n1512x982@2 1512x945' OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=4953600 launch)
assert_contains "$output" "xres=3440,yres=1440,vgamem=32M,"
assert_contains "$(OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=33177600 launch)" "vgamem=128M,"
assert_contains "$(OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=307200 launch)" "xres=640,yres=480,"
grep -q '^export OMAKASEBSD_DISPLAY_MAX_PIXELS=\$display_max_pixels$' "$resources/scripts/run-qemu-gpu.sh" ||
  fail "QEMU's display must get the same pixel budget"

# --- the VM persists ---------------------------------------------------------------
printf 'guest data' | dd of="$state/shell/disk.img" conv=notrunc 2>/dev/null
launch_env=()
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
[[ $(head -c 10 "$state/shell/disk.img") == 'guest data' ]] || fail "the persistent disk was replaced"
assert_not_contains "$output" "Launch phase: preparing"

# --- a real launch grows the disk, keeps the lock and cleans up --------------------
# One run directory belongs to a launcher that is gone, the other to this shell.
dead=$(mktemp -d '/private/tmp/omakasebsd-vm.XXXXXX')
alive=$(mktemp -d '/private/tmp/omakasebsd-vm.XXXXXX')
stale_runs=("$dead" "$alive")
printf 'run-qemu-gpu:v2:999999\n' >"$dead/.run-qemu-gpu.owner"
printf 'run-qemu-gpu:v2:%s\n' "$$" >"$alive/.run-qemu-gpu.owner"
launch_env=(OMAKASEBSD_VM_DRY_RUN=0 OMAKASEBSD_VM_DISK_GIB=1)
output=$(launch) && fail "the fake QEMU launch succeeded"
assert_contains "$output" "run-qemu-gpu: QEMU exited before it was ready"
[[ $(stat -f %z "$state/shell/disk.img") == 1073741824 ]] || fail "the disk was not grown to 1 GiB"
[[ ! -e $dead ]] || fail "a stale run directory was kept"
[[ -d $alive ]] || fail "a live run directory was removed"
work=$(sed -n 's/.*unix:\/tmp\/\(omakasebsd-vm\.[A-Za-z0-9]*\)\/qmp.sock.*/\1/p' "$test_root/qemu-invocations" | head -1)
[[ -n $work && ! -e /private/tmp/$work ]] || fail "the run directory was not removed"
[[ $(<"$test_root/qemu-executables") == "$resources/runtime/bin/Try OmakaseBSD -> " ]] ||
  fail "Try OmakaseBSD did not start its QEMU directly"
# A smaller size never shrinks the disk. Another product starts QEMU from an
# app bundle with its name, which the Dock shows.
: >"$test_root/qemu-executables"
launch_env=(OMAKASEBSD_VM_DRY_RUN=0 OMAKASEBSD_VM_DISK_GIB=1 OMAKASEBSD_PRODUCT_NAME='OmakaseBSD Installer')
launch >/dev/null && fail "the fake QEMU launch succeeded"
[[ $(stat -f %z "$state/shell/disk.img") == 1073741824 ]] || fail "the disk changed size"
product_start=$(head -1 "$test_root/qemu-executables")
[[ $product_start =~ ^/private/tmp/omakasebsd-vm\.[A-Za-z0-9]{6}/product/OmakaseBSD\ Installer\.app/Contents/MacOS/OmakaseBSD\ Installer\ -\>\ (.*)$ &&
  ${BASH_REMATCH[1]} == "$resources/runtime/bin/Try OmakaseBSD" ]] || fail "QEMU did not start under the product's name: $product_start"
[[ $(tail -n +2 "$test_root/qemu-executables") == $'CFBundleExecutable=OmakaseBSD Installer\nCFBundleName=OmakaseBSD Installer\nCFBundleDisplayName=OmakaseBSD Installer\nCFBundlePackageType=APPL' ]] ||
  fail "the product's app bundle does not name the product"
assert_contains "$(<"$test_root/qemu-invocations")" "-name guest=OmakaseBSD Installer "
: >"$test_root/qemu-invocations"

# The lock refuses a second launch of the same VM.
exec 8>>"$state/shell/lock"
/usr/bin/lockf -s -t 0 8 || fail "could not take the test lock"
launch_env=()
output=$(launch) && fail "a locked VM launched"
assert_contains "$output" "run-qemu-gpu: this VM is already open"
exec 8>&-

# --- disposable VMs -------------------------------------------------------------------
# A disposable VM clones the storage folder's factory and leaves the VM alone.
output=$(launch --ephemeral)
assert_not_contains "$output" "Launch phase: preparing"
assert_not_contains "$output" "-add-fd"
assert_contains "$output" "file=/private/tmp/omakasebsd-vm."
[[ $(head -c 10 "$state/shell/disk.img") == 'guest data' ]] || fail "an ephemeral launch touched the persistent disk"
# A session-only storage folder clones from OMAKASEBSD_VM_FACTORY_CACHE.
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$test_root/session" OMAKASEBSD_VM_FACTORY_CACHE="$state/shell-factory")
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_not_contains "$output" "Launch phase: preparing"
[[ -f $test_root/session/shell/disk.img ]] || fail "the session VM was not created"

# --- resets ------------------------------------------------------------------------------
launch_env=()
output=$(launch --reset-storage-only)
assert_contains "$output" "[qemu-gpu] Reset phase: checking"
assert_contains "$output" "[qemu-gpu] Reset phase: deleting"
assert_contains "$output" "[qemu-gpu] Reset phase: finishing"
assert_contains "$output" "Reset complete"
assert_not_contains "$output" "Launch phase"
[[ ! -e $state/shell/disk.img && ! -e $state/shell/efi-vars.fd ]] || fail "reset kept the VM"
[[ -f $state/shell-factory/$sha.img ]] || fail "reset removed the factory cache"
qemu_ran && fail "a reset started QEMU"
output=$(launch --reset-storage)
[[ -f $state/shell/disk.img ]] || fail "reset-and-launch did not create a new VM"

# --- the first-run answers ------------------------------------------------------------
# The seed (FirstRunSeed.swift) goes to a VM created now and to no other, and
# the file the app handed over is gone either way.
seed_file=$test_root/seed.img
printf 'OMAKASEBSD-SEED 1\npassword=secret\nEND\n' >"$seed_file"
launch_env=(OMAKASEBSD_VM_SEED=$seed_file)
output=$(launch --reset-storage)
assert_contains "$output" "id=vm-seed,file=/private/tmp/omakasebsd-vm."
assert_contains "$output" "-device virtio-blk-pci,drive=vm-seed,serial=vm-seed"
assert_not_contains "$output" "secret"
[[ ! -e $seed_file ]] || fail "the seed stayed where the app left it"
printf 'OMAKASEBSD-SEED 1\npassword=secret\nEND\n' >"$seed_file"
output=$(launch)
assert_not_contains "$output" "vm-seed"
[[ ! -e $seed_file ]] || fail "a seed for an existing VM was kept"
launch_env=(OMAKASEBSD_VM_SEED=relative/seed.img)
output=$(launch) && fail "a relative seed path was accepted"
assert_contains "$output" "OMAKASEBSD_VM_SEED must be an absolute path"
launch_env=()

# --- USB passthrough ------------------------------------------------------------------
# The app's exact-port form (USBPassthrough.swift).
launch_env=(OMAKASEBSD_VM_USB_HOST=vendorid=0x05ac,productid=0x12a8,hostbus=1,hostport=2.1)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "-device qemu-xhci,id=vm-usb,streams=off"
assert_contains "$output" "-device usb-host,bus=vm-usb.0,id=vm-usb-host,vendorid=0x05ac,productid=0x12a8,hostbus=1,hostport=2.1"
write_qemu ''
output=$(launch) && fail "a QEMU without exact USB bus matching was accepted"
assert_contains "$output" "exact USB bus matching"
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'

# --- the Mac's dedicated keys ---------------------------------------------------------
launch_env=(OMAKASEBSD_VM_HOST_KEYS=144,145)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=144:145 "
# Empty sends every dedicated key to OmakaseBSD: no option at all, so a QEMU
# without the host-keys patch still launches.
write_qemu 'exact bus 0 matching'
launch_env=(OMAKASEBSD_VM_HOST_KEYS=)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off "
assert_not_contains "$output" "host-keys="
launch_env=()
output=$(launch) && fail "a QEMU without the host-keys option was accepted"
assert_contains "$output" "cannot leave the Mac's dedicated keys with macOS"
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'
for host_keys in 256 abc 1,,2 ,144 144, 1:2 -1 1234 123+ 123+fn +ctrl 123ctrl 256+ctrl 123+ctrl+ 123+ctrl:124+ctrl; do
  launch_env=(OMAKASEBSD_VM_HOST_KEYS="$host_keys" OMAKASEBSD_VM_STATE_ROOT="$test_root/untouched")
  output=$(launch) && fail "host keys $host_keys were accepted"
  assert_contains "$output" "OMAKASEBSD_VM_HOST_KEYS must be comma-separated keycodes from 0 to 255"
  [[ ! -e $test_root/untouched ]] || fail "host keys $host_keys touched storage"
done
# Shortcuts carry their modifiers and need a QEMU that reads them; a QEMU
# without them still takes bare keycodes.
launch_env=(OMAKASEBSD_VM_HOST_KEYS=160,123+ctrl,124+ctrl,18+opt+shift+cmd)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=160:123+ctrl:124+ctrl:18+opt+shift+cmd "
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off'
output=$(launch) && fail "a QEMU without host shortcuts was accepted"
assert_contains "$output" "cannot leave shortcuts with macOS"
launch_env=(OMAKASEBSD_VM_HOST_KEYS=144,145)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=144:145 "
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'
host_keys=144
for _ in $(seq 64); do host_keys+=,1+ctrl; done
launch_env=(OMAKASEBSD_VM_HOST_KEYS="$host_keys")
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "host-keys=144:1+ctrl:"
launch_env=(OMAKASEBSD_VM_HOST_KEYS="$host_keys,1+ctrl" OMAKASEBSD_VM_STATE_ROOT="$test_root/untouched")
output=$(launch) && fail "65 host shortcuts were accepted"
assert_contains "$output" "at most 64 shortcuts"
[[ ! -e $test_root/untouched ]] || fail "too many host shortcuts touched storage"
# Media transport keys go to the guest only when enabled.
launch_env=(OMAKASEBSD_VM_MEDIA_KEYS=1)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=131:144:145:160:176:177:178,media-keys=on "
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes'
output=$(launch) && fail "a QEMU without the media-keys option was accepted"
assert_contains "$output" "cannot send the Mac's media keys to the guest"
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'
launch_env=(OMAKASEBSD_VM_MEDIA_KEYS=2 OMAKASEBSD_VM_STATE_ROOT="$test_root/untouched")
output=$(launch) && fail "media keys 2 were accepted"
assert_contains "$output" "OMAKASEBSD_VM_MEDIA_KEYS must be 0 or 1"
[[ ! -e $test_root/untouched ]] || fail "invalid media keys touched storage"
# The release shortcut needs a QEMU that reads it. Unset keeps QEMU's own
# Control-Option-G.
launch_env=()
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=131:144:145:160:176:177:178 "
assert_not_contains "$output" "release-key="
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd' 'release-key must be one keycode'
launch_env=(OMAKASEBSD_VM_RELEASE_KEY=5+ctrl+opt)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,host-keys=131:144:145:160:176:177:178,release-key=5+ctrl+opt "
launch_env=(OMAKASEBSD_VM_RELEASE_KEY=48+opt+shift+cmd OMAKASEBSD_VM_HOST_KEYS=)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "swap-opt-cmd=off,release-key=48+opt+shift+cmd "
for release_key in 5 5+ 256+ctrl 1234+ctrl 5+ctrl,6+ctrl 5+ctrl:6+ctrl +ctrl 5+fn 5ctrl abc; do
  launch_env=(OMAKASEBSD_VM_RELEASE_KEY="$release_key" OMAKASEBSD_VM_STATE_ROOT="$test_root/untouched")
  output=$(launch) && fail "release key $release_key was accepted"
  assert_contains "$output" "OMAKASEBSD_VM_RELEASE_KEY must be one keycode from 0 to 255"
  [[ ! -e $test_root/untouched ]] || fail "release key $release_key touched storage"
done
write_qemu 'exact bus 0 matching' 'host-keys must be keycodes' 'media-keys=on|off' 'optional +ctrl, +opt, +shift or +cmd'
launch_env=(OMAKASEBSD_VM_RELEASE_KEY=5+ctrl+opt)
output=$(launch) && fail "a QEMU without the release key was accepted"
assert_contains "$output" "cannot release the keyboard from a shortcut"
launch_env=(OMAKASEBSD_VM_RELEASE_KEY=)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_not_contains "$output" "release-key="

# --- bridged networking ------------------------------------------------------------------
# A dry run never starts the network helper (this bundle has none) and the
# persistent VM gets its saved address.
launch_env=(OMAKASEBSD_NETWORK_MODE=bridged OMAKASEBSD_NETWORK_INTERFACE=en0 OMAKASEBSD_NETWORK_BRIDGED_SSH=1
  OMAKASEBSD_VM_PORT_FORWARDS=tcp:2222:22)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "addr.path=/private/tmp/bridge-dry-run/network.sock"
assert_not_contains "$output" "hostfwd="
mac=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["mac"])' "$state/network-identities/current.json")
assert_contains "$output" "mac=$mac,"
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "mac=$mac,"

# --- invalid inputs are refused before storage is touched ----------------------------------
untouched="$test_root/untouched"
for setting in OMAKASEBSD_VM_CPUS=2 OMAKASEBSD_VM_MEMORY_MIB=1024 OMAKASEBSD_VM_MEMORY_MIB=lots \
  OMAKASEBSD_VM_DISK_GIB=0 OMAKASEBSD_VM_DISK_GIB=9000 \
  'OMAKASEBSD_VM_USB_HOST=vendorid=0x05ac,romfile=/etc/hosts' 'OMAKASEBSD_VM_USB_HOST=vendorid=0x05ac -s' \
  OMAKASEBSD_VM_HVF_TRACE_LOG=relative.log OMAKASEBSD_VM_IMMERSIVE=2 OMAKASEBSD_VM_DRY_RUN=2 \
  OMAKASEBSD_NETWORK_MODE=vmnet OMAKASEBSD_VM_POINTER=absolute OMAKASEBSD_VM_POINTER=' mouse' \
  OMAKASEBSD_VM_NIC=e1000 OMAKASEBSD_VM_NIC=rtl8139 OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=1000 OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=99999999 \
  OMAKASEBSD_VM_DISPLAY_MAX_PIXELS=2e6 OMAKASEBSD_VM_DEBUG_QMP=relative.sock OMAKASEBSD_VM_DEBUG_QMP=/tmp/a,b \
  OMAKASEBSD_VM_PORT_FORWARDS=tcp:22:22:22; do
  launch_env=("$setting" OMAKASEBSD_VM_STATE_ROOT="$untouched")
  output=$(launch) && fail "$setting was accepted"
  [[ $output == *run-qemu-gpu:* || $output == *'Network mode'* || $output == *forward* ]] ||
    fail "$setting failed without a launcher error: $output"
  [[ ! -e $untouched ]] || fail "$setting touched storage"
done

# --- a release app's downloaded factory ---------------------------------------------------
# A release app carries no image. An existing VM still launches; a new one
# needs the app's verified download (FactoryImageDownload.swift).
downloaded="$test_root/downloaded.img.zst"
mv "$resources/guest/omakasebsd-arm64.img.zst" "$downloaded"
rm -f "$state/shell-factory/$sha.img"
launch_env=()
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_not_contains "$output" "Launch phase: preparing"
# A VM made from an older factory keeps its own disk: a newer app neither
# replaces it nor needs the new image, and leaves the old factory disk alone.
older=$test_root/older
old_sha=$(printf 'older factory' | shasum -a 256 | cut -d' ' -f1)
mkdir -p "$older/shell" "$older/shell-factory"
printf 'older guest' >"$older/shell/disk.img"
printf 'older factory' >"$older/shell-factory/$old_sha.img"
printf '{"format":1,"kind":"omakasebsd-vm","factory":"%s","created":"2026-01-01T00:00:00Z"}\n' "$old_sha" >"$older/shell/vm.json"
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$older")
output=$(launch) || { printf "%s\n" "$output" >&2; fail "a VM from an older factory did not launch"; }
assert_not_contains "$output" "Launch phase: preparing"
[[ $(head -c 11 "$older/shell/disk.img") == 'older guest' && -f $older/shell-factory/$old_sha.img &&
  ! -e $older/shell-factory/$sha.img ]] || fail "a VM from an older factory was changed"
grep -q "\"factory\":\"$old_sha\"" "$older/shell/vm.json" || fail "the VM's factory record was rewritten"
fresh="$test_root/fresh"
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$fresh")
output=$(launch) && fail "a new VM was created without the factory image"
assert_contains "$output" "run-qemu-gpu: the OmakaseBSD image has not been downloaded"
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$fresh" OMAKASEBSD_VM_FACTORY_IMAGE=relative.img.zst)
output=$(launch) && fail "a relative factory image was accepted"
assert_contains "$output" "OMAKASEBSD_VM_FACTORY_IMAGE must be an absolute path"
# A failed decompression (a full disk) leaves no partial disk behind.
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$fresh" OMAKASEBSD_VM_FACTORY_IMAGE="$downloaded" FAKE_ZSTD_FAIL=1)
output=$(launch) && fail "a failed decompression was accepted"
assert_contains "$output" "run-qemu-gpu: could not decompress the factory disk"
[[ ! -e $fresh/shell-factory/$sha.img.partial && ! -e $fresh/shell/disk.img ]] ||
  fail "a failed decompression left files behind"
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$fresh" OMAKASEBSD_VM_FACTORY_IMAGE="$downloaded" FAKE_ZSTD_HALFWAY=1)
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
assert_contains "$output" "Launch phase: preparing"
assert_contains "$output" "[qemu-gpu] Launch progress: 50"
assert_not_contains "$output" "Launch progress: 100"
[[ -f $fresh/shell/disk.img && -f $fresh/shell-factory/$sha.img ]] || fail "the downloaded factory did not create a VM"
printf 'damaged' >"$test_root/damaged.img.zst"
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$test_root/damaged" OMAKASEBSD_VM_FACTORY_IMAGE="$test_root/damaged.img.zst")
output=$(launch) && fail "a damaged factory image was accepted"
assert_contains "$output" "run-qemu-gpu: the OmakaseBSD factory image is damaged"
# The bundled image wins over a download.
launch_env=(OMAKASEBSD_VM_STATE_ROOT="$test_root/bundled" OMAKASEBSD_VM_FACTORY_IMAGE="$test_root/damaged.img.zst")
mv "$downloaded" "$resources/guest/omakasebsd-arm64.img.zst"
output=$(launch) || { printf "%s\n" "$output" >&2; fail "launch failed"; }
[[ -f $test_root/bundled/shell/disk.img ]] || fail "the bundled factory did not win over a download"

# --- storage location checks -------------------------------------------------------------
launch_env=(OMAKASEBSD_VM_TEST_FS_TYPE=exfat)
output=$(launch) && fail "a non-APFS storage folder was accepted"
assert_contains "$output" "requires an APFS volume"
for broad in /tmp /Users relative/path; do
  launch_env=(OMAKASEBSD_VM_STATE_ROOT="$broad")
  output=$(launch) && fail "storage folder $broad was accepted"
  assert_contains "$output" "run-qemu-gpu:"
done
rm -f "$state/shell-factory/$sha.img"
launch_env=(OMAKASEBSD_VM_TEST_FREE_BYTES=1024 OMAKASEBSD_VM_STATE_ROOT="$test_root/full")
output=$(launch) && fail "a launch without free space was accepted"
assert_contains "$output" "not enough free space"
[[ ! -e $test_root/full/shell/disk.img ]] || fail "a VM was created without free space"
# Half the disk plus 1 GiB, or the factory's data bytes plus 1 GiB.
assert_contains "$output" "1026 MiB required"
cp "$resources/guest/factory.json" "$test_root/factory.json"
sed -i '' 's/"bytes":4194304,/"bytes":4194304,"data_bytes":4194304,/' "$resources/guest/factory.json"
output=$(launch) && fail "a launch without free space was accepted"
assert_contains "$output" "1028 MiB required"
mv -f "$test_root/factory.json" "$resources/guest/factory.json"

# --- the app's error mapping and the Cocoa keyboard env -------------------------------------
grep -q '^export OMAKASEBSD_KEYBOARD=\$keyboard$' "$resources/scripts/run-qemu-gpu.sh" ||
  fail "the Cocoa display must get the same keyboard geometry as the guest"
grep -q '^  echo "run-qemu-gpu: \$\*" >&2$' "$resources/scripts/run-qemu-gpu.sh" ||
  fail "errors must keep the run-qemu-gpu: prefix the app maps"
qemu_ran && fail "QEMU was started outside the real-launch case"

echo "run-qemu-gpu.test: ok"
