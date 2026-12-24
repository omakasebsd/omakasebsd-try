# Architecture

Try OmakaseBSD packages three pieces into one macOS app:

1. A Swift/AppKit launcher, `omakasebsd-vm-helper`, from Try Omarchy.
2. A patched QEMU 11.1.1 runtime and an edk2 UEFI firmware.
3. A factory disk: an OpenBSD/arm64 install ([factory image](factory-image.md)).

```text
Try OmakaseBSD.app
└── Swift/AppKit launcher
    └── run-qemu-gpu.sh
        └── QEMU (HVF, Cocoa) + edk2 with QemuVideoDxe
            └── OpenBSD's BOOTAA64.EFI → bsd.mp
                └── the console on the EFI framebuffer
```

## What happens when the app opens

The launcher shows a start menu. Launching runs `Resources/scripts/run-qemu-gpu.sh`, which checks the factory, prepares the VM's storage and starts QEMU. The script reports its steps as `[qemu-gpu] Launch phase: …` lines, which the start menu shows, and ends with `[qemu-gpu] Ready. QMP: <socket>`. The launcher then holds QEMU's QMP socket. It pauses the VM before the Mac sleeps and resumes it after wake, and powers it down when the app quits.

QEMU runs the guest under Apple's Hypervisor framework on a `virt` machine with GICv3. Its Cocoa display shows the guest in the app's window or in full screen. With the Accessibility permission, the Cocoa layer captures Command chords and sends Command as Super.

Immersive full screen hides the Mac's menu bar, title bar and Dock. When the pointer rests at the top edge of the screen for half a second, QEMU shows a bar of its own there, with Exit Full Screen, and takes it away when the pointer moves below it. The wait keeps the guest's bar, which is at the same edge, usable: a click or a drag at the edge goes to the guest, and no bar appears until the pointer has left the edge. macOS's own bars have no such wait, so only full screen with Immersive Mode off uses them. While the VM holds a relative pointer (`OMAKASEBSD_VM_POINTER=mouse`, or before OpenBSD has started its USB tablet), there is no pointer position to go by; the Release keyboard and mouse shortcut, Control-Option-G by default, frees the pointer first.

## The virtual hardware

| Device | QEMU | OpenBSD |
| --- | --- | --- |
| Display | `bochs-display`, sized to the window or the screen within a pixel budget | `bochsdrm` in the OmakaseBSD image's kernel; `simplefb` in stock OpenBSD |
| Keyboard and pointer | `qemu-xhci`, `usb-kbd`, `usb-tablet` (or `usb-mouse`) | `xhci`, `ukbd`, `ums` |
| Disk | `virtio-blk-pci`, raw file | `vioblk` |
| Network | `e1000e` (or `virtio-net-pci`), user-mode NAT or a bridge | `em` (or `vio`) |
| Clipboard | `virtio-net-pci` on an isolated user-mode network of its own | `vio` |
| First-run answers | `virtio-blk-pci`, raw 64 KiB file, only when the VM is created | `vioblk` |
| Randomness | `virtio-rng-pci` | `viornd` |
| Memory balloon | `virtio-balloon-pci` | `viomb` |
| Serial console | `-serial file:console.log` | `com0` |

The guest draws on the CPU, so the area of its display is capped by a pixel budget, 2,304,000 pixels (1920x1200) by default. The guest's size is the window's or the screen's size in Mac pixels, divided by the smallest whole factor that fits the budget, so each guest pixel covers a whole number of Mac pixels and the picture stays sharp: a 3440x1440 display at 1x runs the guest at 1720x720 in full screen, and a Retina display at its size in points. A window opens at 16:10, at most 1920x1200 points and nine tenths of the screen, and the guest starts at that size. `OMAKASEBSD_VM_DISPLAY_MAX_PIXELS` raises or lowers the budget; at 4953600 a 3440x1440 display runs 1:1, at about a fifth of the frame rate. The display memory holds the largest mode the budget allows.

The display reports the size as its preferred mode (EDID), which the firmware's QemuVideoDxe driver sets at boot. When the window or the screen changes size, QEMU rewrites the EDID with the new size about a second after the change ends (bochs-display's `ui_info`; the EDID is in BAR 2 at offset 0). The device has no hotplug interrupt, so a guest that wants to follow polls the EDID. Until the guest switches, the window shows the old picture scaled with its aspect kept: by whole factors when it is enlarged, by fractions only when it is shrunk.

Stock OpenBSD has no driver for `bochs-display` on arm64 and keeps the firmware's framebuffer as its console. The OmakaseBSD image's kernel adds `bochsdrm`, a KMS driver, so Hyprland has a DRM device; Mesa renders in software (llvmpipe).

Stock ArmVirtQemu drives only ramfb and virtio-gpu, so `macos/build-uefi-firmware.sh` builds edk2 with QemuVideoDxe added. The variable store is 64 MiB per VM.

The network card is `e1000e`: OpenBSD's `vio` stalled under a long inbound stream (QEMU: "Guest moved used index", the guest: "device needs reset"), and `em` did not. `OMAKASEBSD_VM_NIC=virtio` selects `virtio-net-pci`.

The clipboard has a network of its own, `10.254.254.0/24` with `restrict=on`, so it reaches neither the Mac nor the outside and works the same with NAT or a bridge. QEMU hands the guest's connections to `10.254.254.100` port 7277 to `clipboard.sock` beside the QMP socket (a `guestfwd`), which `ClipboardSharing.swift` connects to while sharing is on. The guest gives the interface, found by its MAC address `52:54:00:0c:1b:0a`, a fixed address, and its pf lets only the desktop's user connect. The messages are `OCB1`, a type byte, a 32-bit big-endian length and the text; `T` is UTF-8 text of up to 1 MiB, and `H` is a hello, which either side sends when it connects and which the app answers with the Mac's text if it was copied since sharing started. OpenBSD has no virtio console on arm64, and QEMU's `usb-serial` passed input to the guest at a few kilobytes a second. The guest's side is `try/clipboard.c` in the OmakaseBSD repository.

Before a new VM's first boot, the launcher asks for the first-run answers (`FirstRunForm.swift`, `FirstRunSeed.swift`) and writes them to a 64 KiB raw file in a private folder, which it passes as `OMAKASEBSD_VM_SEED`. `run-qemu-gpu.sh` moves the file into its run directory and attaches it as a second disk only when it creates the VM's disk in that launch, and deletes it otherwise; the run directory goes when QEMU stops. The guest reads it once at its first boot, overwrites it with zeros (`try/firstboot` in the OmakaseBSD repository) and applies the user, password, host name, keyboard and time zone. The password is written nowhere else on the Mac.

A guest reboot is a reset inside QEMU (`-action reboot=reset`): QEMU keeps running, and the app sees no exit. Powering the guest off ends QEMU.

## Quitting

Quit and the window's close button ask the guest to shut down with an ACPI power-button press, and the app quits when the guest has powered off. A guest that has not powered off within 30 seconds is stopped, and so is a paused guest; the dialog says so. **Machine → Power Down** does the same without the timeout.

## VM storage

Normal launches keep one VM under `~/Library/Application Support/Try OmakaseBSD/VM/v1`, or a folder chosen in the launcher:

| Path | Contents |
| --- | --- |
| `shell/disk.img` | The VM's disk, an APFS clone of the factory disk |
| `shell/efi-vars.fd` | The VM's UEFI variable store |
| `shell/vm.json` | The factory identity the VM was created from |
| `shell/lock` | The launcher's lock, held for as long as QEMU runs |
| `shell/console.log` | The guest's serial console, with the previous boot in `console.log.1` |
| `shell-factory/<sha256>.img` | The decompressed factory disk, kept once per factory |
| `network-identities/` | The bridged-mode MAC address |

On the first launch of a factory, the launcher checks the compressed disk's digest, decompresses it into `shell-factory/` and returns its zero blocks to APFS. Each new VM is then an APFS clone of that file. A disposable session clones the same file into a temporary folder and deletes it at exit.

The factory applies only when no VM exists. A new factory never replaces an existing VM's disk; a reset does.

The disk setting (64 GiB by default) grows the disk file sparsely and never shrinks it. OpenBSD does not grow its partitions by itself.

The folder must be on APFS: the launcher clones with `cp -c`, grows the disk sparsely and serializes launches with a `lockf` lock. Moving and deleting a VM run separate helper processes that hold the same lock; deleting moves the folder to the Trash.

## Build layout

- `macos/` builds the Swift launcher, the QEMU runtime and the firmware, and assembles the app. The runtime is relocated and signed before it enters the bundle.
- `scripts/stage-factory.py` stages the factory image into `dist/guest/`.
- `dist/` holds the outputs and is ignored by git.

## Trust model

The launcher checks the bundled `factory.json`, the compressed disk's digest before decompressing it, the decompressed size, the firmware, the app's code signature and the QEMU features it needs. Settings reach QEMU only through validated environment values; a stray value cannot add QEMU options. Nothing in the guest talks to the Mac except through the emulated devices.
