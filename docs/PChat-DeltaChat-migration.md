# PChat — Delta Chat migration baseline

Selected product: upstream Delta Chat iOS + its pinned Rust core, not a new UI-only engine.
Baseline: v2.57.1, commit 889c4b1356244fb4bf9425fa5a1c254dee4b7ae9.
This revision is a reproducible evaluation candidate, not an assertion that it is the newest or most secure release. Its upstream CI uses hosted macos-15 and Xcode 26.1; v2.64.0 uses an upstream xcode-27 runner. Review subsequent security fixes before release.

## Gates
1. Build the unmodified upstream workspace with recursive submodules and locked pods; record commit, core SHA, Xcode, Rust, test results. No replacement of existing PChat service.
2. On real devices, verify authenticated SecureJoin, encrypted text/photo/video/audio/files, replies, reactions, retries, background notification, calls, key recovery. No cleartext fallback. Keep security warnings and key verification.
3. Customize the existing native client, preserving its transport, crypto, message store, media pipeline and call UI. Remove contact discovery, groups, channels, mini-apps and profile switching from normal navigation. Keep necessary onboarding/recovery. Retain the PChat Messages / Daily / Time structure; Daily and Time need their own confidentiality design, not the old cleartext endpoints for private data.
4. Build two variants with separate bundle identifiers, app groups, keychain access groups and extension identifiers. Green and purple identify test installs; both must be able to receive encrypted messages. Custom APNs needs separately configured authorized credentials and a compatible notification relay; do not assume official push works for custom IDs.
5. Preserve source and MPL-2.0 notices, document dependencies and corresponding source availability when distributing.

## Server
Use a private chatmail relay; official deployment documents Debian 12, reachable SMTP/submission/IMAP/HTTPS ports, DNS and TLS. Existing shared Ubuntu host is not automatically a compatible deployment target. Inspect ports, resources, provider SMTP restrictions and DNS before any change. Prefer a separate instance if there is conflict. Provision exactly two accounts, disable automatic creation and verify the private membership/send policy. No production changes without explicit deployment decision.
Original PChat SQLite and media contain plaintext: never claim migration has encrypted old backups or files. Keep them isolated until the owner approves deletion or a verified local migration.

References:
- https://github.com/deltachat/deltachat-ios/tree/v2.57.1
- https://github.com/chatmail/relay/blob/main/doc/source/getting_started.rst
- https://delta.chat/en/help
- https://delta.chat/gdpr
