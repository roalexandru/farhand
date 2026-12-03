# Security policy

Farhand gives remote control of a computer, so security reports get priority.

## Reporting a vulnerability

Please **don't open a public issue**. Report it privately through GitHub: go to the repository's **Security** tab and choose **Report a vulnerability**.

Include what you found, the steps to reproduce it, the version (Farhand ▸ About, or the commit) and the impact you expect. You'll get an acknowledgement within a few days, and we'll keep you updated until a fix ships. We're happy to credit you in the release notes.

## Supported versions

Only the latest release of the Mac app, the iOS app and the production Worker receive fixes. The Mac app updates itself through Sparkle.

## Scope

In scope: the Mac and iOS apps, the Worker (`/api/v1`, signaling, pairing), the protocol in `protocol/`, the release and update pipeline.

Especially interesting:
- pairing without the 6-digit code, or with a forged QR invite;
- a server, relay or network attacker reading or changing a session, or injecting input;
- a revoked device still connecting;
- the unlock flow leaking or keeping a password;
- tampering with the update feed or downloads.

Out of scope: attacks that need an already unlocked, already paired device; denial of service by volume; reports from automated scanners without a working proof.

The design and earlier findings are in [`docs/security-review.md`](docs/security-review.md) and [`protocol/README.md`](protocol/README.md).
