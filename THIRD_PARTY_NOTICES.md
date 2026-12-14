# Third-party notices

Try OmakaseBSD builds and redistributes third-party components under their own licenses. The repository's MIT license applies only to this project's original code.

- **Try Omarchy**: MIT, Copyright (c) 2026 Try Omarchy contributors, created by Eduardo Martinez, [github.com/omacom/try-omarchy](https://github.com/omacom/try-omarchy). Try OmakaseBSD is a fork of it: the Swift launcher, the QEMU runtime build and most of its patches, the launch script and the VM storage are Try Omarchy's work, changed for an OpenBSD guest. The license and its copyright notice are kept in [LICENSE](LICENSE).
- **OmacVM**: MIT, Copyright (c) 2026 Gilles Goetsch, [github.com/gillesgoetsch/OmacVM](https://github.com/gillesgoetsch/OmacVM). The QEMU patch `qemu-darwin-main-loop-qos` is adapted from OmacVM's and says so in its header. The App Nap patch follows OmacVM's approach.
- **OpenBSD**: the factory disk is an OpenBSD install. Each part keeps its own license, mostly ISC and BSD.
- **QEMU**: GPL-2.0 and other component licenses. Whoever distributes a build must provide the corresponding source and the notices the exact bundled build requires.
- **edk2 UEFI firmware**: BSD-2-Clause-Patent, bundled beside the firmware as `Contents/Resources/firmware/edk2-licenses.txt`. It is built from a pinned edk2 release with a small patch that adds QEMU's video driver (`macos/patches/edk2-armvirt-qemu-video.patch`).
- **libslirp, GLib, Pixman, libusb, zstd and other QEMU dependencies**: keep their own upstream licenses.

See `macos/build-qemu-gpu-runtime.sh` and `macos/build-uefi-firmware.sh` for the exact source identities and checksums.
