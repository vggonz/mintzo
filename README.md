# Mintzo

Mintzo is a native iOS client for [XMPP](https://xmpp.org/), written in Swift and SwiftUI. It talks to any
standards-compliant XMPP server and implements one-to-one and group chat, OMEMO end-to-end encryption, voice and video
calls, file sharing, message reactions and push notifications, using published XMPP extensions (XEPs) wherever one
exists.

Mintzo is free software licensed under the [AGPL-3.0](LICENSE). It is under active development; the sections
[Supported standards](#supported-standards) and [Push notifications](#push-notifications) describe what the code
implements.

## Contents

- [Features](#features)
- [Supported standards](#supported-standards)
- [Architecture](#architecture)
- [Push notifications](#push-notifications)
- [Building](#building)
- [Continuous integration](#continuous-integration)
- [Tips](#tips)
- [Support](#support)
- [Contributing](#contributing)
- [Security](#security)
- [Licenses](#licenses)

## Features

- **Chat.** One-to-one conversations with delivery receipts, read markers, typing notifications, replies, edits,
  deletion, emoji reactions, drafts, full-text message search, tappable links, optional link previews, quoted
  messages, text styling (`*strong*`, `_emphasis_`, `~strike~`, `monospace` and code blocks) and a conversation with
  oneself for notes between devices. A chat opens on its oldest unread message, under a "New messages" separator, and
  tapping a quote goes to the message it comes from. Swiping a message toward its leading edge answers it, and swiping a conversation of the chat
  list marks it as read.
- **`xmpp:` and `mailto:` links.** Mintzo handles `xmpp:` links from other apps, web pages and messages: it opens a chat, offers to
  join a group, to add a contact or to check a contact's OMEMO fingerprints. Only opening a chat happens without a
  confirmation, and a fingerprint from a link is compared with the keys known for the contact but never marks a device
  as verified by itself. A `mailto:` link in a message opens the system mail composer with its address alone.
- **Group chat.** Join, create and bookmark rooms; browse the public rooms of a group chat service by its address;
  room pictures; direct invitations; member and room administration; moderation of other people's messages where the
  room allows it. Private groups (members only, can be encrypted) and public channels (open and listed) are told apart
  by a label and an icon, created from separate actions, and the chat list can be filtered to chats, groups or
  channels.
- **End-to-end encryption.** OMEMO in one-to-one chats and in groups, switched on by default whenever the other side
  can receive it. Trust on first use with *blind trust before verification*, fingerprint verification by QR code, and
  management of the account's devices.
- **Voice and video calls.** Jingle with WebRTC media and the system call interface (CallKit), including incoming calls
  while the app is closed.
- **Files and media.** Photo library, camera, documents, voice notes and location, uploaded with HTTP File Upload and
  encrypted in OMEMO conversations. Pictures and videos open in a full-screen viewer with zoom, a drag-down gesture to
  close it, and sharing or saving to Photos. Animated GIFs play while they are on screen, within a memory budget, and
  keep their animation when they are pasted or shared into Mintzo. Pictures and videos on the clipboard can be pasted
  into the message field and are sent after a preview. "Media and files" in the chat menu gathers what was shared in
  the chat: pictures and videos in a grid by month, other files in a list. An optional setting, off by default and
  overridable per chat, group or channel, copies the pictures and videos people send you to the Photos library.
- **Storage.** Settings shows how much space the files of the chats, the message database, profile pictures and link
  previews take, and frees the files of the chats by type, age and chat while keeping every message. A file that was
  freed is marked as removed from the device and is downloaded again when it is tapped, as long as the server still
  has it.
- **Share sheet.** Mintzo is offered in the share sheet of other apps (Photos, Files, Safari and so on) for images,
  videos, files, text and links: pick a contact or a group, add an optional note and send. Recent conversations appear
  as direct share suggestions.
- **Push notifications.** Message text, per-conversation grouping and an unread badge produced on the device by a
  notification service extension, so message content never reaches a push service. What alerts is chosen by kind (new
  messages, mentions, replies, reactions), globally and per conversation. A background refresh catches up on what push
  did not deliver.
- **Contacts and profiles.** Roster management, presence, avatars, vCards, nicknames, blocking, optional sharing of
  the local time and, also optional and off by default, of the time since the user last had the app open. People from
  the device's address book who have a Jabber or XMPP address are offered when starting a chat or adding a contact.
- **Account management.** In-band registration, password change, account deletion and message archive preferences.
- **Languages.** English and Spanish are the reference translations. The interface is also translated into Arabic,
  Basque, Chinese (Simplified and Traditional), Czech, Danish, Dutch, Estonian, Finnish, French, German, Greek, Hebrew,
  Hindi, Indonesian, Italian, Japanese, Korean, Nepali, Norwegian (Bokmål), Persian, Polish, Portuguese (Brazil and
  Portugal), Punjabi, Romanian, Russian, Swedish, Tamil, Telugu, Turkish, Ukrainian and Vietnamese. Those translations
  were machine-generated and have not been reviewed by native speakers; corrections are welcome.
- **Optional tips.** Two consumable in-app purchases; nothing is locked behind them.

## Supported standards

### Implemented

| Area | Standards |
|---|---|
| Core | RFC 6120, RFC 6121, SASL SCRAM-SHA-1 and SCRAM-SHA-256, [XEP-0368] Direct TLS and STARTTLS (TLS 1.2 and 1.3) |
| Session | [XEP-0198] Stream Management, [XEP-0352] Client State Indication, [XEP-0199] Ping, [XEP-0092] Software Version, [XEP-0359] Unique and Stable Stanza IDs |
| Discovery | [XEP-0030] Service Discovery, [XEP-0115] Entity Capabilities, [XEP-0163] Personal Eventing Protocol |
| Messaging | [XEP-0280] Message Carbons, [XEP-0313] Message Archive Management (including archiving preferences), [XEP-0085] Chat States, [XEP-0184] Delivery Receipts, [XEP-0333] Chat Markers, [XEP-0245] `/me` actions, [XEP-0393] Message Styling (spans, code blocks and block quotes) |
| Links | [XEP-0147] XMPP URI Query Components and RFC 5122 (`xmpp:` links: `message`, `join`, `roster` and `subscribe`, and the `omemo-sid-` fingerprint parameters) |
| Message actions | [XEP-0308] Last Message Correction, [XEP-0424] Message Retraction, [XEP-0425] Message Moderation, [XEP-0428] Fallback Indication, [XEP-0444] Message Reactions, [XEP-0461] Message Replies, [XEP-0334] Message Processing Hints |
| Contacts | RFC 6121 roster and presence, [XEP-0237] Roster Versioning, [XEP-0191] Blocking Command, [XEP-0084] User Avatar, [XEP-0054] and [XEP-0292] vCards, [XEP-0172] User Nickname, [XEP-0202] Entity Time, [XEP-0319] Last User Interaction in Presence |
| Groups | [XEP-0045] Multi-User Chat (membership, configuration, moderation), [XEP-0059] Result Set Management (paging through the rooms of a service), [XEP-0402] PEP Native Bookmarks (with the compatibility modes), [XEP-0249] Direct MUC Invitations, [XEP-0421] Occupant Identifiers, [XEP-0486] MUC Avatars (with the room's `vcard-temp` picture) |
| Encryption | [XEP-0384] OMEMO Encryption (version 0.3, namespace `eu.siacs.conversations.axolotl`) |
| Files | [XEP-0363] HTTP File Upload, [XEP-0066] Out of Band Data, `aesgcm://` links for encrypted files, `geo:` URIs ([RFC 5870]) for locations |
| Calls | [XEP-0166] Jingle, [XEP-0167] RTP Sessions, [XEP-0176] ICE-UDP Transport, [XEP-0320] DTLS-SRTP, [XEP-0353] Jingle Message Initiation, [XEP-0215] External Service Discovery |
| Push | [XEP-0357] Push Notifications, with the muted-conversations filter `tigase:push:filter:muted:0` where the server has it |
| Accounts | [XEP-0077] In-Band Registration |

### Planned

- OMEMO 2 ([XEP-0384] version 0.8 and later).
- Jingle File Transfer ([XEP-0234]) with SOCKS5 ([XEP-0260]) and In-Band Bytestreams ([XEP-0261]) transports.
- SCRAM channel binding (SCRAM-*-PLUS, [XEP-0440] and RFC 9266).
- Several accounts at once.
- Roster groups as tags and a search across servers for public rooms (browsing the rooms of one group chat service is
  implemented).
- Push filtering for conversations with mentions only.

Reactions in OMEMO-encrypted chats are sent unencrypted by the protocol (only the emoji and the message id are
exposed), because legacy OMEMO encrypts message bodies only.

[RFC 5870]: https://www.rfc-editor.org/rfc/rfc5870
[XEP-0030]: https://xmpp.org/extensions/xep-0030.html
[XEP-0045]: https://xmpp.org/extensions/xep-0045.html
[XEP-0054]: https://xmpp.org/extensions/xep-0054.html
[XEP-0059]: https://xmpp.org/extensions/xep-0059.html
[XEP-0066]: https://xmpp.org/extensions/xep-0066.html
[XEP-0077]: https://xmpp.org/extensions/xep-0077.html
[XEP-0084]: https://xmpp.org/extensions/xep-0084.html
[XEP-0085]: https://xmpp.org/extensions/xep-0085.html
[XEP-0092]: https://xmpp.org/extensions/xep-0092.html
[XEP-0115]: https://xmpp.org/extensions/xep-0115.html
[XEP-0147]: https://xmpp.org/extensions/xep-0147.html
[XEP-0163]: https://xmpp.org/extensions/xep-0163.html
[XEP-0166]: https://xmpp.org/extensions/xep-0166.html
[XEP-0167]: https://xmpp.org/extensions/xep-0167.html
[XEP-0172]: https://xmpp.org/extensions/xep-0172.html
[XEP-0176]: https://xmpp.org/extensions/xep-0176.html
[XEP-0184]: https://xmpp.org/extensions/xep-0184.html
[XEP-0191]: https://xmpp.org/extensions/xep-0191.html
[XEP-0198]: https://xmpp.org/extensions/xep-0198.html
[XEP-0199]: https://xmpp.org/extensions/xep-0199.html
[XEP-0202]: https://xmpp.org/extensions/xep-0202.html
[XEP-0215]: https://xmpp.org/extensions/xep-0215.html
[XEP-0234]: https://xmpp.org/extensions/xep-0234.html
[XEP-0237]: https://xmpp.org/extensions/xep-0237.html
[XEP-0245]: https://xmpp.org/extensions/xep-0245.html
[XEP-0393]: https://xmpp.org/extensions/xep-0393.html
[XEP-0249]: https://xmpp.org/extensions/xep-0249.html
[XEP-0260]: https://xmpp.org/extensions/xep-0260.html
[XEP-0261]: https://xmpp.org/extensions/xep-0261.html
[XEP-0280]: https://xmpp.org/extensions/xep-0280.html
[XEP-0292]: https://xmpp.org/extensions/xep-0292.html
[XEP-0308]: https://xmpp.org/extensions/xep-0308.html
[XEP-0313]: https://xmpp.org/extensions/xep-0313.html
[XEP-0319]: https://xmpp.org/extensions/xep-0319.html
[XEP-0320]: https://xmpp.org/extensions/xep-0320.html
[XEP-0333]: https://xmpp.org/extensions/xep-0333.html
[XEP-0334]: https://xmpp.org/extensions/xep-0334.html
[XEP-0352]: https://xmpp.org/extensions/xep-0352.html
[XEP-0353]: https://xmpp.org/extensions/xep-0353.html
[XEP-0357]: https://xmpp.org/extensions/xep-0357.html
[XEP-0359]: https://xmpp.org/extensions/xep-0359.html
[XEP-0363]: https://xmpp.org/extensions/xep-0363.html
[XEP-0368]: https://xmpp.org/extensions/xep-0368.html
[XEP-0384]: https://xmpp.org/extensions/xep-0384.html
[XEP-0402]: https://xmpp.org/extensions/xep-0402.html
[XEP-0421]: https://xmpp.org/extensions/xep-0421.html
[XEP-0424]: https://xmpp.org/extensions/xep-0424.html
[XEP-0425]: https://xmpp.org/extensions/xep-0425.html
[XEP-0428]: https://xmpp.org/extensions/xep-0428.html
[XEP-0440]: https://xmpp.org/extensions/xep-0440.html
[XEP-0444]: https://xmpp.org/extensions/xep-0444.html
[XEP-0461]: https://xmpp.org/extensions/xep-0461.html
[XEP-0486]: https://xmpp.org/extensions/xep-0486.html

## Architecture

### Layers

```mermaid
flowchart LR
    UI["Mintzo (SwiftUI app)"] -- observes --> Core[("MintzoCore<br/>GRDB / SQLite")]
    XMPP["MintzoXMPP<br/>account session"] -- writes --> Core
    XMPP --> Martin["Martin, MartinOMEMO<br/>and custom modules"]
    XMPP --> TLS["MintzoTLS<br/>OpenSSL TLS engine"]
    Calls["MintzoCalls<br/>Jingle ↔ WebRTC, CallKit"] --> XMPP
    UI --> XMPP
    UI --> Calls
    NSE["NotificationService<br/>extension"] --> XMPP
    NSE --> Core
    Share["MintzoShare<br/>share extension"] --> XMPP
    Share --> Core
```

| Component | Role |
|---|---|
| `Mintzo/` | SwiftUI app: start-up and accounts, design system, one folder per feature, localized resources. Never talks to the XMPP library directly; it reads the database and the observable account session. |
| `Packages/MintzoCore` | Models, migrations, the chat store, outbox, interpretation of inbound messages and every decision that does not need an Apple framework. Depends only on GRDB, so it builds and is tested on Linux. |
| `Packages/MintzoTLS` | A sans-IO TLS client engine on OpenSSL memory BIOs (bytes in, bytes out) plus AES-GCM. Tested on Linux against `openssl s_server`. |
| `Packages/MintzoXMPP` | The connection, `XMPPAccountSession` (one main-actor `@Observable` object per account), custom XMPP modules, OMEMO stores, and the minimal sessions used by the extensions (notification catch-up and share sending). |
| `Packages/MintzoCalls` | Call state machine, `RTCPeerConnection` handling, camera capture and CallKit integration. |
| `NotificationService/` | Notification service extension (see [below](#notification-extension-and-shared-storage)). |
| `MintzoShare/` | Share extension (see [below](#share-extension)). |

### Persistence

Data lives in SQLite through [GRDB](https://github.com/groue/GRDB.swift), with FTS5 for message search and
`ValueObservation` streams that feed SwiftUI.

- Messages are de-duplicated by server id (the stanza-id of the account's own server) and, for outgoing messages, by the
  outbox stanza id. The outbox moves forward only: `pending → sent → delivered → displayed`; `failed` is reachable only
  from `pending` and `sent`.
- Reactions are stored as the sender's complete current set per message; older updates are ignored by timestamp, also
  after the sender took the reactions back (a marker row with no emoji keeps the time of the retraction).
- The database, downloaded files and avatars sit in one directory that is excluded from device backups, because it also
  holds the OMEMO identity and sessions: restoring a backup on another phone would otherwise clone the device. File
  protection is `completeUntilFirstUserAuthentication`; passwords are in the Keychain with
  `AfterFirstUnlockThisDeviceOnly`.

### Connection and TLS

`XMPPAccountSession` owns one Martin `XMPPClient` and keeps it connected.

- **State.** Martin's client state is mapped to `ConnectionStatus` (offline, connecting, connected, waiting to retry,
  failed) with typed failures. Reconnection uses exponential backoff with jitter and no retry on permanent failures;
  `NWPathMonitor` retries at once when the network returns and pings the server to detect a dead socket after a
  network change. Stream resumption is used whenever the server allows it.
- **Address selection.** Martin connects only to the first SRV record it is given and never falls back, so
  `EndpointSelector` serves one address per attempt: STARTTLS records first, then Direct TLS records, then
  `domain:5222` and `domain:5223` for servers without SRV records. A transport failure moves to the next address
  without backoff, and the address that works is remembered.
- **TLS.** Martin's default connector uses SecureTransport, which does not implement TLS 1.3, and servers that accept
  only TLS 1.3 would be unreachable. The account therefore uses Martin's Network.framework connector with a custom
  network processor (`OpenSSLNetworkProcessor`) that performs TLS itself, for STARTTLS and for Direct TLS, through the
  `MintzoTLS` engine. It negotiates TLS 1.2 or 1.3, offers ALPN `xmpp-client`, sends SNI and leaves certificate
  verification to `ServerTrust`, which evaluates the chain with the *server* trust policy and the XMPP domain as host
  name before any application data is exchanged.
- **No sign-in without TLS.** `SecureAuthModule` replaces Martin's authentication module and refuses to authenticate
  unless the connector reports an active TLS session, so stripping the STARTTLS feature from the stream cannot leave a
  session in the clear. In-band registration applies the same rule.
- **Lifecycle.** Moving to the background sends Client State Indication `inactive`, keeps the socket for about
  20 seconds in a UIKit background task and then drops only the TCP connection, which keeps the stream resumable.
  Background delivery is handled by [push notifications](#push-notifications) and the
  [background refresh](#background-refresh).
- **Diagnostics.** A short in-memory connection log (latest 300 entries, empty at every launch, never containing stanzas
  or credentials, but with contact addresses and server names) is available under Settings → About → Diagnostics,
  together with self-checks of the native dependencies and, for link previews, the site each request went to and how it
  ended (an HTTP status, a refusal reason or an error code, never the address or the page) and, for OMEMO, one line for
  each message that could not be read and for each note to oneself (device numbers and counts only; for a note also
  whether it came back from the server and whether the server gave it an archive id). A "Detailed
  logging" switch, off by default, adds the lines used to look into layout and link problems (numbers only). The logs
  are shared as `.txt` files in which addresses, hostnames and links are replaced by placeholders.

### Messaging

- **Inbound.** `MintzoMessageModule` receives message stanzas, unwraps Carbons (accepted only from the account itself)
  and converts them into library-free `InboundMessage` values. `MessageInterpreter` in MintzoCore turns each one into an
  event: a message to store, a delivery or read acknowledgement, a chat state, a correction, a retraction or a
  moderation notice. Sender rules are enforced there: a correction or retraction counts only from the original sender,
  and a moderation notice only from the room itself. Every inbound item goes through one `AsyncStream` consumer so
  database writes keep the order of the stream.
- **Outbound.** The UI writes a `pending` row to the outbox. `ChatTransport` sends the queue oldest first, one pass at a
  time, with an origin id, a receipt request and a chat marker, and sends it again after a reconnection. Receipts,
  markers and typing notifications go only to contacts the user shares presence with, so they cannot be used to probe
  the account.
- **History.** After the stream starts and the server advertises MAM, the transport catches up from the last archive
  position kept in `mam_sync`. The position moves only with archive pages, never with live messages, so a dropped
  connection cannot skip a gap. Opening a one-to-one chat also reads that chat's archive (`with` the contact) from
  where it was last read, or from the start of the session, at most once a minute and ten pages at a time; what is
  stored already is recognized and left alone. "Load earlier messages" fetches one page before the oldest archived
  message.
- **Replies and corrections.** Replies use XEP-0461 with a XEP-0428 fallback quote; the quote range is removed from the
  body only when it covers a `>`-prefixed quote at the very start, so a forged range cannot hide text. Retractions and
  corrections are idempotent: the ids of every applied correction are remembered so the archive, carbons and room
  reflections cannot apply one twice.
- **Unread messages.** A chat opens positioned on its oldest unread message, without a scroll animation: the list is
  kept hidden until the position is taken. `FirstUnread` (MintzoCore) finds that message from the unread count the
  conversation had when it was opened, widening the loaded window (up to 1000 messages) when there are more unread
  messages than it holds. `MessageTimeline` places a "New messages" separator before it, after the day separator when
  that message opens a day, and ends the run of consecutive messages there so the bubbles round off at the separator.
  The separator belongs to the opening: it stays while the chat is open and messages that arrive meanwhile do not get
  one. The chat lands on the separator. A chat opened from a search result goes to that result instead.
- **Keeping the end.** A chat that was at its end stays there when its layout changes (the composer, the keyboard, a
  note above the composer, pictures that load), and no empty space is left under the last message.
  `ScrollEnd` (MintzoCore) holds the rules (a 24-point tolerance for "at the end", the empty space under the content,
  when a correction is needed); `ChatView` tracks whether the reader was at the end and, after a layout change or when
  the scroll view comes to rest with space under the last message, scrolls back to the end without animation. It never
  does so while the reader is dragging, during the landing on the first unread message or the jump to a quote.
- **Quotes.** Many clients quote by prefixing lines with `>` instead of sending a reply element. `MessageText.blocks(in:)`
  (MintzoCore) splits a body into text and quote blocks following the block quote rule of [XEP-0393]. Only the first
  level is shown, which is the message being answered; deeper levels are the history that message already carried and
  are dropped, unless nothing else is left, so that a message is never blank. A first line of the form "name wrote:" is
  taken as the author of the quote. Quotes are removed from conversation list rows and notifications, which show the
  new text. The work is bounded for hostile bodies. Tapping a quote, whether it is a reply element or `>` lines, goes to
  the original message: a reply knows its target (and, when it is not in the history, is looked up by its quoted text),
  and for `>` lines `QuoteResolver` looks the quoted text up among the 500 messages before the quoting one. It compares
  a folded form (case, accents, typographic quotes and dashes, whitespace and invisible characters) after removing the
  ellipses and quotation marks a client puts around a cut-out phrase, preferring an exact match, then a cut at either
  end, then a phrase from the middle, and as a last resort the same without punctuation (at least six letters or digits).
  When the 500 messages do not have it, `ChatStore.lookUpQuote` asks the full-text index (`message_ft`) for the older
  messages of the conversation that have the quote's words. Nothing happens when there is none; the diagnostics log
  gets a line per tap with the shape of the quote and how it was looked up, never its text.
- **Styling.** `MessageStyling` (MintzoCore) finds the spans of [XEP-0393] (`*strong*`, `_emphasis_`, `~strike~` and
  `` `monospace` ``): an opening directive sits at the start of a line or after whitespace and is not followed by
  whitespace, a closing one is not preceded by whitespace, a span never crosses a line, spans nest, and the content of
  a monospace span is left alone. `MessageText.blocks(in:)` also finds code blocks (lines between two lines of three
  backticks). The directives stay visible, styled with the text, so the message reads as it was written, and styling
  is not applied inside quotes. Conversation list rows, notifications and reply quotes show `MessageText.summary`,
  which has neither quotes nor directives. The `<unstyled/>` hint is not supported, and `/me` actions keep their own
  italic style. Search and copy use the original body. Bodies over 20,000 bytes are shown unstyled so that the work
  stays bounded; the lookups are precomputed, so a hostile body of directives is read a fixed number of times.
- **Formatting and mentions.** Selecting text in the message field adds a Format submenu (bold, italic, strikethrough,
  monospace) to the edit menu; `ComposerFormatting` (MintzoCore) wraps the selection in the directives above, or takes
  them off when they are already there. Every line of the selection is marked on its own, without its leading and
  trailing blanks, since a span cannot cross a line. In a group, typing `@` shows the people in the room as chips above
  the field, and tapping one completes `@nickname`; `Mentions` (MintzoCore) finds the `@` being typed, completes it
  and finds mentions in a text. A mention is plain text, so every client shows it. Messages mark `@nickname` of the
  occupants and the user's own nickname, which also counts without the `@` when it has three letters or more.
- **`xmpp:` links.** `XMPPLink` (MintzoCore) is the single parser of `xmpp:` URIs ([XEP-0147], RFC 5122), and it reads
  them on top of `URIReference`, the one generic reading every link goes through (RFC 3986 section 3,
  `scheme:[//authority]path[?query][#fragment]`, on the Swift standard library alone, with no Foundation text API in
  the decision, so a link is read the same way on every platform). Query
  parameters are separated by `;` or `&`, values are percent-decoded, only the first `=` splits a name from its value,
  and the first recognised action wins (`join`, then `roster` or `subscribe`, then `omemo`, then `message`). A link is
  untrusted input, so the input is capped (2 KB, 16 parameters, 8 fingerprints) and parsing never acts on anything.
  The app declares the `xmpp` URL scheme; `LinkRouter` decides what a link does, and `LinkedText` sends the `xmpp:`
  links of messages (also those inside quotes and `/me` actions) through the same path. In text, `MessageText.links(in:)`
  searches for the schemes of a small table (`LinkScheme`: `xmpp`, `mailto`; `http(s)` and `www.` keep their own path)
  and finds such an address even when it follows other text without a space or carries invisible formatting
  characters; an `xmpp:` address of only a domain (`?register;preauth=…`) is not linked. `mailto:` goes through
  `MailtoLink`, which accepts one plain ASCII address and rebuilds the URL from it, so a link cannot add recipients or
  a body; a tap is left to the system. Another scheme is one more case of the table and one more parser. Universal
  links need Associated Domains, so they
  are not used. iOS hands a URL scheme to a single app and offers no chooser: when several installed apps register
  `xmpp`, the system decides which one receives links opened from outside. Links tapped in a chat never go through
  the system and always reach Mintzo. Invitations to register (`register;preauth`) and the
  prefilled `body` are not supported. `FingerprintCheck` (MintzoCore) compares fingerprints from a link, or from a
  scanned QR code, with a contact's known devices.
- **Gestures.** `ReplySwipe` moves a message toward its leading edge (so, in right-to-left languages, toward the other
  side) and answers it past a threshold, with a haptic tick. It works over the whole row, not only the bubble. It is a
  UIKit pan recognizer that gives up within a few points unless the drag is mostly horizontal toward the leading edge,
  so the scroll view never has to compete with it and scrolling and the menus keep working. Replying is the opposite of the swipe iOS uses to go back, so the two never compete. In the chat
  list, the leading swipe of a conversation with unread messages offers "Mark as read" first (the full swipe), which
  also clears its delivered notifications, and Pin second.
- **Link previews.** Off by default; Settings turns them on. A preview of the first `https` link of a message is built
  by the device itself: `LinkPreviewFetcher` makes one request with an ephemeral session (no cookies, no cache, no
  credentials, a generic user agent), limited to 10 seconds, 512 KB of HTML, a 2 MB image and three redirects, each of
  which must again lead to a public `https` host. `LinkPreviewPolicy` refuses literal IP addresses, local and reserved
  names, non-standard ports and addresses in private, loopback or link-local ranges, and `LinkMetadataParser` reads
  only the Open Graph, Twitter card and `<title>` data without running anything. The result (title, site, description
  and a reduced picture) is cached in the database for 30 days. A preview loads by itself only for senders the app
  trusts (the user, roster contacts and members of the user's rooms); for anyone else a tap loads it. Messages with
  attachments and quoted links get none. Because the device contacts the linked site, that site sees the address and
  the time of the request. A host name is checked when the request is made; a name that resolves to a private address
  only afterwards (DNS rebinding) is not detected. A public-looking name that resolves to a private address (a
  self-hosted site seen from its own network) is never contacted automatically: the preview waits for a tap, which
  allows that one host.
- **Contact names.** The roster name wins, then the contact's published nickname, then the vCard name, then the address.
  Published names are sanitised (control and bidirectional characters removed, length capped) and never written to the
  roster.
- **Browsing rooms.** The join sheet can list the public rooms of one group chat service, either typed by the user or
  the one the account's own server advertises. `RoomService.publicRooms` pages through the service's Service Discovery
  items with Result Set Management ([XEP-0059]), 100 per page up to 5000 rooms; a typed server address that has no rooms
  of its own but one or several group chat services is resolved to them. What a room says about itself (topic,
  description, occupants, whether it is members-only or password-protected) is fetched only for the rows on screen, four
  at a time, and shown as the row appears. `RoomBrowse` (MintzoCore) holds the address normalisation, filtering,
  ordering and paging rules. Only the account's own server and the address the user typed are contacted; there is no
  third-party directory.
- **Groups and channels.** A room is a channel when it is open and listed in its service's directory, and a group
  otherwise (a members-only room, or an open one nobody can find). `RoomKind.classify` (MintzoCore) decides it from
  what the room announces; the result is stored with the room (`room.kind`, migration `v17_room_kind`) and is
  refreshed whenever the room's information is read. A room whose kind is not known yet counts as a group. New groups
  are created members-only, non-anonymous and unlisted, and can be encrypted; new channels are created open, listed
  and semi-anonymous, so that only moderators see people's addresses, and are never encrypted. A new group always gets
  a random address; a new channel may be given a chosen one (`RoomLocalPart`, MintzoCore: ASCII letters, digits, `.`,
  `-` and `_`, 64 characters at most). `RoomService.createRoom` then refuses an address that is already in use, either
  because the room answers a disco#info query or because joining it does not report the room as created, and it never
  keeps the other room. The chat list can be filtered to chats, groups or channels (`ConversationFilter`); the filter
  menu appears only when there is a room, and a search always covers every conversation. The directory browser labels
  a result as a channel or a group in the same way.
- **Address book.** `DeviceContactsModel` reads the device's contacts once, off the main thread, after the user taps
  "Choose from Contacts" in the new-chat and add-contact sheets; the system asks for permission at that moment, and
  on iOS 18 and later it offers to share only some contacts. `DeviceContactAddresses` and `DeviceContactSuggestion`
  (MintzoCore) pick out the addresses to suggest: an instant-messaging entry filed under Jabber, XMPP or Google Talk,
  and an `xmpp:` URL, normalised and de-duplicated, leaving out people already in the roster. The access is read-only and
  local: nothing is written to the address book, and names, photos and addresses are neither stored nor sent anywhere.
  The address book is not used to name contacts or to fill in pictures.

### OMEMO

Legacy OMEMO is pairwise: a message is encrypted once for each device of each recipient.

- **Storage.** `OMEMOStore` (MintzoCore) keeps the identity key pair, registration id, pre-keys, signed pre-key,
  sessions and known devices with a trust level (`undecided`, `trusted`, `verified`, `compromised`). `OMEMOSignalStores`
  adapts it to MartinOMEMO's `Signal*StoreProtocol`s, and AES-GCM comes from `MintzoTLS`.
- **Trust.** A new device key is trusted when first seen unless the contact already has a verified device; then it
  needs an explicit decision and is excluded from encryption until it gets one. Devices can be trusted, verified or
  distrusted, and a contact's device can be verified by scanning its `xmpp:` QR code.
- **Default on.** In a conversation that has no explicit choice, OMEMO is switched on when the contact publishes a
  device list and the local keys are published. Otherwise the message goes in clear text with a visible notice.
- **No silent downgrade.** Once a conversation is encrypted, a message that cannot be encrypted fails with a typed,
  localized reason. Sending it unencrypted is an explicit choice.
- **Groups.** A room can be encrypted when it is members-only and non-anonymous. Recipients are the union of the owner,
  admin and member lists and the present occupants' real addresses; members without published keys are reported and the
  rest still receive the message. Senders are resolved from the nickname to the real address through a stored
  directory, and a message from a nickname without a known session is never attributed on a guess.
- **Unreadable messages.** An encrypted message that cannot be decrypted is stored without text and shown as such. It is
  never acknowledged with a receipt or a marker.

### Calls

```mermaid
stateDiagram-v2
    [*] --> ringing
    ringing --> connecting: accepted
    connecting --> connected: media flowing
    connected --> reconnecting: ICE disconnected
    reconnecting --> connected: restored
    ringing --> ended
    connecting --> ended
    connected --> ended
    reconnecting --> ended
    ended --> [*]
```

- **Signaling.** `CallSignaling` is the Jingle session manager registered with Martin. It hides Jingle stanzas behind
  `CallSignalSession`, which emits typed events and converts between Jingle and the SDP strings WebRTC uses.
- **Call initiation.** An outgoing call sends a Jingle Message Initiation `propose` to the contact's bare address; the
  first device that answers with `proceed` receives the session. Contacts without support are called directly. Only
  roster contacts can ring the phone: a proposal from anyone else is dropped, and an unsolicited session from them is
  refused, because answering would reveal the user's network location.
- **Media.** `CallSession` owns the peer connection (Unified Plan, rtcp-mux, DTLS-SRTP), the audio track and the camera
  capture. STUN and TURN servers come from the account's server through XEP-0215; there is no built-in fallback server.
  The video section of an outgoing offer is sent without RTX (`SDPOffer`), so it carries a single SSRC: some peers tell
  tracks apart by SSRC when they rebuild the SDP from Jingle and refuse a section that seems to hold two. NACK
  still retransmits through the main stream. The connection log records how the SSRCs of each offer and answer look,
  as attribute names only.
- **System integration.** `CallKitHost` (one per process) owns the call provider and its delegate, so the system can be
  told about a call before any account exists. WebRTC audio is manual: it starts when CallKit activates the audio
  session.
- **Call log.** Finished and missed calls are written to `call_log` and classified as completed, missed, declined,
  cancelled, unanswered, failed or answered elsewhere.

### File sharing

An attachment row belongs to a message. A file message has an empty body; the stanza body is the share link.

- **Upload.** `FileTransfer` finds the upload component through service discovery, requests a slot (XEP-0363), uploads
  the bytes and sends the message with the OOB element, or with an `aesgcm://` link whose key travels inside the OMEMO
  payload when the conversation is encrypted. Permanent failures fail the message with a typed reason; temporary ones are
  retried.
- **Download.** Small pictures and audio from the user's own domain are fetched automatically, but only when the sender
  is the user, a roster contact or a member of one of the user's rooms. Anything else shows a tap-to-download card.
  `GuardedDownloader` cancels a transfer the moment it exceeds the size limit and follows redirects only to the same
  host over HTTPS. Encrypted files are decrypted on arrival and only the plain data is kept.
- **Viewer.** Pictures and videos open in `MediaViewer`, a full-screen cover. Pictures are decoded at reduced size
  (at most 4096 px, so a 48-megapixel photo fits in memory) in a scroll view with pinch and double-tap zoom. A vertical
  drag at normal zoom moves the picture, fades the background and closes the viewer past a distance or speed threshold,
  or springs back. Videos play in the system player inside the same viewer. The viewer offers sharing and saving to
  Photos, which only adds to the library. Other documents open in Quick Look. Given several items (from the gallery),
  the viewer pages between them with a `TabView`: only the page on screen plays a video, and only it and its
  neighbours hold a decoded picture.
- **Gallery.** "Media and files" in the chat menu (`ChatMediaView`) lists every attachment of the chat from
  `ChatStore.galleryStream`, an observation that follows downloads and freed files. `MediaGallery.months` (MintzoCore,
  pure) splits the list into pictures and videos (a grid) and other files, audio included (rows), grouped by the month
  of the message. Retracting a message deletes its attachment rows, so taken-back files never show up. A file that is
  not on the device (never fetched, or freed) is listed with its size and fetched on a tap through the same
  `AttachmentCoordinator` the chat uses.
- **Saving to Photos.** The viewer's save button and the automatic save share `PhotoLibrary`, which only adds to the
  library (`.addOnly` access, one `PHAssetCreationRequest` per file). The automatic save is off by default: a global
  switch (`Preferences.savesMediaToLibrary`, Settings → Chats) and a per-conversation choice (`Conversation.savesMedia`,
  nil follows the global switch). `AttachmentCoordinator` calls `MediaLibrarySaver` when a fetch finishes;
  `LibrarySaveCandidate.isWanted` (MintzoCore, pure) accepts only received pictures and videos that are on the device
  and were not saved before, so sent files, audio and documents never go to the library. The save needs add access that
  is already granted (it never prompts; the prompt comes when the switch is turned on) and is skipped otherwise.
  `Attachment.savedToLibraryAt` marks a file as saved, so freeing the file and fetching it again does not add it twice.
  A file is saved only when it lands on the device, which is when its bubble loads or a tap fetches it; nothing is
  fetched in advance.
- **Picking and capture.** Photos and videos come from the system picker (no photo-library permission is needed) or the
  camera. Photos are re-encoded, which removes EXIF and GPS metadata. Voice notes are AAC recordings of up to five
  minutes.
- **Freeing space.** Settings → Storage lists what the downloaded files take by type and by chat, and
  `StoragePlanner` (MintzoCore, pure) picks the files to free from the chosen types, the age of the message
  (any, one, three or six months, or one year) and the chat. Files the user sent are kept unless "Include what I sent"
  is on. Never freed: an attachment without a URL (an upload that has not finished) or one that belongs to a message
  that is still pending or has failed, because the local file is then the only copy or is needed to send again.
  `ChatStore.freeLocalFiles` re-checks those rules inside the transaction that clears `localPath` and sets
  `attachment.freedAt`, and only then does the app delete the files that no other attachment still names; a crash in
  between leaves orphans, which the sweep at startup removes. The message and attachment rows stay, so a freed
  attachment shows "Removed from this device", is not fetched automatically again, and downloads on a tap (a later
  download clears `freedAt`). What the server has already deleted cannot come back. Link previews can be cleared from
  the same screen; profile pictures and the database are shown for information only.

### Notification extension and shared storage

Pushes that arrive while the app is closed carry no content, so a notification service extension turns each one into
the real alert. Most of its logic is in MintzoCore and MintzoXMPP, where it can be tested on Linux.

- **MintzoCore:** `PushPlanner` (show the newest message, suppress, or keep the generic alert), `ProcessLock` (a file
  lock that orders work between the two processes), `StorageMigration`, `MintzoDatabase.Role` (`app` owns the schema,
  `appExtension` only uses it), `CallProposalTracker` and `CallLedger`, `StreamTakeover` (what the app does with the
  stream an extension left) and `LingerWindow` (how long the extension keeps its connection).
- **MintzoXMPP:** `PushCatchUp`, a minimal session without presence that connects, reads the newest archive items,
  decrypts OMEMO with the same stores as the app, stores the messages and reports what is new. Three parts:
  - *Stream resumption.* When the app sleeps with a resumable stream, the extension resumes that stream first: the
    stanzas the server replays are read one at a time and in order, stored as the app would store them, and
    acknowledged only after that, so one that could not be stored stays on the server for the app. A group's messages
    are never read past one that could not be stored. The archives are read only when the stream explained nothing.
    The app describes its stream in `stream-state.json` in the shared container (`StreamResumptionStore`; both
    processes count stanzas with `SharedStreamManagement`); without a usable record, or when the server refuses the
    resumption, the archives are read as they always were. The extension never acknowledges more than it handled and
    records its count before telling the server. It does not answer what the server replays (presence, queries) but
    marks the record stale, and the app then signs in anew instead of resuming. Before the app is suspended it waits
    for the server to confirm what it sent, and leaves no record for the extension if a message is still unconfirmed,
    because the extension could not send it again (a request nobody answered, or a presence, is not held against it).
    An app that iOS starts in the background (the refresh) does not connect: the connection starts when the scene
    becomes active, or to take over a call.
  - *Hand-over.* Only one process uses the stream at a time: the extension holds `stream.lock` while it reads and does
    not resume when the lock is taken; when the app starts while the extension holds it, the app posts
    `StreamHandoffSignal` (a Darwin notification), the extension stops after the stanzas already read, leaves the
    session and releases the lock, and the app then decides with `StreamTakeover.decide`: keep its own counters when
    nothing happened in between, adopt the extension's record when it left the stream resumable and not stale, or sign
    in anew. If the lock is not released within a few seconds the app signs in anew, which ends the old session
    because the resource is fixed.
  - *Kept connection.* With the notification filtering entitlement the extension also keeps the connection after it
    has found what the push is about (`PushCatchUp.Linger`): it posts every alert itself as a local notification,
    completes the push with an empty content, and keeps reading, storing and acknowledging the live stanzas, telling
    each new message as it is stored (`NoticePlans`). `LingerWindow` fixes the time: ten seconds after the latest
    push, at most eighteen after the first. The process-wide `SessionHost` lets a push that arrives while the
    connection is kept extend the window and finish at once, and makes any other push wait until the session is over;
    a push that waited has less time to read, and is left to the server's alert when too little is left. The
    extension lets go as soon as the app asks for the stream, the connection drops, or a call arrives.
- **`Mintzo/Shared`:** sources compiled into the app and both extensions: `SharedContainer`, `CredentialVault`,
  `PreviewText`, `DatabaseChangeSignal` (a Darwin notification telling the app to re-read what an extension wrote, since
  GRDB cannot see another process's writes) and `ExtensionLog`.
- **App Group.** The app and the extensions read and write the same SQLite file and OMEMO state, which live in the App
  Group container `group.com.denibol.mintzo`. The first launch of a build that has the group moves the existing data into
  it. The database is closed before the app is suspended, because iOS terminates an app that holds a lock on a SQLite
  file in a shared container while suspended (`0xdead10cc`). The extensions open the database with a short busy timeout
  and never create or migrate the schema.
- **Keychain.** The extensions read the account password from the Keychain through the app's access group.

### Share extension

`MintzoShare` is a share extension (`com.apple.share-services`) with a SwiftUI interface. It is offered by other apps for
images, videos and files (up to ten items), text and one web link. It needs the same App Group as the notification
extension, so it exists only in builds made from `project-extensions.yml`.

- **Choosing.** The extension copies what it was handed into the shared attachments directory (photos are re-encoded,
  which removes EXIF and GPS metadata; a file may be up to 100 MB and a text up to 20,000 characters) and lists the
  conversations that appear in the Chats list, one-to-one and group (pinned first, then the most recent), contacts
  without a conversation yet, and the conversation with oneself, with a search field and an optional note. A share
  opened from a direct suggestion has its conversation preselected.
- **Planning.** `SharePlanner` (MintzoCore, tested on Linux) turns a share into messages in a fixed order (each file,
  then the text and link, then the note) and decides which ones the extension sends itself. A plain file is uploaded
  from disk up to 50 MB; an encrypted file up to 20 MB, because it is held in memory twice while it is sealed; one share
  sends at most 60 MB. Order is kept: once one message has to wait, every message after it waits too.
- **Sending.** `ShareSend` (MintzoXMPP) signs in with the same minimal session as the notification catch-up (no
  presence) and decides about encryption with the same `EncryptionPolicy` as the app, so an encrypted conversation is
  never sent in the clear. Every message is written to the outbox as `pending` before anything is uploaded or sent, and
  is marked `sent` once the server has answered a [XEP-0199] ping that followed it: the server handles a stream in
  order, so the answer proves the message arrived. The whole run has a budget of 45 seconds.
- **Groups.** `ShareRoute` (MintzoCore) decides how a group is reached: a room the app is a member of (a stored
  nickname) is joined by the extension, a room without that record is only queued. The extension looks the room up
  with service discovery to decide about encryption the same way the app does (a members-only, non-anonymous room is
  encrypted), joins it with the stored nickname and password and without history, lists the members for OMEMO, sends,
  and leaves in all cases. A message is confirmed when the room reflects the same id, or fails when the room answers
  with an error for it (`RoomEchoes`). With no answer within eight seconds the message stays queued. When the app is not
  in the room with the same nickname at that moment, the other occupants see the user join and leave. A room that
  cannot be joined leaves everything in the outbox.
- **Hand-over.** Whatever was not confirmed stays in the outbox. The extension then posts a local notification and the
  app sends the rest the next time it runs. A message may go out twice if iOS ends the extension at the wrong moment;
  the receiver drops the repeat because it carries the same stanza id.
- **One queue, two processes.** The extension holds `outbox.lock` (a `ProcessLock`) for the whole run. While it is held,
  the app's own queue does not send, retries a few seconds later and re-reads the database when the extension signals a
  change, so a row is never sent twice at once. The lock that orders OMEMO against the app's decryption is held only
  while a message is encrypted.
- **Suggestions.** After each send from the app or from the extension, `ConversationDonor` donates an
  `INSendMessageIntent` (conversation identifier = the contact's or room's address, display name and avatar), which iOS
  shows as a direct suggestion in the share sheet. Both binaries list the intent under `NSUserActivityTypes`; without
  it the system refuses every donation, and a failed donation is recorded in the extension log. Donations stay on the
  device and are deleted with the conversation, when a group is left or closed, and when the account is removed.

### Concurrency

MintzoCore builds in the Swift 6 language mode. The app and MintzoXMPP use the Swift 5 mode with targeted strict
concurrency, because Martin is not `Sendable`-clean; the library is kept behind the account session actor, which
publishes domain events through `AsyncStream`s.

### Security model

- Passwords and key material are stored in the Keychain; the database is excluded from backups and protected until the
  first unlock after a restart.
- Authentication never happens without TLS; certificates are checked with the server trust policy.
- Calls ring only for roster contacts. Automatic downloads are limited to trusted senders and bounded in size.
- Message text that is rendered as links is limited to `http`, `https` and `www.` words, with a bound on the work done
  for hostile input.
- Link previews are off by default, fetch only public `https` hosts with hard limits on size, time and redirects, and
  never carry credentials or cookies.
- The extensions never log message text, file names or addresses.
- Workflows run with read-only repository permissions, pin their tool downloads by checksum and never keep a repository
  token in the checkout.

## Push notifications

iOS delivers a notification to a closed app only through Apple Push Notification service (APNs). Mintzo follows
[XEP-0357]: the user's XMPP server publishes to a *push service* whenever there is something to deliver to a device that
is not connected, and the push service forwards it to APNs. Message content never goes through the push service; the
device fetches it from the server itself.

### Flow

```mermaid
sequenceDiagram
    participant S as Sender
    participant X as XMPP server
    participant P as Push service
    participant A as APNs
    participant N as Notification extension
    participant U as Mintzo app

    S->>X: message or call proposal
    Note over X: the account has no active connection
    X->>P: XEP-0357 publish (node = device token)
    P->>A: alert with mutable-content
    A->>N: push
    N->>X: connect, read the archive (MAM), decrypt OMEMO
    N->>A: replace the alert, group it, set the badge
    Note over N: or suppress it, or report a call to CallKit
    A->>U: user taps the notification
    U->>U: open the conversation
```

### Registration

Once the server advertises `urn:xmpp:push:0`, the session sends `<enable/>` on every new stream (not on a resumed
one):

- the push address is the JID of the push service, taken from the `MintzoPushServiceJID` key of the app's Info.plist
  (set in `project.yml`); an empty or missing value turns push off;
- the `node` is the hex-encoded APNs device token;
- no publish options are sent;
- when the server advertises the push filter `tigase:push:filter:muted:0` (Prosody's `mod_cloud_notify_filters`), the
  groups the user has muted without an end are listed in the request, so the server does not push for them. Groups
  muted for a while are left to the extension, since the server cannot take the mute back when the time is up while the
  app is closed; one-to-one chats are never listed, as calls ring regardless of a mute. A change of the list sends the
  request again for the same service and node, which replaces the registration.

Sending the request on every new stream also covers servers that forget registrations. The registration confirmed for
each account is remembered locally (service and token, no secret) so that it can be removed when the switch in
Settings goes off, when the token changes or on sign-out, which send `<disable/>`. A request that gets no answer is not
treated as a refusal and is retried with the next stream.

### Requirements on the services

| Service | Requirement |
|---|---|
| XMPP server | Supports XEP-0357 (for example Prosody's `mod_cloud_notify` or ejabberd's `mod_push`), keeps a message archive (XEP-0313) for the account and its rooms, and archives Jingle Message Initiation messages if calls with the app closed are wanted. |
| Push service | An XMPP component the user's server can reach with server-to-server connections. It accepts XEP-0357 publications whose node is a device token and sends an APNs alert marked `mutable-content` (`apns-push-type: alert`, topic = the app's bundle ID) without any message content. |

Pointing the app at another push service is a matter of changing `MintzoPushServiceJID`. The push service sees which
server notifies which device and when, and nothing else; the alert it sends has no sender, text or conversation.

### Forks and push notifications

The `MintzoPushServiceJID` in this repository belongs to the push service of the official App Store and TestFlight
builds, and it only works for them. APNs delivers a notification only to a device token issued for the bundle ID of
the credential that sends it, and that credential is tied to the Apple Developer account that owns the bundle ID. The
credential is not part of this repository.

A fork that ships under its own bundle ID therefore cannot reuse the official push service: its device tokens are
rejected by Apple, and the app gets no push notifications. To have them, a fork needs:

1. its own bundle ID, registered in a paid Apple Developer Program account (also for the extensions and the App Group
   in `project-extensions.yml`);
2. an APNs credential for that bundle ID and its own push service, as described in the table above;
3. `MintzoPushServiceJID` in `project.yml` set to the JID of that service.

Without a push service the app still works: it receives messages while it is open and catches up from the server's
archive the next time it is opened.

### What the device does with a push

The extension is given about 30 seconds in a separate process with a small memory budget. Its run:

1. Opens the shared database, reads the account and its password, and runs `PushCatchUp`: a minimal session without
   presence (so the server does not mark the account as online) that reads the newest items from the stored archive
   position, decrypts OMEMO and stores the messages. It gives up after 17 seconds, and a watchdog at 24 seconds delivers
   the generic alert if anything is stuck.
2. `PushPlanner` chooses one of three results:
   - **show**: the newest message becomes the alert, titled with the conversation or contact, with the text as the body
     (only when message previews are on, which they are not until the user turns them on; otherwise a neutral text),
     grouped by `threadIdentifier` per conversation and
     carrying the conversation address so a tap opens that chat. Up to five earlier items from other conversations are
     posted as local notifications with their own threads.
   - **suppress**: the extension knows why there is nothing to show: it found messages that need no alert (a muted
     conversation, a correction), or a call, or a message was stored a moment ago in the background, by the app or by
     the run of an earlier push (`AlertLedger`, about 15 seconds), and was alerted by whoever stored it. The server's
     alert is dropped.
   - **generic**: only on a build whose extension may not drop alerts (no filtering entitlement): the catch-up could not
     finish (no network, the app is synchronizing, a decryption failure), or it found nothing that explains the push.
     The server's alert stays then (with the badge at least 1 in the second case, counted by `BadgeLedger` since no
     message backs it), because an alert that cannot be dropped cannot be made better.

   Where the extension may drop alerts, a push is never left as a generic alert: when the catch-up could not finish
   (no network, a room that answers `forbidden` to a session that was not resumed, a missing password, no time left,
   the watchdog) the push is suppressed as well (`PushPlanner.undecided`), and so is one that explains nothing, since a
   server without a push filter sends one for every presence, receipt, typing or reaction stanza. The cost is that a
   message the extension could not read is not alerted until the app is opened, which the notification log shows as
   `fetched false` or `found false`.

   When nothing is found and the app has not stored anything recently, the archive is asked again on the same
   connection about 2 and about 5 seconds after the first query, because a push can arrive before its message is in
   the archive. Whoever stores a message is the one that alerts it: the app alerts what it receives while it is in the
   background, and the extension finds those messages stored. The extension reports whether it may drop alerts, so a
   build without the entitlement leaves the server's alert to the system and the app does not add a second one.
3. Sets the app icon badge from the shared database (`ChatStore.badgeCount`), which counts only what the user
   subscribed to; see [The icon badge](#the-icon-badge). The app keeps the same number up to date while it runs.

Dropping an alert and handing a call to the system require the `com.apple.developer.usernotifications.filtering`
entitlement on the extension, which Apple grants on request for an App ID. It is requested in
`release/NotificationService.entitlements` and enabled by the Info.plist key `MintzoCanSuppress` of the extension
(`project-extensions.yml`). Without the entitlement an extension can rewrite an alert but not drop it, and the generic
alert is the worst case; a fork whose App ID does not have it must set `MintzoCanSuppress` to `false` and remove it from
the entitlements file, or its builds will not sign.

The app and the extension can be alive at the same time (the app in the foreground when a push arrives). A file lock
orders the OMEMO decryption between them so a message is decrypted once, and the app waits at most 8 seconds for it.
Only one of them stores a given message, and that one alerts it. The notification log (Settings → Diagnostics) shows
for each push what was looked at, as counts only, and why the alert was shown, replaced or dropped.

### Notification kinds

What may alert is decided on the device, after the message is known, so it works with any server:

- **Kinds.** `NotificationKinds` (MintzoCore) is an option set of messages, mentions, replies and reactions. A message
  alerts when messages are on, or when it is a mention and mentions are on, or when it is a reply and replies are on.
  `NoticeTraits` says what a message is: a mention (a group message whose text names the user's nickname in the room),
  a reply (a [XEP-0461] reply to a message the user wrote, found by its stanza id or server id). Mute silences every
  kind.
- **Scope.** The global choice lives in the app settings and is mirrored into the App Group for the extension; a
  conversation may override it (`Conversation.notificationKinds`, empty means follow the global choice).
- **Reactions.** A reaction alerts when it adds an emoji to a message the user wrote (not retracted), the sender is not
  the user, and it is live or at most ten minutes old. The 1:1 archive is re-read on every push, so reactions are
  applied to the store first and only a change counts. Reaction alerts go through the same extension, previews setting
  and mute as messages. A reaction is not a message, so it is counted apart (see below).

### The icon badge

The icon shows what alerts, and an alert is shown only for what the badge counts, so the two agree:

- A conversation that is not muted counts the unread messages its kinds alert for: all of them when messages are on,
  otherwise only the mentions and replies among them when those are on, classified the same way as for an alert.
  "Its kinds" is the conversation's own choice, or the global one when it follows Settings.
- A reaction that alerts adds one on its conversation (`Conversation.unseenReactions`, set where the alert is planned,
  in the extension, the background refresh and the app) when reactions are on. Opening the chat or marking it as read
  clears it.
- Calls are not part of it: an incoming call is handed to the phone's call screen, and a missed call is a local alert.
- The tab bar of the app still shows the total of unread messages, whatever the kinds.
- A build that may not drop alerts also adds the alerts it could not drop and explain (`BadgeLedger`) until the app is
  opened.

### Group chats

A room's message reaches a member who is not in the room as a message to the member's bare address, and the server
counts a group message with a body as worth a push. The extension then reads what the rooms said since the app last
looked:

- **Which rooms.** Rooms the app joins automatically, the ten most recently active, those that are not muted first. A
  muted room is read only while nothing explains the push yet: its messages are stored as usual but never alerted, and
  finding one is what lets the extension drop the server's alert instead of showing a generic one.
- **How.** A MAM query addressed to the room, without joining it (joining would show the user as present and cost time),
  starting after the newest archive id stored for that room, with at most 30 items per page, three pages and 5 seconds
  per room.
- **What is stored.** A gap-free prefix of the room's history, in order, because the app resumes a room from its newest
  stored message and would skip a gap for good. The first message that cannot be stored (for example an OMEMO message that
  cannot be decrypted yet) stops that room. A message is reported only when it is new, incoming, unread and at most ten
  minutes old.
- **Trust.** Only items the room itself archived under its own address are used. The account archive never yields group
  messages, because anyone can claim to be a room.
- **Alert.** The title is the room's name and the body is `nickname: text` (or the neutral preview text).

Reading a room's archive without joining requires the room to allow it, which members-only rooms do.

### Calls with the app closed

1. The caller sends a Jingle Message Initiation `propose`. The server sees a message for an account without an active
   connection and publishes a push.
2. The extension reads the newest archive items and looks for a `propose` from a roster contact that is less than
   75 seconds old and that nobody has retracted, answered or rejected since. It does this before anything else, so the
   phone rings while the caller is still waiting.
3. With the filtering entitlement, the extension calls `CXProvider.reportNewIncomingVoIPPushPayload`. The system starts
   the app and delivers the payload to PushKit (`CallPushRegistry`), which reports the call to CallKit immediately, as
   PushKit requires. `CallLedger` prevents ringing twice for one call.
4. `AppLaunch.wakeForCall` brings the account up in the window-less launch, waits up to 20 seconds for the connection and
   hands the call to `CallManager`, which opens a responder session through the same checks as a live proposal and sends
   `proceed` when the user answers. If the proposal was retracted or answered from another device, the archive shows it
   and the call is ended.
5. After the call, the usual 20 second grace period applies and the connection is dropped.

The app declares `UIBackgroundModes: [audio, voip, fetch]`: `audio` keeps the app alive during a call, `voip` lets the
system start it for a call the extension reports and `fetch` allows the [background refresh](#background-refresh).

### Background refresh

Push does not guarantee delivery: APNs keeps only the newest push for a device that is offline, push services limit
pushes per token, and the extension gives up after 17 seconds. As a safety net the app also schedules a background app
refresh (`BGAppRefreshTask` with the identifier `com.denibol.mintzo.refresh`, declared in
`BGTaskSchedulerPermittedIdentifiers`):

1. When the app moves to the background with an account open, `BackgroundRefresh` asks iOS for a refresh no earlier
   than 15 minutes later. Each run schedules the next one before it does anything else, and signing out cancels the
   request.
2. A run does nothing if the app is active or already connected. Otherwise it runs the same `PushCatchUp` as the
   extension, from the same stored archive position, so a message the extension already announced is not new again, and
   the shared file lock orders the OMEMO decryption between the two. It gives up after 20 seconds, inside the roughly 30
   that the system grants.
3. What it finds becomes local notifications through `NoticePlans`, the code the extension uses too, so titles, threads,
   the previews setting and muting behave the same: the newest six with sound, and the unread badge. Call proposals are
   ignored, because one found minutes or hours later must not ring.
4. Each run adds one `refresh:` line to the extension log (Settings, Diagnostics, Extensions) with its outcome and never
   any message text. The section is also shown in builds without the App Group, which have no push but can still be
   refreshed.
5. If the system ends a run early, the work is cancelled and the shared database is released before the task is
   completed, because iOS terminates a process that is suspended while it holds a lock on that database.

iOS decides when and how often a refresh runs, based on how the app is used and on the state of the device. It does not
run in Low Power Mode, when Background App Refresh is off for Mintzo (Settings then shows a hint with a shortcut to the
iOS settings) or after the app was force-quit from the app switcher. It cannot be triggered on demand without a debugger
attached, so the log is the way to check that it ran.

### Limits

- **Archive.** The extension reads the archive, so a server that does not store Jingle Message Initiation messages will
  not ring the phone. Mintzo adds a storage hint to the proposals and retractions it sends; calls from other clients
  depend on the server's archive policy.
- **Rate limiting.** Push services commonly limit pushes per token (about one every 20 seconds), so a call push that
  closely follows a message push can be dropped; the app catches up when it is opened, or earlier in a
  [background refresh](#background-refresh).
- **Muting.** Muting a conversation in the app silences local alerts only. The server cannot tell the push service which
  conversation a push concerns; the extension drops the alert when the entitlement is present.
- **Keychain.** After a restart and before the first unlock, the password cannot be read, so neither the extension nor the
  app can connect and the generic alert is shown.
- **Microphone.** A launch in the background cannot show the permission prompt; the permission is requested the first
  time the app rings or places a call with the app open.
- **Extension budget.** iOS ends an extension that exceeds its memory or time. The generic alert is then shown and
  nothing is lost: the app catches up with MAM when opened.
- **App Group.** After a build with the App Group has moved the data into it, an older build without the group starts
  with empty storage and without the OMEMO keys, so its devices would look new to every contact. Do not alternate
  between builds with and without the group on the same device and account.

## Building

### Requirements

| Task | Needs |
|---|---|
| Build the app | macOS with Xcode 26 or later (iOS 26 SDK; the deployment target is iOS 26.0) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) |
| Run the Linux tests | Docker |

The Xcode project is generated from the specifications and is not checked in:

```sh
brew install xcodegen
xcodegen generate --spec project.yml              # app
xcodegen generate --spec project-extensions.yml   # app, notification service extension and share extension
open Mintzo.xcodeproj
```

`project.yml` produces an app with no entitlements, which runs with a free Apple developer team. The extensions, push
registration, the App Group and PushKit need capabilities that exist only in the paid Apple Developer Program, so they
are built from `project-extensions.yml` together with the entitlements in `release/`. That overlay includes
`project.yml` and adds the targets `MintzoNotificationService` (`com.denibol.mintzo.NotificationService`) and
`MintzoShare` (`com.denibol.mintzo.Share`); both need an App ID with the App Group `group.com.denibol.mintzo`.

### Tests

The pure-Swift packages are tested in a Linux container; the commands need nothing but Docker:

```sh
./scripts/test-core.sh   # MintzoCore
./scripts/test-tls.sh    # MintzoTLS, against openssl s_server
```

MintzoXMPP, MintzoCalls and the app depend on Apple frameworks (Martin and WebRTC) and are built on macOS.

### Dependencies

| Dependency | Version | Used for |
|---|---|---|
| [Martin](https://github.com/tigase/Martin) | 3.2.4 | XMPP protocol library |
| [MartinOMEMO](https://github.com/tigase/MartinOMEMO) | 2.2.3 | OMEMO (legacy) |
| [libsignal](https://github.com/tigase/libsignal) | 1.0.0 | Signal protocol, linked statically |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.1 | SQLite access |
| [OpenSSL-Package](https://github.com/krzyzanowskim/OpenSSL-Package) | 3.6.5000 | TLS (embedded framework) |
| [WebRTC](https://github.com/stasel/WebRTC) | 159.0.0 | Audio and video (embedded framework) |

The direct dependencies are pinned to exact versions. `Package.resolved` is not committed, so the one transitive
dependency (tigase-logging.swift, which Martin allows up to the next minor version) is resolved at build time; see
[SECURITY.md](SECURITY.md).

## Continuous integration

The workflows in `.github/workflows` run only on demand (the compile check also on pushes to `check/**` branches),
because macOS runners are metered. All of them have read-only repository permissions and none of them writes to the
repository. Every action they use is pinned by its full commit SHA (the version is in a comment next to it; Dependabot
updates both).

| Workflow | Trigger | Purpose |
|---|---|---|
| **Build IPA** | Manual | Builds an unsigned IPA of the app |
| **Compile check** | Manual (any branch, tag or commit), or a push to `check/**` | Compiles the app with both extensions, unsigned, and reports errors |
| **Screenshots** | Manual (any branch, tag or commit) | Takes the store screenshots of the sample-data mode on an iOS Simulator |
| **Release to TestFlight** | Manual | Signs, exports and uploads a build to TestFlight |
| **Test core (Linux)** | Manual | Runs the MintzoCore tests on an Ubuntu runner |

### Build IPA

Manual run with two inputs: the runner label (`xcode-27` for Xcode 27, or `macos-26` for Xcode 26.x) and the build
configuration (`Release` or `Debug`). The job:

1. Checks out the repository without keeping a token (`persist-credentials: false`), because the build runs third-party
   package code.
2. Prints the toolchain versions.
3. Installs XcodeGen 2.49.1, verifying the downloaded archive against a pinned SHA-256 digest.
4. Generates the project with `xcodegen generate --spec project.yml`.
5. Restores the Swift package cache (`.build/SourcePackages`, an exact key match only, never a partial one) and resolves
   packages.
6. Archives the app for the device SDK with code signing disabled (`CODE_SIGNING_ALLOWED=NO`).
7. Packages `Payload/Mintzo.app` into `Mintzo-unsigned.ipa` and writes a job summary that lists the embedded
   frameworks.
8. On failure, prints the compiler errors.
9. Uploads the artifacts `Mintzo-unsigned-ipa` and `xcodebuild-log`, kept for three days.

The IPA is unsigned and must be re-signed before installation, for example with a personal Apple ID through a
re-signing tool. A build signed that way has no push, App Group or PushKit capabilities.

### Compile check

Run it manually, with the optional `ref` input (a branch, tag or commit SHA; empty means the commit of the branch it is
dispatched on), or push a `check/**` branch. It builds `project-extensions.yml` unsigned for the device SDK, so compile
errors in the app and in both extensions appear without a signed build. The result is the last lines of the job log (the
error summary is printed last, with the commit that was built), the job summary, up to ten error annotations and the
`compile-result` artifact (summary and full `xcodebuild` log, kept for three days). Only one compile check runs at a
time: starting another cancels the one in progress. Its package cache has its own key prefix (`spm-check-`), separate
from the one the build and release workflows use.

### Screenshots

Manual run that takes the screenshots for the store listing without a device or an account. Inputs: `runner`, the
optional `ref` (as in the compile check), `size`, `languages` (default `en es`) and `screens` (default
`chats chat calls contacts settings`; `group` is also available). The job builds the Debug app for the iOS Simulator
(project `project.yml`, ad-hoc signed), creates a fresh simulator on the newest iOS runtime of the runner, sets the
status bar to 9:41 with full battery and signal, and for each language and screen launches the app with
`-AppleLanguages`, `-AppleLocale` and `-ScreenshotScreen <screen>`. The app then opens its sample-data mode on that
screen and `simctl io` takes the picture. The simulator is deleted at the end.

`size` picks the device: `6.3` (default) is the newest "iPhone Pro" type, 1206 × 2622 px, the size the App Store
requires; `6.9` is the newest "iPhone Pro Max" type, 1320 × 2868 px, which the App Store accepts as an extra. The job
fails if a picture does not come out at that size.

Debug builds only: `-ScreenshotScreen` is read by `ScreenshotMode`, which is a constant `nil` in a Release build. While it
is active, the "Demo" badge is hidden and Settings looks like a signed-in account. The sample chats are written in
English and Spanish (`DemoSeeder`, picked from the app language; any other language gets English), and the sample data
has ten contacts, ten chats (two of them groups) and ten calls.

The pictures are the `screenshots` artifact of the run (a zip with one folder per language and files numbered in the
order of `screens` and ending with the language code, such as `en/01-chats-en.png`), kept for 14 days; the job summary
lists each file with its size in pixels. Each picture goes through `scripts/prepare-screenshot.py` (Python standard
library only), which removes two marks the simulator leaves and a real iPhone does not (a 1 pt black square in the
top-left corner and, now and then, the Dynamic Island drawn as a black pill: the workflow takes that picture again, up
to four times) and drops the alpha channel, which the App Store rejects. The build log is the `screenshots-log`
artifact. Like the compile check, it has its own package cache prefix (`spm-shots-`) and only one run is active at a
time.

### Release to TestFlight

Manual run that builds, signs and uploads the app to TestFlight. Inputs: `runner`, `marketing_version` (empty = the
value in `project.yml`), `build_number` (empty = the run number, which must grow with every upload), `push` (adds the
`aps-environment` entitlement, on by default) and `extensions` (builds with the notification service extension and the
share extension; needs the App Group and the App ID and provisioning profile of each extension, on by default; it
requires manual signing, so untick it to build without the extensions, for example with cloud signing).

The job runs in the `release` environment (Settings → Environments), which holds the secrets below, only lets `main`
deploy to it, and can require a reviewer to approve each run before the secrets are released to it. Do not store these
secrets as repository secrets.

Environment secrets:

| Secret | Purpose |
|---|---|
| `APPSTORE_KEY_ID`, `APPSTORE_ISSUER_ID`, `APPSTORE_API_KEY` | App Store Connect API key used for signing and upload; the key is written to disk only for the upload step |
| `APPLE_TEAM_ID` | Developer team |
| `DIST_CERT_P12`, `DIST_CERT_PASSWORD`, `DIST_PROFILE` | Optional distribution certificate and provisioning profile for manual signing |
| `DIST_PROFILE_NSE`, `DIST_PROFILE_SHARE` | Provisioning profiles of the notification service extension and of the share extension (with `extensions`). The first has to include the notification filtering entitlement, and the workflow stops early when it does not |

Without the `DIST_*` secrets, signing is managed in the cloud through the API key. Manual signing is the alternative
when the certificate's common name contains accented characters, because Xcode's cloud signing then produces a
signature that does not satisfy its own designated requirement and the upload fails with error 90035. In manual mode the
Apple intermediate certificates are imported only when their SHA-256 digest matches the one pinned in the workflow, and
the job log says whether a signing identity was found without printing its name.

### Test core (Linux)

Runs the MintzoCore suite on an Ubuntu runner in the `swift:6.1` container. The same suite runs locally with
`./scripts/test-core.sh`.

## Tips

The app is free. Two optional consumable in-app purchases, a small "coffee" and a larger "star"
(`com.denibol.mintzo.donation.coffee` and `com.denibol.mintzo.donation.star`), can be bought any number of times and
unlock nothing. A badge with the number of each in Settings and in the profile is kept locally; nothing about tips is
sent to contacts or servers. Consumables cannot be restored, so each purchase is stored as an iCloud Keychain item, which
survives reinstalling and follows the user between devices. `DonationLedger` counts each StoreKit transaction once and
treats a refund as final.

## Support

Questions, feedback and help with the app: join the public support channel
[mintzo@groups.chat.denibol.com](xmpp:mintzo@groups.chat.denibol.com?join) from any XMPP client. Bugs and feature
requests are tracked as [GitHub issues](https://github.com/vggonz/mintzo/issues).

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for the development setup, how to run the tests, the
code and commit conventions, and how to add support for an XMPP extension.

## Security

Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md), not in public issues.

## Licenses

Mintzo is licensed under the [GNU Affero General Public License, version 3](LICENSE). It builds on the following
components, whose licenses are also listed in the app under Settings → About.

| Component | License |
|---|---|
| Martin | AGPL-3.0 |
| MartinOMEMO | GPL-3.0 |
| libsignal (Tigase) | GPL-3.0 |
| GRDB.swift | MIT |
| OpenSSL | Apache-2.0 |
| WebRTC | BSD-3-Clause |
| XcodeGen (build time only) | MIT |
