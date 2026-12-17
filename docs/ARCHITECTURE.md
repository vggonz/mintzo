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

## Concurrency

- MintzaCore: Swift 6 language mode.
- App and MintzaXMPP: Swift 5 language mode with "targeted" strict concurrency (Martin is not Sendable-clean).

## Security

- Passwords and key material live in the Keychain.
- Database file protection: `completeUntilFirstUserAuthentication`.
- No special entitlements (compatible with a free account).
