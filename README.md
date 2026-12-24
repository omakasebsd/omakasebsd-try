<p align="center">
  <img src="macos/OmakaseBSDIcon.svg" width="128" height="128" alt="Try OmakaseBSD icon">
</p>

<h1 align="center">Try OmakaseBSD</h1>

Try OmakaseBSD is a Mac app that runs OmakaseBSD, an opinionated OpenBSD distribution, with its Omarchy desktop (Hyprland) in a virtual machine on an Apple Silicon Mac. It is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy) by Eduardo Martinez. The launcher, the patched QEMU runtime and the VM storage come from there. The Linux guest and its Mac integrations do not.

Status: early development. The first preview is on the [releases page](https://github.com/omakasebsd/omakasebsd-try/releases): download `TryOmakaseBSD.dmg`, and the app fetches the OmakaseBSD image on its first launch. The app is not signed with an Apple Developer ID, so macOS asks you to allow it under System Settings > Privacy & Security > Open Anyway. To build it yourself, see below.

## What it does

- Runs OmakaseBSD/arm64 under Apple's Hypervisor framework at native CPU speed and shows its desktop in a window or in full screen. To leave full screen, rest the pointer at the top edge and press Exit Full Screen in the bar that appears.
- Creates a persistent VM from a factory disk image and keeps its disk between launches. A disposable VM and a factory reset are in the launcher.
- Port forwarding (SSH included), bridged networking and USB passthrough (experimental).
- Command works as Super once you grant Accessibility. Mac keyboard layouts are mapped.
- Quitting the app shuts OmakaseBSD down cleanly.

The desktop starts with the screen locked. **The user is `omakase` and the password is `omakase`**, the same in every copy of the image; it is also the password `doas` asks for.

The guest has a USB keyboard and tablet, a `bochs-display` screen, an Intel `e1000e` network card, and virtio block, random and balloon devices. The image's kernel adds a display driver for `bochs-display`, and Mesa draws the desktop on the CPU. The guest's screen takes the size of the window, or of the display in full screen, divided by the smallest whole factor that keeps it within about 2.3 million pixels, and changes size about a second after the window does.

The VM storage folder (by default `~/Library/Application Support/Try OmakaseBSD/VM/v1`), with its disks, the unpacked image and the download, is excluded from Time Machine: VM disks change while the VM runs, and backing them up would copy gigabytes every hour. Keep what matters inside the VM elsewhere, or run `tmutil removeexclusion` on the folder to back it up anyway.

Not there yet:

- No clipboard sharing, audio, camera or shared folder: OpenBSD has no drivers for the devices they need.
- No GPU acceleration; the desktop is drawn in software.
- No signature from an Apple Developer ID and no notarization, and the app does not update itself.

## Build and run

You need an Apple Silicon Mac with macOS 15 or newer, Xcode, and Homebrew's `meson`, `ninja`, `pkg-config` and `zstd`. Docker is not used.

```sh
make build FACTORY_IMAGE=/path/to/omakasebsd-try80.img.zst   # or a raw .img
make run
```

The image is built in the [OmakaseBSD repository](https://github.com/omakasebsd/omakasebsd), on its `try-arm64` branch, by `build/try-image.sh` in an OpenBSD/arm64 VM (its `try/README.md`). `FACTORY_IMAGE` can also be set in `local.mk`. Without it, `make` uses the newest `.build/factory/*.img.zst`. The image contract is in [docs/factory-image.md](docs/factory-image.md). `make help` lists the other targets.

## Docs

- [Architecture](docs/architecture.md): the app, QEMU, the firmware and the factory image.
- [Factory image](docs/factory-image.md): what a factory disk must look like.
- [Releasing](docs/releasing.md): how a release is made, tagged and published.
- [Contributing](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md).

## Credits and license

[MIT](LICENSE). Try OmakaseBSD is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy), created by [Eduardo Martinez](https://x.com/martiano) and the Try Omarchy contributors under the MIT license. Their copyright notice is kept in [LICENSE](LICENSE). Try OmakaseBSD is not affiliated with or endorsed by Omarchy or Try Omarchy. Bundled components keep their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The placeholder icon is the pixel pufferfish from the OmakaseBSD website.
