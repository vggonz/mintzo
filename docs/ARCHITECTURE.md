# Architecture

## Layers

```
SwiftUI (Mintza/)  ──observes──▶  MintzaCore (GRDB)  ◀──writes──  MintzaXMPP (XMPPAccountSession)
                                                                      │
                                                                      ▼
                                                           Martin / MartinOMEMO / custom modules
MintzaCalls  = MintzaXMPP + WebRTC (Jingle ↔ RTCPeerConnection) + CallKit
MintzaTLS    = OpenSSL TLS client engine used by MintzaXMPP's network processor
```

- **MintzaCore** depends on no Apple-only API (just GRDB/SQLite) so it can be built and tested on Linux with Docker.
- **MintzaTLS** wraps OpenSSL (system library on Linux, binary framework on Apple platforms) and is also tested on Linux.
- **MintzaXMPP** hides Martin behind `XMPPAccountSession`, one main-actor `@Observable` object per account. It publishes the connection status, server capabilities and presence for the UI and writes roster changes to `ChatStore`.
- The UI never talks to Martin: it reads from the database with `ValueObservation` (`conversationListStream`, `messageRowsStream`, `contactsStream`) and from the observable session.

## Persistence (MintzaCore)

SQLite via GRDB. Migration `v1_initial`: `account`, `conversation`, `message` (partial unique index on `conversationId + serverId`), `attachment`, `reaction`, and the FTS5 table `message_ft` synchronized with `message`. Migration `v2_contacts`: the roster (`contact`, keyed by account + JID, cascades with the account).

- **Dedupe:** by `serverId` (stanza-id) and, for own messages, by the outbox `stanzaId`.
- **Outbox:** `queueOutgoing` → `pendingOutgoing` → `updateStatus` (forward-only transitions: `pending → sent → delivered → displayed`; `failed` only from `pending`/`sent`).
- **Reactions (XEP-0444):** every stanza carries the sender's full current set (replace; empty = retract). Older updates are ignored by timestamp. Target: the message `id` in 1:1 chats and the stanza-id in MUC.
- The database location is abstracted so it can be moved to an App Group once a paid account is available.

## Connection (MintzaXMPP)

`XMPPAccountSession` owns one Martin `XMPPClient` and keeps it alive. A session is single-use: after `stop()` create a new one.

- **Modules:** SASL (SCRAM) + resource binding, Stream Management (XEP-0198, resumption), Client State Indication (0352), Disco (0030) + Caps (0115), Roster (RFC 6121, stored in `contact` through `GRDBRosterStore`), Presence, Ping (0199) and Software Version (0092). The resource is assigned by the server.
- **State:** Martin's `XMPPClient.State` is mapped to `ConnectionStatus` (offline · connecting · connected · waitingToRetry · failed) with typed `ConnectionFailure`s (authentication, server not found, timeout, certificate, …). The mapping, the backoff (`ReconnectPolicy`: exponential with jitter, no retry on permanent failures) and the sign-in address parsing live in MintzaCore and are unit-tested on Linux.
- **Reconnection:** exponential backoff; `NWPathMonitor` retries immediately when the network comes back and, when connected, pings the server (6 s timeout) to detect a dead socket after a network change. Stream resumption (XEP-0198) is used whenever the server allows it.
- **Capabilities:** the "Server features" screen combines disco#info of the server and the account with the stream features (stream management and CSI are advertised there, not in disco).
- **Lifecycle (no push yet):** when the app goes to the background it sends CSI "inactive", keeps the socket for about 20 s (`BackgroundGrace`, a UIKit background task) and then drops only the TCP connection (`suspend`), which keeps the stream resumable. On return it reconnects and sends CSI "active". Real background delivery needs push (XEP-0357 + APNs), which needs a paid Apple account.
- **Server address selection:** Martin connects only to the first SRV record it is given (Direct TLS `_xmpps-client` records sort first) and never falls back, so one closed port made every login fail at once with a generic "timeout". `EndpointSelector` is a custom `DNSSrvResolver` that serves one address per attempt: STARTTLS (`_xmpp-client`) records first, then Direct TLS, then `domain:5222` and `domain:5223` (Direct TLS) for servers that publish no SRV records. When an attempt fails at the socket/TLS level before any XMPP session exists, the session moves to the next address immediately (no backoff); the address that works is remembered. The ordering and failure classification (`EndpointPlanner`, `ConnectionFailure.isTransportFailure`) live in MintzaCore and are unit-tested on Linux.
- **TLS (OpenSSL, TLS 1.3):** Martin's default `SocketConnector` runs TLS through CFStream/SecureTransport, which does not implement TLS 1.3. Against a server that accepts only TLS 1.3 (e.g. current Snikket) the handshake fails with `errSSLPeerProtocolVersion` (-9836), which Martin reports as a generic `.disconnected(.timeout)` after 0.0 s. The session therefore uses Martin's `SocketConnectorNetwork` (plain TCP over `NWConnection`) and a custom `NetworkProcessor`, `OpenSSLNetworkProcessor`, that performs TLS itself for both STARTTLS (after `<proceed/>`) and Direct TLS. The handshake logic is `TLSEngine` in the pure-Swift `MintzaTLS` package: a sans-IO client built on OpenSSL memory BIOs (bytes in, bytes out) that accepts TLS 1.2 and 1.3, offers ALPN `xmpp-client`, sends SNI and never verifies certificates by itself; the processor verifies the peer chain after the handshake and before any application data is exchanged. The engine is tested on Linux against `openssl s_server` (`./scripts/test-tls.sh`). On Apple platforms OpenSSL comes from the `krzyzanowskim/OpenSSL-Package` binary framework (pinned; embedded in the app like WebRTC); on Linux the system library is used. OpenSSL is Apache-2.0, compatible with the app's AGPL-3.0. The approach (OpenSSL memory BIOs behind a Martin network processor) follows Siskin IM's `SSLProcessor`; the code here is a fresh implementation. The same engine can later provide the TLS exporter needed for SCRAM-PLUS channel binding (`SSL_export_keying_material`).
- **Diagnostics:** the session keeps a short log of connection events (never stanzas or credentials) shown in Settings → About → Diagnostics, with a share button. It includes the negotiated TLS version, cipher and ALPN protocol. After a failed sign-in the session also records the network path, the DNS answer for each host and a plain TCP probe of each candidate address (`NetworkProbe`); the sign-in screen shows this log under "Connection details" so a failure can be explained without a debugger. `TLSLab` goes further and replays the connection stage by stage through Network.framework: plain XMPP (including the STARTTLS offer), Direct TLS on port 5223 (with and without certificate validation) and HTTPS on port 443, reporting the negotiated TLS version, cipher and certificate. That pinpoints the failing layer when Martin only reports a generic "timeout".
- **Certificate validation:** Martin's default check builds its trust policy with `SecPolicyCreateSSL(false, …)`, the policy for SSL *client* certificates. `XMPPAccountSession` installs a custom validator (`ServerTrust`) that evaluates the chain with the server policy and the XMPP domain as host name.

## App start-up and accounts (Mintza/App)

`AppLaunch` decides what the user sees: `launching` → `needsLogin` (sign-in form) → `ready(AppModel)` (live account or demo). On launch it opens `Application Support/Mintza/mintza.sqlite` and, if an account has a password in the Keychain, connects automatically.

- **Sign-in** connects once without retrying so the form can report the exact failure; only after success is the password saved in the Keychain (`CredentialVault`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and the account kept in the database. If the Keychain write fails the session still works and the user is warned.
- **Sign-out** closes the stream, deletes the Keychain item and removes the account (chats and contacts cascade).
- **Demo mode** (`AppModel.session == nil`) uses an in-memory database seeded by `DemoSeeder`, with simulated delivery. It is reachable from the sign-in screen.

## UI shell (Mintza/)

- `App/` — `MintzaApp`, `AppLaunch` (start-up, sign-in/out, lifecycle), `AppModel` (root `@Observable` state: store, account, session, conversations, contacts, send/react actions), `CredentialVault`, `BackgroundGrace` and `RootView` (`TabView`: Chats · Calls · Contacts · Settings).
- `DesignSystem/` — `Theme` (bubble shapes, palette, time labels) and reusable views: `AvatarView`, `MessageBubbleView`, `ReactionChipsView`, `ComposerView`, `AttachmentPreviewView`, indicators.
- `Features/` — one folder per tab plus `Chat/` (timeline, composer, options menu), `Onboarding/` (sign-in) and `Connection/` (status banner, server features). Settings → About → Diagnostics runs the native dependency self-checks (database, Martin, OMEMO, WebRTC) and shows the connection log.
- View logic that does not need Apple frameworks lives in MintzaCore so it is unit-tested on Linux: `MessageTimeline` (day separators and bubble clustering), `AvatarStyle` (deterministic initials/color) and `DemoSeeder` (sample data).
- User-facing strings are localized (English and Spanish) with string catalogs: `Resources/Localizable.xcstrings` and `Resources/InfoPlist.xcstrings`.
- `scripts/make-icon.py` regenerates the app icon (an italic "M!" whose dot is a speech bubble; the "!" doubles as the "i" of "Mintza").

## Concurrency

- MintzaCore: Swift 6 language mode.
- App and MintzaXMPP: Swift 5 language mode with "targeted" strict concurrency (Martin is not Sendable-clean).

## Security

- Passwords and key material live in the Keychain.
- Database file protection: `completeUntilFirstUserAuthentication`.
- No special entitlements (compatible with a free account).
