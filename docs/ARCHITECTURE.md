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

## One-to-one chat (MintzaCore + MintzaXMPP)

- **Interpretation (MintzaCore, unit-tested):** `MessageInterpreter` turns a library-free `InboundMessage` (live, forwarded in a carbon, or from an archive result) into an `InboundEvent`: a message to store, a delivery/read acknowledgement, or a chat state. It decides the conversation (the peer, never ourselves), the direction, the dedupe keys (origin-id, stanza-id assigned by our own server, message id) and ignores group-related stanzas (handled in the groups phase). `TypingTracker` expires "composing" after a timeout.
- **Transport (MintzaXMPP):** `MintzaMessageModule` is a custom Martin module that receives message stanzas, unwraps Carbons (accepted only from our own account) and converts them to `InboundMessage`. `ChatTransport` is the main-actor owner of the chat pipeline: every inbound item goes through one `AsyncStream` consumer so database writes keep the order of the stream.
- **Sending:** the UI writes a `pending` message to the outbox (`ChatStore.queueOutgoing`); `sendQueuedMessages()` sends the queue oldest first, one pass at a time, with an XEP-0359 origin-id, a receipt request (0184), the markable marker (0333) and a chat-state `active`. Messages are re-sent after a reconnection. `sent` means the stanza was written to the stream; `delivered`/`displayed` come from receipts and markers. (Acknowledgement by Stream Management is a later hardening item.)
- **Read state:** opening a chat while the app is active marks it read and, if the user allows it, sends a `displayed` marker for the last markable message. Receipts, markers and typing are sent only to contacts we share presence with (otherwise they could be used to probe us). Settings → Privacy can turn read receipts and typing notifications off.
- **History (XEP-0313):** after the stream starts and disco says MAM is available, the transport catches up from the last archive position stored in `mam_sync`. The position only moves with archive pages, never with live messages, so a dropped connection cannot skip a gap; if the server no longer knows the position, it starts over from the latest messages. Messages from the first run are history and never raise notifications. "Load earlier messages" fetches one page before the oldest archived message of a conversation (`oldestArchiveId`), once all local rows are already shown.
- **Contacts:** adding a contact sends a roster item and a presence subscription request; incoming requests are listed under Contacts → Requests (accept / decline); removing a contact removes the roster item and cancels the subscription.
- **Notifications (no push yet):** `LocalNotifications` posts a local notification for live messages while the app is running, except for muted conversations and the chat that is open on screen; tapping one opens the chat. The icon badge shows the unread total.
- **Live-mode scope:** reactions are hidden or disabled in live accounts until their phase, so the UI never suggests a feature works when it does not. OMEMO is available for 1:1 chats (below); groups come with MUC.
- **OMEMO (1:1):**
  - *Storage (MintzaCore, migration `v5_omemo`):* `OMEMOStore` keeps the identity key pair, the registration id, pre-keys, the signed pre-key, sessions and the known device list with a trust level per device (`undecided`, `trusted`, `verified`, `compromised`, with an "inactive" flag). Everything is plain GRDB rows, so it is unit-tested on Linux. The libsignal callbacks are synchronous and arrive from any thread; the store never nests a GRDB transaction inside another.
  - *Crypto glue (MintzaXMPP):* `OMEMOSignalStores` adapts the store to MartinOMEMO's `Signal*StoreProtocol`s and supplies AES-GCM through `MintzaTLS.AESGCM` (OpenSSL EVP). `OMEMOService` owns the Martin `OMEMOModule`: it decrypts inbound messages, retrieves and caches device lists (with timeouts), builds sessions on demand and encrypts for the contact's trusted devices plus our own other devices (refreshed at most every 5 minutes). `PubSubModule` is registered before `OMEMOModule`, which publishes our bundle and device list when PEP is available; the module's `+notify` feature is advertised automatically through the module manager, so the entity capabilities hash includes it.
  - *Trust (BTBV):* a new device key is trusted when first seen, unless the contact already has a verified device; then it needs the user's decision and is excluded from encryption. Devices can be trusted, verified or distrusted under Chat → Encryption keys, and a contact device can be verified by scanning its `xmpp:` QR code (`Features/Encryption`); the scan only verifies when the URI's JID matches the contact and the fingerprint agrees.
  - *Default on:* for an undecided chat `AppModel.send` resolves the contact's status (`OMEMOPeerStatus`: available / unavailable / unknown, cached 10 min when available, 1 min otherwise). Available → OMEMO is switched on for the chat; unavailable → the message goes in the clear with a visible notice; unknown (offline or timeout) → treated as encrypted. An incoming encrypted message also switches OMEMO on for an unpinned chat. The user's own toggle pins the choice. Settings has a switch to turn the default off.
  - *Never a silent downgrade:* once a chat is encrypted a message that cannot be encrypted is marked `failed` with a `SendErrorCode` (`omemo.unavailable|noKeys|untrusted|failed`) and a localized reason. Long-press → "Try again" keeps encryption; "Send without encryption" is an explicit choice (`ChatStore.retryFailed(unencrypted: true)`).
  - *Unreadable messages:* a message that fails to decrypt keeps the `decryptionFailed` flag described below; MartinOMEMO repairs the session (`buildSession`) after the archive sync finishes, which `ChatTransport.queryArchive` brackets with `mamSyncStarted/Finished`.
- **Encrypted messages we cannot read:** most clients encrypt with OMEMO by default, and they add a fallback body ("your client doesn't seem to support OMEMO") for clients without support. `MintzaMessageModule` detects encrypted content (OMEMO legacy / OMEMO 2 `<encrypted>` with a `<payload>`, OpenPGP, and an XEP-0380 hint together with a body) and reports it as `InboundMessage.encryption`. `MessageInterpreter` then stores the message with an empty body and `decryptionFailed = true` (migration `v4_decryption_failed`), so the chat shows a localized "Encrypted message that couldn't be decrypted" bubble, the list and the notification say "Encrypted message", and it counts as unread. It is never acknowledged with a delivery receipt or a read marker, because nothing was received or read. Key-exchange messages (an `<encrypted>` without a payload) are ignored. The same flag will be used for genuine decryption failures once OMEMO exists.

## File sharing (MintzaCore + MintzaXMPP + app)

- **Model (MintzaCore):** an `Attachment` row belongs to a message. A file message has an empty `Message.body`; the stanza body is `Attachment.shareLink` (the `https://` URL, or the `aesgcm://` URL with the key in the fragment). `isUploaded` is true once the URL is known; `localPath` is relative to the attachments directory and resolved by `AttachmentFiles` (Application Support, file protection enabled). `MessageInterpreter` recognises the XEP-0066 `jabber:x:oob` element and an `aesgcm://` body.
- **Upload (MintzaXMPP):** the outbox flush uploads before sending. `FileTransfer` finds the upload component through disco (`HttpFileUploadModule`), requests a slot (XEP-0363), PUTs the bytes (encrypting them with AES-256-GCM first in OMEMO chats) and the message is sent with the OOB element (plain chats) or the `aesgcm://` link (OMEMO). A permanent failure (no component, file too large, HTTP 4xx) fails the message with an upload `SendErrorCode`; a temporary one retries up to four times.
- **Download:** `AttachmentCoordinator` (main actor) owns the per-attachment download state. Small pictures and audio (up to 15 MB) from the user's own domain are fetched automatically; everything else shows a tap-to-download card. `aesgcm://` files are decrypted on arrival and only the plaintext is kept on disk.
- **Picking and capture:** `MediaImporter` takes photos and videos from the photo library (`PhotosPicker`, no read permission needed) or the camera, documents from the Files app (security-scoped copy) and voice notes from `VoiceRecorder` (AAC/m4a, 5 minutes max). Photos are re-encoded through ImageIO, which strips EXIF and GPS data; the size limit is 100 MB.
- **Viewing:** thumbnails and video posters are generated with ImageIO/AVFoundation and cached; audio plays inline (`AudioPlayback`, one player at a time); other files open in Quick Look.
- **Known gaps:** the size of a download is checked only after it finishes; a retried upload of an encrypted file in a plain chat would expose the key (accepted, the message is never silently downgraded the other way); MUC messages carry plain OOB links (OMEMO in groups is a later phase).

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
