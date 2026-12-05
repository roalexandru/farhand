# Contributing to Farhand

Thanks for your interest. Bug reports, fixes and new clients are all welcome.

## Before you start

- For anything larger than a small fix, open an issue first so we can agree on the approach.
- Security problems go through [SECURITY.md](SECURITY.md), not public issues.

## Ground rules

- **Licensing.** By contributing you agree your work is released under the [Apache License 2.0](LICENSE), as described in its section 5. Never copy code from GPL or AGPL projects (for example RustDesk or Sunshine). New dependencies must be permissively licensed and pinned to an exact version.
- **No secrets.** Signing certificates, keys, tokens and `.dev.vars` never go in the repo.
- **Zero warnings.** Both apps must build without warnings.
- **Tests pass.** Run `scripts/test-all.sh` before opening a pull request.
- **Protocol changes** start in `protocol/proto`. Run `scripts/codegen.sh` afterwards and commit the generated code. Update `protocol/README.md` and the test vectors so other clients can follow.
- **Telemetry.** Add fields only by appending to `protocol/telemetry/events.json`, and only data that fits the rules in [`docs/telemetry.md`](docs/telemetry.md).

## Development setup

```bash
brew install node xcodegen protobuf swift-protobuf gitleaks
scripts/test-all.sh
```

You need Xcode 27 with the iOS platform. Useful narrower commands:

```bash
cd worker && npx vitest run                                # Worker
swift test --package-path apple/Packages/FarhandCore       # or FarhandClient / FarhandHost
cd protocol/tools && npm run verify                        # protocol vectors
```

`apple/Farhand.xcodeproj` is generated: run `cd apple && xcodegen generate`, and don't commit it. Debug builds keep their data in `~/Library/Application Support/Farhand-Debug`, separate from an installed release.

The end-to-end suite (`scripts/e2e-vm.sh`) drives the real Mac app inside a local macOS virtual machine. It is optional and needs a VM you set up yourself; point `FARHAND_VM_DIR` at it. See [`docs/verification.md`](docs/verification.md).

## Pull requests

- Keep each pull request to one change, with a description of what changed and how you tested it.
- Include screenshots for UI changes, in light and dark mode.
- Write commit messages that say what the change does for the user, in the imperative.

## For maintainers: reviewing a pull request

`scripts/test-all.sh` runs the code it tests: npm scripts, test files, Swift packages, build settings and the scripts themselves. On a contributor's branch that is the contributor's code, running as you.

- **Read the diff before running anything**, above all changes under `scripts/`, `apple/project.yml`, `package.json`, the lockfiles, `Package.swift`, `Package.resolved`, test configuration and `.gitleaks.toml`.
- **Never run a pull request's code under the account that can release.** That account reaches the signing certificate, the update-signing key and the Cloudflare login. Use the test VM, a separate macOS user or a machine with none of them.
- Releases are cut only from `main` as pushed. `release-mac.sh` and `release-ios.sh` refuse anything else.
