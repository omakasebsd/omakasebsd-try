# Native macOS app

This directory holds the Mac side of Try OmakaseBSD:

- the Swift/AppKit launcher (`Sources/OmarchyVMHelper`, built as `omakasebsd-vm-helper`);
- the pinned, patched QEMU runtime (`build-qemu-gpu-runtime.sh`, `patches/`), with HVF and Cocoa and without OpenGL, audio or 9p;
- the edk2 firmware with a bochs-display framebuffer (`build-uefi-firmware.sh`);
- the VM launcher (`run-qemu-gpu.sh`), bridged networking (`network-helper/`), and app assembly and signing (`build-app.sh`).

Use the root Makefile:

```sh
make runtime   # macos/.build/qemu-gpu-runtime
make firmware  # macos/.build/firmware: edk2-aarch64-code.fd and its license
make app       # dist/app.noindex/Try OmakaseBSD.app
make run
make test
```

The runtime is a checksum-pinned closure built for macOS 15.0. It resolves no libraries from the host's Homebrew prefix. `OMAKASEBSD_RUNTIME_BUILD_JOBS=2 make runtime` limits the build's parallelism.

## Signing

Development builds are **Try OmakaseBSD Dev**, bundle ID `org.omakasebsd.try.development`, signed ad hoc by default. macOS then forgets the Accessibility grant at every rebuild. `make run DEVELOPMENT_SIGN_IDENTITY=auto` signs with your Apple Development certificate instead, so the grant stays.

Production builds (`build-app.sh --configuration production`) use bundle ID `org.omakasebsd.try` and need `--sign-identity` and `--factory-download-url`. `--notarize-profile` names your own notarytool keychain profile. No signing identity or profile is configured in this repository.

## The VM

Normal launches keep one VM under `~/Library/Application Support/Try OmakaseBSD/VM/v1` ([VM storage](../docs/architecture.md#vm-storage)). `make run-ephemeral` starts a disposable VM from the factory. `make reset` replaces the VM with a fresh copy of the factory.

The launcher passes the VM's settings to `run-qemu-gpu.sh` as `OMAKASEBSD_VM_*` environment values: `CPUS`, `MEMORY_MIB`, `DISK_GIB`, `PORT_FORWARDS` (for example `tcp:2270:22`), `IMMERSIVE`, `USB_HOST`, `STATE_ROOT` and the network mode. These are read from the environment only, and `make run` forwards them:

- `OMAKASEBSD_VM_DISPLAY_MAX_PIXELS`: the guest display's pixel budget, 2304000 (1920x1200) by default. A larger area is divided by whole factors to fit; 4953600 runs a 3440x1440 display 1:1, sharp but slow.
- `OMAKASEBSD_VM_HOST_CURSOR=1`: keep the Mac's pointer over the VM. By default it is hidden while the pointer is in the VM's view, because the guest draws its own; this shows where a click lands.
- `OMAKASEBSD_VM_POINTER`: `tablet` (absolute, default) or `mouse` (relative; click in the window to capture the pointer).
- `OMAKASEBSD_VM_NIC`: `e1000e` (default) or `virtio`.
- `OMAKASEBSD_VM_DEBUG_QMP`: an absolute path for a second QMP socket, for screendumps and tests.

`OMAKASEBSD_VM_DRY_RUN=1` prints the QEMU command line instead of starting it.

`OMAKASEBSD_TEST_FIRST_RUN_ANSWERS`, for testing a built app without clicking: the path of a JSON file with the first-run answers (`user`, `name`, `password`, `hostname`, `layout`, `variant`, `timezone`). The app reads and deletes it, checks the answers as the form does, and launches at once; a new VM gets them on its seed disk.

The [NAT socket-close fix](../docs/nat-socket-close.md) closes TCP sockets on a thread pool, so a slow host close doesn't block the VM's main loop.
