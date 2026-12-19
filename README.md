# Mintzo

Native iOS XMPP client (SwiftUI) with a modern UI inspired by [Monal](https://github.com/monal-im/), built on open XMPP standards.

- **Bundle ID:** `com.denibol.mintzo`
- **UI languages:** English · Spanish
- **License:** AGPL-3.0 (see `LICENSE`)

## Status

| Milestone | State |
|---|---|
| CI pipeline → unsigned IPA | Done (first build: 1m52s on `xcode-27`) |
| Domain core + database (Linux tests) | Done |
| UI shell with demo data, es/en localization | Done (installed and checked on a device) |
| XMPP connection (sign-in, roster, presence, reconnection, TLS 1.3 through OpenSSL) | Done (checked against a real server) |
| 1:1 chats (history, receipts, read markers, typing, carbons, contacts, local notifications) | In progress (written; awaiting a CI build and a device check) |
| OMEMO for 1:1 chats and groups (on by default, trust and QR verification) | In progress (written; awaiting a CI build and a device check) |
| Groups, reactions, files, profile pictures | In progress (compiled; awaiting a device check) |
| Status, vCard profile, account management, group administration, mute durations | In progress (written; awaiting a CI build and a device check) |
| Voice and video calls (Jingle + WebRTC + CallKit, call log) | In progress (compiled; awaiting a device check) |
| Push notifications | Written (XEP-0357 registration, Settings switch); needs a TestFlight build with the push entitlement to be checked on a device |

## Planned features

| Feature | Standard |
|---|---|
| 1:1 chats | RFC 6120/6121, XEP-0085, 0184, 0333, 0280, 0313, 0237, 0191, 0245, 0308, 0424, 0461 |
| Group chats | XEP-0045, 0048/0402, 0249, 0421, 0425 |
| Profiles and avatars | XEP-0084, 0163, 0292, 0054 (vCard), own status and presence of contacts, 0202 (local time, shared only if enabled) |
| Accounts | XEP-0077 (create an account, change password, delete account), 0313 archive preferences |
| Group administration | XEP-0045: room settings, owners / admins / members / bans, remove people, delete a group |
| Message reactions | XEP-0444 |
| Search and links | Full-text search across chats (local), tappable web links, drafts, location sharing (`geo:` URI) |
| Encryption | OMEMO (XEP-0384 0.3, interoperable with Conversations/Monal/Dino/Gajim), on by default in new conversations whenever the contact supports it; groups are encrypted when they are members-only and non-anonymous |
| File transfer | XEP-0363 (HTTP Upload) + 0066; `aesgcm://` in OMEMO chats; Jingle File Transfer (XEP-0234/0260/0261) |
| Voice and video calls | Jingle (XEP-0166/0167/0176/0320) + JMI (0353) + TURN via XEP-0215 |
| Push notifications | XEP-0357 with an app server ([fpush](https://github.com/monal-im/fpush)) and APNs; needs a build signed with a paid developer account, see [`docs/PUSH.md`](docs/PUSH.md) |
| Tips | Optional consumable in-app purchases (a coffee and a star, repeatable); the app stays free and shows the user their own badge, see [`docs/DONATIONS.md`](docs/DONATIONS.md) |

The goal is feature parity with [Conversations](https://conversations.im/); see the parity table in
[`docs/XEPS.md`](docs/XEPS.md).

## Layout

```
project.yml            # XcodeGen → Mintzo.xcodeproj (generated, not committed)
Mintzo/                # SwiftUI app
Packages/
  MintzoCore/          # Domain + SQLite (GRDB). Pure Swift: tested on Linux
  MintzoTLS/           # OpenSSL TLS 1.2/1.3 client engine. Tested on Linux
  MintzoXMPP/          # Martin + MartinOMEMO + custom modules
  MintzoCalls/         # Jingle ↔ WebRTC, CallKit
.github/workflows/     # On-demand CI (workflow_dispatch); release-testflight.yml needs a paid account
docs/                  # Architecture, XEPs, push plan, sideloading, releasing and licensing, CI budget
release/               # Export options and entitlements for the TestFlight workflow
scripts/               # Local utilities
```

## Developing without a Mac

There is no local Xcode. The workflow is:

1. **MintzoCore** and **MintzoTLS** are built and tested on Linux with Docker (free):
   ```sh
   ./scripts/test-core.sh
   ./scripts/test-tls.sh
   ```
2. Everything else (SwiftUI, Martin, WebRTC) only builds on macOS, so it is built on GitHub Actions (limited macOS minutes; see [`docs/CI-BUDGET.md`](docs/CI-BUDGET.md)).
3. The resulting unsigned IPA is installed on the iPhone with iLoader + SideStore ([`docs/SIDELOADING.md`](docs/SIDELOADING.md)).

## Limitations of a free Apple account

Push notifications (APNs), App Groups, notification extensions and PushKit need a paid Apple developer account. A build signed with a free Apple ID (the SideStore flow) therefore gets incoming notifications and calls only while the app is active or just moved to the background; the app detects this and says so in Settings → Notifications. Builds signed with a paid account (TestFlight, [`docs/RELEASING.md`](docs/RELEASING.md)) register for push; see [`docs/PUSH.md`](docs/PUSH.md).
