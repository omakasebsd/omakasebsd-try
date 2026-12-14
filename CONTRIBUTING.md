# Contributing

Try OmakaseBSD runs OpenBSD/arm64 on an Apple Silicon Mac. It is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy). [AGENTS.md](AGENTS.md) covers the workflow and rules.

## Pull requests

- **One concern per PR.** A fix and a cleanup are two PRs.
- **Commit subjects are one imperative sentence** without a prefix.
- **Say what you tested,** and what you couldn't.
- **Update [docs/](docs/README.md)** when the design changes.

## Writing

- No code comments, unless they say something the code can't, such as why a workaround exists and its upstream link.
- Keep docs, commits and PRs short and plain. Say what something does, not how good it is.
- Write Markdown in full lines, with no hard wrapping.
- Docs explain intent and behaviour. Implementation lives in the code.

## Build from source

You need an Apple Silicon Mac with macOS 15 or newer, Xcode, Python 3 and Homebrew's `meson`, `ninja`, `pkg-config` and `zstd`. The firmware build also needs `llvm@22`, `lld@22` and `acpica`. Plan for about 15 GB of free space.

```sh
make build FACTORY_IMAGE=/path/to/disk.img.zst   # first build
make run                                         # rebuild what changed, then launch
make help                                        # every target
```

- **Builds are incremental and pinned.** Update a pinned input together with its validation.
- **`make clean` removes build output.** `make clean-all` also deletes your VMs.

## Tests

`make test` runs the Swift unit tests and the contract tests of the scripts and patches. It runs no VM. CI runs it and builds the runtime.

By contributing, you agree to license your contribution under the [MIT License](LICENSE).
