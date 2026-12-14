<p align="center">
  <img src="macos/OmakaseBSDIcon.svg" width="128" height="128" alt="Try OmakaseBSD icon">
</p>

<h1 align="center">Try OmakaseBSD</h1>

Try OmakaseBSD is a Mac app that runs OmakaseBSD, an opinionated OpenBSD distribution, in a virtual machine on an Apple Silicon Mac. It is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy) by Eduardo Martinez. The launcher, the patched QEMU runtime and the VM storage come from there. The Linux guest and its Mac integrations do not.

Status: early development. There is no release yet. The factory image is a stock OpenBSD 8.0/arm64 install built locally with `scripts/make-openbsd-test-image.sh`.

## What it does

- Runs OpenBSD/arm64 under Apple's Hypervisor framework at native CPU speed.
- Shows the OpenBSD console in a Cocoa window or in full screen.
- Creates a persistent VM from a factory disk image and keeps its disk between launches. A disposable VM and a factory reset are in the launcher.
- Port forwarding (SSH included), bridged networking and USB passthrough (experimental).
- Command works as Super once you grant Accessibility. Mac keyboard layouts are mapped.

The guest has a USB keyboard and tablet, a `bochs-display` framebuffer, and virtio block, network, random and balloon devices. There is no clipboard, audio, camera, shared folder or GPU acceleration: OpenBSD has no drivers for the devices those need.

## Build and run

You need an Apple Silicon Mac with macOS 15 or newer, Xcode, and Homebrew's `meson`, `ninja`, `pkg-config` and `zstd`. Docker is not used.

```sh
make build FACTORY_IMAGE=/path/to/omakasebsd.img.zst   # or a raw .img
make run
```

`FACTORY_IMAGE` can also be set in `local.mk`. Without it, `make` uses the newest `.build/factory/*.img.zst`. The image contract is in [docs/factory-image.md](docs/factory-image.md). `make help` lists the other targets.

## Docs

- [Architecture](docs/architecture.md): the app, QEMU, the firmware and the factory image.
- [Factory image](docs/factory-image.md): what a factory disk must look like.
- [Contributing](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md).

## Credits and license

[MIT](LICENSE). Try OmakaseBSD is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy), created by [Eduardo Martinez](https://x.com/martiano) and the Try Omarchy contributors under the MIT license. Their copyright notice is kept in [LICENSE](LICENSE). Try OmakaseBSD is not affiliated with or endorsed by Omarchy or Try Omarchy. Bundled components keep their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The placeholder icon is the pixel pufferfish from the OmakaseBSD website.
