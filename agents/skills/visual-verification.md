# Visual verification

Read this before finishing a change with a visual effect: the launcher, the VM window or full screen.

- **Check the real app.** Tests are not enough.
- **Capture before and after** with `screencapture -x <file>.png`, with the Try OmakaseBSD window in front, or the guest's screen with QMP's `screendump`.
- **Without a person present,** use `make run-ephemeral`. Never take over a Mac someone is using.
- **Never commit captures.** Remove secrets and personal information before sharing them.
