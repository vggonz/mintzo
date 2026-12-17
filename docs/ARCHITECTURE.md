# Architecture

## Layers

```
SwiftUI (Mintza/)  ──observes──▶  MintzaCore (GRDB)  ◀──writes──  MintzaXMPP (AccountSession actor)
                                                                      │
                                                                      ▼
                                                           Martin / MartinOMEMO / custom modules
MintzaCalls  = MintzaXMPP + WebRTC (Jingle ↔ RTCPeerConnection) + CallKit
```

- **MintzaCore** depends on no Apple-only API (just GRDB/SQLite) so it can be built and tested on Linux with Docker.
- **MintzaXMPP** hides Martin behind an actor facade; towards the domain it only emits events (`AsyncStream`) and writes to `ChatStore`.
- The UI never talks to Martin: it reads from the database with `ValueObservation` (`conversationListStream`, `messageRowsStream`).

## Persistence (MintzaCore)

SQLite via GRDB. Migration `v1_initial`: `account`, `conversation`, `message` (partial unique index on `conversationId + serverId`), `attachment`, `reaction`, and the FTS5 table `message_ft` synchronized with `message`.

- **Dedupe:** by `serverId` (stanza-id) and, for own messages, by the outbox `stanzaId`.
- **Outbox:** `queueOutgoing` → `pendingOutgoing` → `updateStatus` (forward-only transitions: `pending → sent → delivered → displayed`; `failed` only from `pending`/`sent`).
- **Reactions (XEP-0444):** every stanza carries the sender's full current set (replace; empty = retract). Older updates are ignored by timestamp. Target: the message `id` in 1:1 chats and the stanza-id in MUC.
- The database location is abstracted so it can be moved to an App Group once a paid account is available.

## UI shell (Mintza/)

- `App/` — `MintzaApp` (bootstrap), `AppModel` (root `@Observable` state: store, account, conversation list, send/react actions) and `RootView` (`TabView`: Chats · Calls · Contacts · Settings).
- `DesignSystem/` — `Theme` (bubble shapes, palette, time labels) and reusable views: `AvatarView`, `MessageBubbleView`, `ReactionChipsView`, `ComposerView`, `AttachmentPreviewView`, indicators.
- `Features/` — one folder per tab plus `Chat/` (timeline, composer, options menu). Settings → About → Diagnostics runs the native dependency self-checks (database, Martin, OMEMO, WebRTC).
- View logic that does not need Apple frameworks lives in MintzaCore so it is unit-tested on Linux: `MessageTimeline` (day separators and bubble clustering), `AvatarStyle` (deterministic initials/color) and `DemoSeeder` (sample data).
- Until the XMPP session exists, `AppModel` runs on an in-memory database seeded by `DemoSeeder`, and sent messages are acknowledged by a simulated delivery (`isDemo`). The session replaces both without touching the views.
- User-facing strings are localized (English and Spanish) with string catalogs: `Resources/Localizable.xcstrings` and `Resources/InfoPlist.xcstrings`.
- `scripts/make-icon.py` regenerates the placeholder app icon.

## Concurrency

- MintzaCore: Swift 6 language mode.
- App and MintzaXMPP: Swift 5 language mode with "targeted" strict concurrency (Martin is not Sendable-clean).

## Security

- Passwords and key material live in the Keychain.
- Database file protection: `completeUntilFirstUserAuthentication`.
- No special entitlements (compatible with a free account).
