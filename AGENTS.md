# Agent instructions

How to work on Try OmakaseBSD. It's written for coding agents, and it works for people too.

Try OmakaseBSD runs an OpenBSD/arm64 guest in a virtual machine on an Apple Silicon Mac. It is a fork of [Try Omarchy](https://github.com/omacom/try-omarchy); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Before you start

- Read [docs/architecture.md](docs/architecture.md) and, for the disk, [docs/factory-image.md](docs/factory-image.md).
- Read [agents/skills/visual-verification.md](agents/skills/visual-verification.md) before finishing a visual change.

## Rules

- **The guest has no agent.** Everything the app does reaches the guest through emulated devices. Don't add host-to-guest channels the guest has no driver for.
- **Leave the person's setup alone.** Never reset, delete or launch over their VM. Test with `make run-ephemeral` or a separate storage folder.
- **Some steps belong to a person:** granting macOS permissions, signing and notarization, releases, and anything that asks for a password. Don't work around them.
- **No secrets or personal data** in code, logs, captures or commits.
- **Use `make`.** `make help` lists the targets.

## Workflow

1. Branch from an up-to-date `main`, one concern per branch. No merge commits; rebase.
2. Change the code, its tests and its docs together.
3. Commit subjects are one imperative sentence without a prefix. The body says what changed and why.
4. `make test` passes. A change to the app, the runtime or the launch script is also checked by running the app.

## Writing

- **No code comments,** unless they say something the code can't, such as why a workaround exists and its upstream link.
- **Keep docs and commits short and plain.** One idea per sentence.
- **Write Markdown in full lines,** with no hard wrapping.
- **Docs describe intent and behaviour,** not implementation.
