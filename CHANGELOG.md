# Changelog

What changed in each release of Try OmakaseBSD, the app and the OmakaseBSD image it downloads. Releases are on the [releases page](https://github.com/omakasebsd/omakasebsd-try/releases).

## 0.1.4

### App

- Full screen in Immersive Mode has a way out with the mouse. Rest the pointer at the top edge for half a second and a bar with Exit Full Screen appears; it goes when the pointer moves below it. OmakaseBSD's own bar at the same edge works as before: a click or a drag there reaches the VM, and the bar stays away until the pointer has left the edge.

### Image

The same image as in 0.1.3. Update > OmakaseBSD brings the packages published since then.

## 0.1.3

### Image

- Setup > AI gives the agents, Crush and Hermes Agent, their models:
  - Routstr over Lightning: pay an invoice and use the models, without an account. The sats are in a Cashu wallet in the VM. Requests are confidential by default: the Routstr node that serves them cannot read the prompt or the answer. The model's provider can. When no node offers a model confidentially, the request fails; Setup > AI switches to normal requests.
  - The wallet can be backed up, deposits can be reclaimed from the nodes, and sats can be sent out to a Lightning address or invoice.
  - Own API Key or Login opens the agents' own choice of provider. Nothing of Routstr is installed then.
- The agents know that they run on OpenBSD. Omarchy's skills are patched for it, and two new ones cover OmakaseBSD and its administration.
- Flare, a Signal client, and Fastfetch are installed.
- `omakase-update` is a package, so it is updated like the others. It also updates firmware, and no longer fails because of packages that are in no repository.
- The shortcuts that opened web services, such as HEY, are off. They are at the end of `~/.config/hypr/bindings.lua`, commented out.
- Omarchy 4.0.0alpha0p33 and Crush 1.1.0.

A VM made from an earlier image gets all of this with Update > OmakaseBSD. The first time, pkg_add finds the old `omakase-update` and asks `Repair ? [y/N/a]`. Answer `y`.

## 0.1.2

### App

- Before a new VM starts for the first time, a form asks for your user name, full name, password, host name, keyboard layout and time zone. The time zone comes from the Mac; the keyboard starts on English (US). The answers reach the VM once, on a small disk that the VM wipes as soon as it has read them, and the password is not kept on the Mac: not in the settings, not in the logs, not in the app's folders. Skip keeps the user omakase with the password omakase.
- The form's keyboard list is the one Setup > Keyboard shows in the VM: every layout with its variants, such as Slovak (qwerty) beside Slovak.
- The clipboard is shared with the VM in both directions: UTF-8 text up to 1 MiB. Settings > Share Clipboard and the app menu turn it off. What was on the Mac's clipboard before the VM started, and text that password managers mark as concealed, stays on the Mac.
- When the app does not have Accessibility, Home says so at every start, with a button that asks for it and opens the setting. Without it, Super+Space and other system shortcuts reach macOS instead of OmakaseBSD. A new version of the app is a different app to macOS, which keeps the old entry but does not apply it and does not ask again; earlier versions asked only once.
- The app icon is sharp at 16 and 32 pixels, as in System Settings > Accessibility. Those sizes showed noise.
- The clipboard travels over a second, isolated network of the VM's own, which reaches nothing but the app. OpenBSD has no virtio console on arm64, and QEMU's USB serial adapter carried text from the Mac at only a few kilobytes a second.

### Image

- The first boot applies the answers of the app's form (try/firstboot), and sets the console's keyboard to the one nearest to the desktop's: wscons has no Slovak or Czech map, so their QWERTY variants get US English and QWERTZ gets German.
- The guest's half of the shared clipboard, which only the desktop's user can reach.
- The desktop keeps the window's size when its configuration is loaded again, for example after Setup > Keyboard. It went back to the size the session started with until the window was resized.
- Omarchy 4.0.0alpha0p16:
  - The first session no longer reports "Lua execution timeout in config reload", which left some keyboard shortcuts and menu actions without effect until a reboot. Hyprland gives its configuration 1.5 seconds to load, and the NVIDIA and Apple Silicon detectors it started, which cannot succeed on OpenBSD, used that up on a busy first boot.
  - The colour picker (Super+Print) and the other first-use features started from a key no longer hang when doas asks for a password. The install now asks in a terminal of its own, as it already did from the menu.
  - Reboot and Shut Down, from the menu or from the app, no longer leave core files (Hyprland.core, start-hyprland.core) in the home. The desktop session now ends in order before the system stops seatd, and the session dumps no core files.
  - The bar has no agents panel. It offered only agents and sign-ins that OpenBSD does not have. Crush stays in the menu and is the default agent.
  - Setup > Git installs the GitHub CLI when it is missing.
- LocalSend 0.1.1.
- Crush 1.0.0, and the GitHub CLI (gh) is installed.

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
