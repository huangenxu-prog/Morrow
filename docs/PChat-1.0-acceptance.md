# PChat 1.0 release acceptance

Scope: fixed two identities, three tabs, Exyte Chat 3.3.7, existing private service. No new accounts, contacts, groups or calling. Online Giphy search/stickers remain unconfigured. Local GIF rendering and preservation through photo selection still require device validation.

## Automated gates

- Server Go tests and smoke tests, including existing history and new reply/profile/receipt/audio backup and restore.
- Outbox journal recovery regression; iOS simulator compilation.
- Icon generation, original app identifier and launch screen checks.
- No IPA packaging from the development branch.

## Installation prerequisites (not yet verified)

- Confirm the bundle ID of the installed 0.8 app before selecting a signing profile. Keep it unchanged for in-place upgrade.
- For offline push, use an explicit App ID, a device-installable unexpired profile with matching APNs entitlement, and the matching signing identity. Confirm both devices are covered.
- Read-only local Mac profile preflight: MORROW_PROFILE=/path/to/profile.mobileprovision bash ios/build-signed-ipa.sh --check-only
- Server APNs key, team, key ID, topic and environment must match the signed app; do not commit credentials.
- Verify database and media snapshot before deploying the new server. Do not replace tokens or touch other services. Do not restore a snapshot over live data.

## Two-device acceptance (all require actual devices)

1. Upgrade installed app, preserve device credentials and existing server history. Check full screen, safe areas and icon.
2. Enter sole chat directly; three tabs only. Edit each nickname/avatar and verify sync on the other device.
3. Send text/emoji, multiple photos, local GIF, video and voice in both directions. Verify GIF animation, fullscreen viewer, audio playback, thumbnail quality.
4. Open keyboard, type multiple messages, drag to dismiss, switch tabs, return; confirm composer and tab bar are usable.
5. Turn off network, send text/media, terminate app after local save, relaunch and reconnect. Verify one copy per message ID and correct order. Media not yet exported and journaled is not guaranteed recoverable.
6. Receive messages with the app foreground, background, locked, and relaunched. Verify that background downloads do not mark messages read; verify replies and real read receipts.
7. Check Settings > Message Notifications on both devices. Send from A while B is locked, and reverse roles. Tap notification and verify sole conversation opens. Confirm no message body appears in the notification.
8. Clear local history on A; confirm B and server retain messages. Send a new message, then explicitly restore. Verify references to cleared history do not automatically expose original content.
9. Publish daily posts with media, like and comment in both directions. Confirm cities only light under the existing consent and same-city rules.
10. Record device/OS, source SHA, exact result, any failed steps. Fix real failures only. CI is not device acceptance.

## Remaining limitations

No real APNs key/profile or physical device tests have been verified in this development branch. Push is best-effort and not guaranteed delivery. Voice and video codec playback, local GIF, exact visual appearance, and keyboard behavior need device tests. This is authenticated HTTPS/WebSocket, not end-to-end encryption. No production deployment or new IPA is authorized in this checklist.
