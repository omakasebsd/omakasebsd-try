# Factory image

The factory image is the disk every new VM starts from. The app copies it once into the storage folder and gives each VM an APFS clone of that copy, so a new VM or a reset costs no space.

## The disk

- A raw disk image, not qcow2, a whole number of 512-byte sectors.
- A GPT partition table with an EFI system partition. The firmware is edk2 for QEMU's `virt` machine, so the ESP must hold a removable-media loader at `\EFI\BOOT\BOOTAA64.EFI`. OpenBSD's installer puts its own there.
- The OpenBSD console on the framebuffer: `set tty fb0` in `/etc/boot.conf`. The VM's serial port goes to `console.log` in the storage folder, not to the window.
- The display's preferred mode (EDID) is the fitted size of the main Mac display, 1920x1200 pixels at most by default ([architecture](architecture.md#the-virtual-hardware)). The size is fixed for the VM's run.
- Drivers the guest uses: `vioblk` for the disk, `em` for the network (DHCP), or `vio` with `OMAKASEBSD_VM_NIC=virtio`, `viornd`, `viomb`, and `xhci` with `ukbd` and `ums` for the keyboard and the tablet or mouse. Stock OpenBSD drives the display only as the firmware's framebuffer (`simplefb`); a desktop needs a kernel with a driver for `bochs-display`.
- Any size. The VM's disk is a sparse file of the image's size, made larger by the launcher's disk setting (64 GiB by default, `OMAKASEBSD_VM_DISK_GIB`). Nothing in the launcher touches the partitions; the guest grows its own.

## The OmakaseBSD image

The image the app is made for is built in the [OmakaseBSD repository](https://github.com/omakasebsd/omakasebsd), branch `try-arm64`, by `build/try-image.sh` in an OpenBSD/arm64 VM; its `try/README.md` says what is in it. It is OpenBSD 8.0/arm64 with the OmakaseBSD desktop (Omarchy on Hyprland), a kernel that adds `bochsdrm(4)` for the display, and a 16 GiB disk: an EFI system partition, 2 GiB of swap and `/`. The user `omakase` logs in on the console without a prompt and the desktop comes up locked; the password is `omakase`.

On the first boot on a larger disk, `/sbin/mount_growfs` in the image moves the end of the OpenBSD partition to the end of the disk, grows `/` and restarts the guest once. The restart is a guest reset; QEMU keeps running and the app does not see it. With the image of 15 December 2026 (compressed sha256 `ec964c93…afbc`) this step panics the kernel: after `growfs`, `fsck_ffs` reloads the mounted root and the kernel faults in `ffs_reload_vnode` ("attempt to access user address 0x200 from EL1"). It happened on 32 and 64 GiB disks. Typing `boot reboot` at the `ddb>` prompt goes on to a working desktop with `/` grown. The fix belongs in the image (no `fsck_ffs` on the mounted root before the restart). Only a VM whose disk setting is 16 GiB, the image's size, skips the step.

`scripts/make-openbsd-test-image.sh` builds a plain test disk from the stock OpenBSD 8.0/arm64 installer: 8 GiB, console only, user `omakase`, sshd on. It has a network configuration for `vio0` only, so use it with `OMAKASEBSD_VM_NIC=virtio`.

## What the app carries

`make factory` (part of `make build`) stages the image into `dist/guest/`, and `build-app.sh` copies that folder into the app as `Contents/Resources/guest/`:

- `NAME.img.zst`: the disk, compressed with zstd. A raw `NAME.img` is compressed at level 10; an `.img.zst` is used as it is.
- `factory.json`:

  ```json
  {
    "format": 1,
    "kind": "omakasebsd-factory",
    "boot": "uefi",
    "platform": "aarch64",
    "source": "/path/NAME.img:8589934592:1765756800000000000",
    "disk": {"path": "NAME.img", "bytes": 8589934592, "data_bytes": 4462665728, "sha256": "…"},
    "compressed": {"path": "NAME.img.zst", "bytes": 404636439, "sha256": "…"}
  }
  ```

  `source` (path, size and modification time of the staged file) lets `make` skip staging an unchanged image. `disk.sha256` is the identity of the factory: the storage folder keeps one decompressed copy per identity. `compressed.sha256` is checked before anything is decompressed. `disk.data_bytes` is the size of the disk's 4 KiB blocks that are not all zeros, the space the sparse decompressed disk takes; the launcher checks for that much free space plus 1 GiB, or half the disk when the field is missing.
- `SHA256SUMS` for the two files above.

The launcher refuses a `factory.json` of another kind, format or boot.

## Production downloads

A release app does not carry the image. `build-app.sh --production --factory-download-url URL` runs `scripts/split-factory-image.py`, which cuts `NAME.img.zst` into parts of 1 GiB (`NAME.img.zst.001`, `.002`, …) for upload to URL, and writes `Contents/Resources/guest/download.json` in place of the image:

```json
{
  "format": 1,
  "kind": "omakasebsd-try-factory-download",
  "identity": "<disk.sha256>",
  "image": {"bytes": 404636439, "sha256": "<compressed.sha256>"},
  "parts": [{"url": "URL/NAME.img.zst.001", "bytes": 1073741824, "sha256": "…"}]
}
```

The app downloads the parts into `~/Library/Caches`, checks each part and the whole image, and then continues as with a bundled image. No release or download URL exists yet: a release build cannot get an image today.

## A local image in a dev build

Point `make` at a raw or compressed image:

```sh
make build run FACTORY_IMAGE=/path/to/omakasebsd.img.zst
```

To keep the choice, put `FACTORY_IMAGE := /path/to/omakasebsd.img.zst` in `local.mk` (ignored by git). Without either, `make` takes the newest `.build/factory/*.img.zst`, where `make-openbsd-test-image.sh` writes.

A new image does not replace an existing VM. Reset the VM in the launcher, or run `make reset`, to start from it.
