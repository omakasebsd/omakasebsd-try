# Releasing

A release is one git tag, `omakasebsd-vX.Y.Z`, and one GitHub release with the app and its image. The app downloads the image from that release, by tag and file name, so a published release's files are never renamed or replaced. A person decides to release; see [AGENTS.md](../AGENTS.md).

## 1. The packages and the image

Both are made in the [OmakaseBSD repository](https://github.com/omakasebsd/omakasebsd), in an OpenBSD/arm64 VM.

1. Build the ports whose version changed and publish the arm64 packages (`scripts/ports.sh`, `scripts/pkg-publish.sh`). Do this before the release, so that VMs people already have can update too.
2. Build the image with `build/try-image.sh`, as its `try/README.md` says, and copy `omakasebsd-try80.img.zst` to the Mac.
3. Start a new VM from it with `make build run-ephemeral FACTORY_IMAGE=/path/to/omakasebsd-try80.img.zst`. Check the first-run form, the desktop and `omakase-update`.

## 2. The version

1. Describe the release in [CHANGELOG.md](../CHANGELOG.md), under App and Image.
2. Set `CFBundleShortVersionString` in `macos/Info.plist`.
3. Run `make test`, commit, and push to `main`.

## 3. The tag

Tag with [git-bolt](https://github.com/servil-software-factory/git-bolt) instead of `git tag`:

```sh
git bolt tag omakasebsd-vX.Y.Z --unsigned
git bolt verify tag omakasebsd-vX.Y.Z --allow-unsigned
make version-preflight
```

It makes an annotated tag whose message carries BLAKE3 digests of the files (`Bolt-Tree`) and of the whole history (`Bolt-Commit`), so the release does not rest on SHA-1 alone. Anyone with git-bolt can check them with the same `verify tag` command.

Do not pass `--digest-name`. It puts the digest in the tag's name, and the version script accepts only `omakasebsd-vX.Y.Z`.

`git-bolt` is installed with `cargo install git-bolt --locked`. The npm package of that name is something else.

Do not push the tag yet. The app takes its version from it, so it has to exist before the build.

## 4. The app

```sh
make factory runtime firmware FACTORY_IMAGE=/path/to/omakasebsd-try80.img.zst
macos/build-app.sh --configuration production --dmg --sign-identity - \
  --factory-download-url https://github.com/omakasebsd/omakasebsd-try/releases/download/omakasebsd-vX.Y.Z/
```

`--sign-identity -` makes an ad-hoc signature, as long as there is no Apple Developer ID. The results are `dist/TryOmakaseBSD.dmg` and the image's parts in `dist/factory/`.

## 5. Publish

Start from the previous release's notes. Update what is new, the size of the download and the SHA-256 digests of the parts and of the whole image.

```sh
git push origin omakasebsd-vX.Y.Z
gh release create omakasebsd-vX.Y.Z -R omakasebsd/omakasebsd-try --verify-tag \
  --title "Try OmakaseBSD X.Y.Z" --notes-file NOTES.md \
  dist/TryOmakaseBSD.dmg dist/factory/omakasebsd-try80.img.zst.*
```

Then download the DMG from the release page, open the app with a separate storage folder and let it fetch the image.
