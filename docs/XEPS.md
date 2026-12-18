# Standards (XEPs) and status

Legend: ⬜ pending · 🟨 in progress · ✅ done

| Area | XEP / RFC | Source | Status |
|---|---|---|---|
| XMPP core | RFC 6120/6121, SASL SCRAM-SHA-1/-SHA-256, DirectTLS 0368 + STARTTLS (TLS 1.2/1.3 through OpenSSL) | Martin + MintzoTLS | 🟨 awaiting device test |
| Stream Management | 0198 | Martin | 🟨 awaiting device test |
| Client State Indication | 0352 | Martin | 🟨 awaiting device test |
| Message Carbons | 0280 | Martin (notes to oneself arrive as received carbons; see ARCHITECTURE.md) | 🟨 awaiting device test |
| Message Archive Management (MAM) | 0313 | Martin | 🟨 awaiting device test (catch-up + load earlier) |
| Disco / Caps / PEP | 0030 / 0115 / 0163 | Martin | 🟨 awaiting device test |
| Ping / Software Version | 0199 / 0092 | Martin | 🟨 awaiting device test |
| Stable IDs | 0359 | Martin | 🟨 awaiting device test (origin-id sent, stanza-id read) |
| Chat states | 0085 | Martin | 🟨 awaiting device test |
| Receipts / markers | 0184 / 0333 | Martin | 🟨 awaiting device test |
| Avatars | 0084 / 0292 | Martin | 🟨 0084 compiled; awaiting device test (vCard fallbacks not planned) |
| MUC | 0045 | Martin + `RoomService` | 🟨 compiled; awaiting device test |
| Bookmarks | 0402 | Martin + `MintzoBookmarksModule` | 🟨 compiled; awaiting device test |
| Direct invitations | 0249 | Martin | 🟨 compiled; awaiting device test |
| occupant-id | 0421 | Custom | 🟨 compiled; awaiting device test |
| **Reactions** | **0444** (+ hints 0334) | **Custom** (`MintzoMessageModule`) | 🟨 written; awaiting device test |
| OMEMO (1:1) | 0384 v0.3 | MartinOMEMO + custom stores; device list shows last resource and first/last seen, own devices can be removed (`removeDevices`) | 🟨 written; awaiting device test |
| OMEMO (groups) | 0384 v0.3 | MartinOMEMO + custom stores + `RoomDirectory` | 🟨 written; awaiting device test |
| **HTTP Upload** | **0363** + OOB 0066 | Martin (`HttpFileUploadModule`) + `FileTransfer` | 🟨 written; awaiting device test |
| Encrypted files | `aesgcm://` | Custom (`FileTransfer` + `AESGCM` from `MintzoTLS`) | 🟨 written; awaiting device test |
| **Calls** | **Jingle 0166, RTP 0167, ICE-UDP 0176, DTLS-SRTP 0320** | Martin (signaling) + WebRTC + CallKit | 🟨 compiled; awaiting device test |
| Call initiation | JMI 0353 | Martin + `CallSignalGate` | 🟨 compiled; awaiting device test |
| STUN/TURN | External Service Discovery 0215 | Martin (`ExternalServiceDiscoveryModule`) + `IceServerURL` | 🟨 compiled; awaiting device test |
| Push | 0357 | Martin + fpush (server) | 🟨 written; needs a signed build with the push entitlement to check on a device (`docs/PUSH.md`) |
| Message actions | Corrections 0308, retraction 0424 (v1) + fallback 0428, moderation 0425 | Custom (`MintzoMessageModule`, `RoomService.moderate`) | 🟨 written; awaiting device test |
| Replies | 0461 + fallback 0428 | Custom (`MintzoMessageModule`, `Replies.swift`) | 🟨 written; awaiting device test |
| Search and links | Local FTS5 index; no XEP | `ChatStore.search`, `MessageText.links` | 🟨 written; awaiting device test |
| Own status | RFC 6121 `show` + `status` (availability and status message, replayed after a reconnect) | Martin (`PresenceModule`) + `OwnStatus` | 🟨 written; awaiting a CI build and device test |
| Contact status | RFC 6121 presence shown in the chat list, chat header and contact info | `ContactPresence` | 🟨 written; awaiting a CI build and device test |
| vCard profile | 0054 `vcard-temp` and 0292 vCard 4 (own card editor, contact info) | Custom (`MintzoVCardModule`, `ContactCard`) | 🟨 written; awaiting a CI build and device test |
| Entity time | 0202 (shown in contact info; answers only when "Share my local time" is on, off by default) | Custom (`MintzoTimeModule`, `EntityTime`) | 🟨 written; awaiting a CI build and device test |
| Account registration | 0077 In-Band Registration: sign up (simple and data forms), change password, delete account | Custom (`MintzoRegistrationModule`, `AccountRegistrar`) | 🟨 written; awaiting a CI build and device test (CAPTCHA and out-of-band forms are not supported) |
| Archive preferences | 0313 §6 default archiving policy (everything, contacts only, nothing) | Custom (`MintzoArchivePrefsModule`, `XMPPAccountSession+Profile`) | 🟨 written; awaiting a CI build and device test (only when the server offers it) |
| Group administration | 0045 §9 affiliations (owner, admin, member, ban), §10 room configuration, kick, destroy | Custom (`RoomService+Admin`, `MintzoMucModule`, `RoomSettings`) | 🟨 written; awaiting a CI build and device test (what is offered depends on the room's owner and server) |
| Optional | OMEMO 2 | — | ⬜ |

## Conversations parity

Goal: support everything [Conversations](https://conversations.im/) lists as supported, plus the features its README
describes. Martin 3.2.4 coverage was checked in its source; "Custom" means we implement it on top of Martin.

| XEP / feature | Description | Source | Phase | Status |
|---|---|---|---|---|
| 0030 | Service Discovery | Martin | 3 | 🟨 awaiting device test |
| 0045 | Multi-User Chat | Martin + `RoomService` | 5 | 🟨 compiled; awaiting device test |
| 0048 / 0402 | Bookmarks (legacy `storage:bookmarks` and PEP Native Bookmarks) | Martin (`PEPBookmarksModule`) + `MintzoBookmarksModule` | 5 | 🟨 compiled; awaiting device test |
| 0084 | User Avatar (vCard4 0292 as fallback) | Martin (`PEPUserAvatarModule`) + `AvatarService` | 4 | 🟨 compiled; awaiting device test |
| 0115 | Entity Capabilities | Martin | 3 | 🟨 awaiting device test |
| 0163 | Personal Eventing Protocol | Martin (PubSub) | 4 | 🟨 used by avatars, bookmarks and OMEMO; awaiting device test |
| 0166 | Jingle | Martin (RTP only) | 9 | 🟨 compiled; awaiting device test |
| 0172 | User Nickname (contact names; PEP `nick` + `nick+notify`, vCard fallback; our own name titles the chat with ourselves) | Custom (`MintzoNickModule`, `PeerNameService`) | 4 | 🟨 written; awaiting a CI build and device test |
| 0184 | Message Delivery Receipts | Martin | 4 | 🟨 awaiting device test |
| 0191 | Blocking Command | Martin (`BlockingCommandModule`) | 4 | 🟨 written; awaiting a CI build and a device test (block from a chat or a contact, list in Settings) |
| 0198 | Stream Management | Martin | 3 | 🟨 awaiting device test |
| 0234 | Jingle File Transfer | **Custom** (not in Martin) | 9b | ⬜ |
| 0237 | Roster Versioning | Martin; the version is kept per session only (Martin treats the answer as the whole roster and the store is rebuilt on every launch, so a persisted version would show an empty roster) | 4 | ✅ by design |
| 0245 | Message Text Formatting (`/me`) | UI rendering only (`MessageText.action`) | 4 | 🟨 awaiting device test |
| 0249 | Direct MUC Invitations | Martin | 5 | 🟨 compiled; awaiting device test |
| 0260 | Jingle SOCKS5 Bytestreams Transport | **Custom** (not in Martin) | 9b | ⬜ |
| 0261 | Jingle In-Band Bytestreams Transport | **Custom** (not in Martin) | 9b | ⬜ |
| 0280 | Message Carbons | Martin | 4 | 🟨 awaiting device test |
| 0313 | Message Archive Management | Martin | 4 | 🟨 awaiting device test |
| 0333 | Chat Markers | Martin | 4 | 🟨 awaiting device test |
| 0352 | Client State Indication | Martin | 3 | 🟨 awaiting device test |
| 0425 | Message Moderation (MUC) | Custom (Martin only has the old moderation protocol): IQ from `RoomService.moderate`, notice parsed by `MintzoMessageModule` | 5 | 🟨 written; awaiting device test (offered only in rooms that advertise `urn:xmpp:message-moderate:1` when we are moderator) |
| 0308 | Last Message Correction | Custom (`MintzoMessageModule`, `ChatStore+MessageActions`) | 4 | 🟨 written; awaiting device test (the last message we sent; OMEMO chats re-encrypt the correction) |
| 0424 | Message Retraction (v1, `urn:xmpp:message-retract:1`) + fallback 0428 | Custom (`MintzoMessageModule`, `ChatStore+MessageActions`) | 4 | 🟨 written; awaiting device test (own messages; tombstones from the archive and moderation notices are applied) |
| 0461 | Message Replies (`urn:xmpp:reply:0`) + fallback 0428 | Custom (`MintzoMessageModule`, `Replies.swift`, `ChatStore.fetchReplyContexts`) | 4 | 🟨 written; awaiting device test (text messages; the reference to the message stays in the clear in OMEMO chats) |
| Voice messages | Recorded audio sent as a file | UI + HTTP Upload | 8 | 🟨 written; awaiting device test |
| Location sharing | `geo:` URI in the message body (RFC 5870) | Custom (`GeoURI`, `LocationProvider`) | 8 | 🟨 written; awaiting device test |
| Multiple accounts | One session per account, unified chat list | Custom | 11 | ⬜ |
| Channel search | search.jabber.network | Custom | 12 | ⬜ |
| Dynamic tags | Roster groups shown as tags | UI | 12 | ⬜ |
| iOS Contacts integration | Match address-book entries with roster contacts | UI | 12 | ⬜ |
| SASL channel binding | SCRAM-*-PLUS (0440 / RFC 9266): Martin offers SHA-1/-256 only, so this needs a custom SASL mechanism and the TLS exporter, which the OpenSSL engine in `MintzoTLS` can provide (`SSL_export_keying_material`) | **Custom** | 12 | ⬜ |
| 0027 | Current Jabber OpenPGP Usage (legacy, superseded by OMEMO) | **Custom** (needs a PGP library) | 12 | ⬜ |
| UnifiedPush | Android only | — | — | not applicable |

Reactions (0444), OMEMO legacy (0384 v0.3), HTTP Upload (0363) with OOB (0066), DTLS-SRTP calls (0167/0176/0320 + JMI 0353),
occupant-id (0421) and the optional items in the table above cover the rest of what Conversations offers.

## Notes

- **Reactions and OMEMO:** with legacy OMEMO the reaction stanza (0444) travels unencrypted (metadata only: emoji + message id).
- **OMEMO by default:** a new conversation starts with OMEMO on when the contact publishes a legacy device list (`eu.siacs.conversations.axolotl.devicelist`) and our own keys are published. Otherwise the chat is plaintext with a visible notice. Once on, a message is never silently sent in plaintext: if keys are unavailable the send fails with a clear error. In group chats the same rule applies, but a group is encryptable only when it is members-only and non-anonymous (see `docs/ARCHITECTURE.md`, "OMEMO in groups").
- **Interoperability targets:** Conversations, Monal, Dino, Gajim; test server: Snikket (Prosody + coturn).
