# Changelog

What changed in each release of Try OmakaseBSD, the app and the OmakaseBSD image it downloads. Releases are on the [releases page](https://github.com/omakasebsd/omakasebsd-try/releases).

## 0.1.1

### App

- The Mac's pointer no longer shows on top of the guest's. It is hidden while it is over the VM and comes back over the title bar, outside the window, under dialogs, and while the VM is paused or shows a text console. `OMAKASEBSD_VM_HOST_CURSOR=1` keeps it shown.

### Image

- The first boot grows the disk with a corrected growfs. OpenBSD's growfs moves blocks wrongly when it grows a filesystem in place, and on a 64 GB disk the first boot of 0.1.0's image could stop in the kernel debugger.
- OpenBSD's kernel fixes reach the VM. The image carries the kernel's objects, so `syspatch` installs kernel errata and the kernel is relinked at every boot (KARL), as on any OpenBSD system.
- `omakase-update` and Update > OmakaseBSD install OpenBSD's patches and packages. Until OmakaseBSD has its own arm64 packages, they come from OpenBSD's mirror alone.
- The desktop is Omarchy 4.0.0alpha0p12 (0.1.0 had alpha0p6):
  - OmakaseBSD's look: the fugu is the bar's menu button and is drawn on every theme's wallpaper and the lock screen. Reboot and Shut Down fade to the fugu, About shows OmakaseBSD's release, and the pointer is Adwaita's.
  - Reboot, Shut Down and Suspend work without a password. Log Out leaves a single bar.
  - The network panel, DNS, hostname, timezone and time use OpenBSD's tools. The bar shows a battery only where there is one, so there is none in the VM.
  - Setup > Keyboard takes several layouts with a switch key, a Compose key, and Caps Lock as Ctrl or Escape.
  - Screenshots use grim and slurp. Install > Package and Remove > Package use pkg_add and pkg_delete, and offer only what OpenBSD packages.
  - Share and Receive open LocalSend (localsend-gui).
  - Menu entries that cannot work on OpenBSD are gone, among them Bluetooth, snapshots, dictation, the screensaver and the launchers of proprietary web apps.
- The colour picker, Nightlight and Share and Receive install hyprpicker, hyprsunset and LocalSend the first time they are used, from packages carried on the image, so this works without a network. They are signed with a key made for this image alone, whose secret key was destroyed during the build.

## 0.1.0

First preview. A Mac app, forked from [Try Omarchy](https://github.com/omacom/try-omarchy), that downloads the OmakaseBSD image (OpenBSD 8.0 with Hyprland and Omarchy), checks it against the digest built into the app, and runs it in a virtual machine.

- The VM gets 8 GB of memory on a Mac with 16 GB or more, and 4 GB otherwise.
- The download resumes if it is interrupted.
- On the first boot the VM restarts once by itself while it grows its disk to the full size.
- The guest's screen follows the size of the window, or of the display in full screen, divided by a whole factor when it would be more than about 2.3 million pixels.
- The VM's disks and the downloaded image are excluded from Time Machine backups.
