# Changelog

All notable changes to this project are documented in this file. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- One-to-one and group chat with delivery receipts, read markers, typing notifications, replies, edits, deletion,
  reactions, drafts and message search.
- OMEMO end-to-end encryption in one-to-one chats and groups, with QR code verification and device management.
- Voice and video calls with CallKit, including incoming calls while the app is closed.
- File sharing with HTTP File Upload, encrypted files in OMEMO conversations, voice notes and location sharing.
- Push notifications through XEP-0357, with a notification service extension that provides the message text,
  per-conversation grouping and the unread badge.
- Group notifications read from the room archives without joining the rooms.
- Background app refresh: iOS can wake the app now and then to catch up on messages that push did not deliver, with local
  notifications and a `refresh:` line in the extension log. It follows the system Background App Refresh setting, and
  Settings shows a hint when that is off.
- Share extension: Mintzo appears in the share sheet of other apps for images, videos, files, text and links, sends to
  a chosen contact or group directly or queues the content for the app, and donates direct share suggestions.
- Full-screen viewer for pictures and videos with zoom, a drag-down gesture to close it, and sharing or saving to Photos.
- Optional link previews, off by default, built on the device with strict limits on what is fetched.
- Quotes written as `>` lines by other clients are shown as quotes; only the first level of nesting is kept. In
  one-to-one chats the author of a quote is shown by name instead of by address.
- Room pictures: the picture a room publishes is shown in the chat list, the chat header and the room information.
- Tappable links in the subject of a group, in the room information.
- A new channel can be given its own address (for example `support@groups.example.org`) instead of a random one. The
  address accepts letters, numbers, dots, hyphens and underscores, and an address that is already in use is refused
  without entering the room that has it.
- `mailto:` links in messages are tappable: a tap opens the system mail composer with the address alone (the
  `?cc=`, `?bcc=`, `?subject=` and `?body=` a link may carry are dropped). Only a link with exactly one plain address
  is linked; `tel:`, `sms:`, `javascript:` and every other scheme are still plain text.
- "Show last seen" (off by default) in Settings → Privacy: while the app is not in use, the presence sent to contacts
  says since when, and the chat header and contact profile show how long ago a contact was last active.
- Settings are organized in categories: Status, Account, Privacy, Chats, Notifications and About.
- Text styling (XEP-0393): `*strong*`, `_emphasis_`, `~strike~`, `monospace` spans and code blocks written between
  lines of three backticks. The directives stay visible; conversation list rows and notifications show the plain text.
  The feature is advertised as `urn:xmpp:styling:0`.
- Channels are told apart from groups. A channel is an open, listed room; a group is a members-only room. The chat list
  gets a filter (all, chats, groups, channels) and a channel icon, "New channel" creates an open, listed, semi-anonymous
  room, and the directory browser labels channels and groups.
- Address book integration, read-only and on the device: "Choose from Contacts" in the new-chat and add-contact sheets
  suggests the people who have a Jabber or XMPP address, with a permission prompt at that moment. Nothing is stored or
  sent anywhere, and the address book is not used to name contacts or to show pictures.
- `xmpp:` links ([XEP-0147](https://xmpp.org/extensions/xep-0147.html)): Mintzo registers the `xmpp` URL scheme and
  handles links from other apps and from messages. A link opens a chat, offers to join a group (with the password it
  carries), to add a contact, or to check a contact's OMEMO fingerprints. Everything but opening a chat asks first, and
  the fingerprints of a link never mark a device as verified without the user confirming it.
- Swipe a message toward its leading edge to reply to it.
- Paste pictures and videos from the clipboard into a chat: the message field offers Paste when the clipboard holds
  media, shows what was pasted (up to 10 items) and sends each one as a message of its own after confirmation.
- Swipe a conversation of the chat list to the right to mark it as read (and clear its notifications); Pin stays as
  the second action.
- Browsing the public rooms of a group chat service from the join sheet, by its address or from the account's server.
- Optional tips as consumable in-app purchases.
- Storage in Settings: the space used by the files of the chats (by type and by chat), the message database, profile
  pictures and link previews, with options to free the files of the chats by type, age and chat. Messages stay; a freed
  file is marked "Removed from this device", is not downloaded again by itself and downloads when it is tapped, while the
  server still has it. Files the user sent are kept unless asked, and files whose upload or delivery is pending are
  never freed. Link previews can be cleared too.
- Optional "Save received photos and videos", off by default: Settings → Chats sets it for every conversation and the chat
  menu (or the group information) can follow it or override it per chat, group or channel. Pictures (animated GIFs
  included) and videos that other people sent are added to the Photos library once, when the file lands on the device
  while the option is on; sent files, voice notes, other audio and documents are not saved, and nothing already on the
  device is saved retroactively. Turning it on asks for add-only access to Photos; if that is refused it stays off, and a
  save that is not allowed is skipped without prompting.
- Call diagnostics in the connection log: what each call negotiated and why it ended, without addresses or content.
- Localization in 35 languages: English, Spanish and 33 machine-generated translations that native speakers have not yet
  reviewed.
- A dark and a tinted variant of the app icon for the iOS home screen. `scripts/make-icon.py` generates the three.
- A "New messages" separator in a chat, before the first message that was unread when the chat was opened. It stays
  while the chat is open; messages that arrive meanwhile do not get one.
- Privacy manifests (`PrivacyInfo.xcprivacy`) for the app and its two extensions: no tracking and no collected data;
  the reasons for the `UserDefaults` and file-date APIs the app uses.
- A group invitation shows the domain of the room it comes from under the room's name.
- Animated GIFs play in the chat while the message is on screen, and in the viewer. Playback stops, and the frames are
  released, when a message scrolls away, with Reduce Motion on, or in Low Power Mode; a "GIF" badge marks a GIF that is
  not playing. A GIF too long or too large to keep at a useful size stays a still picture.
- Formatting commands in the message field: with text selected, a Format submenu offers bold, italic, strikethrough and
  monospace, which write the directives of the text styling around the selection (or take them off).
- "Media and files" in the menu of a chat: the pictures and videos shared in that chat in a grid grouped by month, and
  its other files (audio too) as a list. A tap on a picture or video opens the viewer, which now swipes between the
  items of the grid; a file that is not on the device (or was freed) shows its size and downloads on a tap.
- Mentions in groups: typing `@` offers the people in the room, and a tap completes their nickname. In a message,
  `@nickname` of an occupant and the user's own nickname are marked.
- Notifications by kind: Settings → Notifications chooses what alerts, among new messages, mentions, replies and
  reactions, and any conversation can override it from its options menu or, for a group, its information screen.
  The kinds add up: with new messages off, a mention or a reply still alerts when its own switch is on. Mentions exist
  in groups only, and Mute still silences everything.
- Reaction alerts: when someone adds an emoji to a message the user wrote, a notification says "Reacted 👍 to “…”"
  (with the sender's nickname in a group), or a neutral "New reaction" when message previews are off. Only newly added
  emojis alert, never ones that were already there or that the user's own devices added.
- Screenshots workflow: a manual run that builds the app for the iOS Simulator and takes the store screenshots of the
  sample-data mode (chat list, a chat, calls, contacts, settings) in the languages asked for, uploaded as an artifact
  (opaque RGB PNGs, without the simulator's corner mark or Dynamic Island, the language code ending each file name).
  The default device is an iPhone Pro (6.3", 1206 × 2622 px, the size the App Store requires); the `size` input also
  offers the iPhone Pro Max (6.9", 1320 × 2868 px).
  In support, the sample data now includes a call history and sample chats in Spanish when the app language is Spanish,
  and a Debug build accepts a `-ScreenshotScreen` launch argument to open one screen of the sample data. The sample
  data is larger (ten contacts, ten chats among them two groups, ten calls, a longer conversation with the first
  contact), so the lists fill the screen.

### Changed

- The compile check workflow can also be run on demand (`workflow_dispatch`) on any branch, tag or commit, through its
  `ref` input, and not only by pushing a `check/**` branch. Its Swift package cache has its own key prefix, so a
  commit that is checked can never leave anything a release build restores.
- The icon badge counts only what the user subscribed to: the unread messages that the kinds of their conversation
  alert for (a conversation set to mentions only counts its mentions, not every message), and the reactions that
  alerted, until the chat is opened or read. Before, it was every unread message of every conversation that is not
  muted, and reactions never counted. A conversation's own choice of kinds wins over the one in Settings.
- Settings → Diagnostics has a "Detailed logging" switch, off by default, that turns on the extra technical lines used to
  look into layout and link problems; the logs shared from there have contact addresses and server names replaced by
  placeholders, and the screen says what the connection log contains.
- In a conversation with encryption on, a message received in the clear is marked "Not encrypted".
- Internal clean-up with no change in behaviour: `AppModel` is split by topic, and the repeated code for sheets with a
  "Done" button, confirmation bindings, image thumbnails, address error texts, request timeouts and the main-actor
  hop is written once.
- A chat opens positioned on its oldest unread message, without a scroll animation, instead of at the end.
- In the information of a group, "Mute" and "Leave group" come before the list of participants.
- Tapping a quote goes to the original message. This covers replies and the quotes that other clients write as `>`
  lines, which are looked up by their text among the previous messages; nothing happens when the original is not found.
- The initials of avatars are legible on every color: the greens and cyans of the palette are darker.
- Opening a one-to-one chat now also reads that chat's server archive from where it was last read (or from the start of
  the session), so a message that never arrived live shows up without a restart. Before, the archive was only caught up
  when the connection started.
- The logs of Settings → Diagnostics are shared as `.txt` files instead of as text, so the share sheet (and Mintzo's own
  share extension) can take them whatever their length.
- The notification service extension now has the notification filtering entitlement. A push that brings nothing to tell
  (a message already read, a muted conversation) is dropped instead of leaving the generic alert, and a call proposal
  found while the app is closed is handed to the system's call screen so the phone rings. Builds with the extensions need
  an extension provisioning profile that includes the entitlement; the release workflow checks that before building.
- The notification service extension drops a push that explains nothing (no message, reaction or call found after the
  archive retries) instead of leaving a generic alert, as long as it may drop alerts. A server without a push filter
  sends a push for every presence, receipt or typing stanza, and these would otherwise show up as empty "New message"
  alerts. A message that reaches the archive only after the retries is now missed by the alert and found when the app
  opens; the notification log shows `found false` for those pushes.
- When the server closes the stream with an error, the connection log and the status line now include the explanation
  the server sends along with the error condition (for example "policy-violation: Too many active connections to this
  account"), not just the condition.
- The notification service extension takes up the app's own stream (XEP-0198 stream resumption) when the app is asleep,
  instead of guessing which conversations to read. The server hands over what it kept for the phone, and the extension
  reads those stanzas itself, one at a time and in order: it decrypts and stores each as the app would, and only then
  acknowledges it, so a stanza that could not be stored (an encrypted group message that cannot be decrypted yet) stays
  on the server and the app receives it. The archives are asked only when the stream explains nothing. A group whose
  earlier message could not be stored is not read any further, so the app never carries on after a gap. Runs get
  shorter, groups that refuse the archive are no longer asked, and fewer pushes end as a generic alert. The app tells
  the extension how to resume through a small file in the shared container and falls back to the archive-only catch-up
  when the file is missing, stale, or the server no longer holds the session. The connection log shows how long the
  server keeps a lost session, and the extension log's `caught up:` line says whether it resumed and how many stanzas
  it handled and left to the app.
- The app and the notification extension share one XEP-0198 stream state: a counter of the stanzas handled, a flag that
  says whether the extension consumed something only the app can reconcile, and a generation number, all kept in the
  stream file of the shared container. The app confirms stanzas to the server as it handles them, and before going to
  the background it waits (up to two seconds) for the server to confirm what it sent, so the session it leaves behind
  can be taken up without losing or repeating anything; if that confirmation does not arrive, the extension uses the
  archive-only catch-up instead.
- The app and the notification extension hand the stream over to each other explicitly. The extension holds a lock on
  the stream while it works with it, and does not resume if the app is using it. When the app opens while the
  extension is still reading, it asks the extension to stop (a notification between the two processes); the extension
  stops after the stanzas it already has, leaves the session as it is and releases the lock, and the app takes the
  stream up again with the counters the extension left, or signs in anew when the extension consumed something only
  the app can reconcile. If the extension does not let go within a few seconds, the app signs in anew. An extension
  that is told to stop before finding anything keeps the server's generic alert instead of suppressing it.
- The notification extension keeps its connection open after it has found what a push is about, on builds that may
  suppress the server's alert. It tells what it found as local notifications (with the sound and the badge), drops
  the server's alert, and goes on reading and storing what the session receives for up to ten seconds after the latest
  push, and at most eighteen from the first, telling each new message as it is stored. A push that arrives meanwhile
  finds the work done and is dropped at once; one that arrives while the extension is still reading, or in the last
  seconds of the window, waits and is then served by a session of its own (with less time to read, and the server's
  alert is left alone when too little is left). The connection is let go as soon as the app opens, the connection
  drops, or a call comes in (which the extension hands to the phone, or announces).
- The share extension log now tells, for a note to yourself, for which of your other devices it was encrypted and why
  any was left out, the same line the connection log already had for notes written in the app.
- A push that explains nothing no longer asks a muted group for its archive again in the retry rounds of the same run
  once the group has refused, which cuts those requests to a third. The group still counts as unreadable.

### Fixed

- A message that arrived while the app had just been sent to the background was lost, until the chat was opened or the
  connection was set up anew: its database was already let go of, and the error was only written to the log. Messages
  (and the rooms they belong to) now wait for the database to come back, in order.
- Opening the app and leaving it again within a few seconds, with the connection failing its check in between, kept the
  session from being left to the notification extension ("Nothing left for the notification extension"): a request that
  was never answered counted as something the server had not confirmed. Only an unconfirmed message does now.
- An app that iOS started in the background (the periodic refresh) set up its connection although nobody was using it,
  and was frozen with that connection open and the session still marked as in use, so the notification extension and
  the next refresh could not take it up for hours. The connection now starts when the app is opened (or to take over a
  call).
- The "Mute notifications" choices of the chat list's swipe now open next to the chat being muted, not over the whole list.
- A push that the notification extension cannot read anything about (for example when it could not resume the app's
  session and the server refuses it the archive of a group) left a generic alert that said nothing, and a burst of
  pushes was a burst of them. On builds that may drop alerts such a push, and any other that nothing explains, is now
  dropped: nothing is shown that is not on the icon badge, and the app reads the archive when it opens. The extension
  and the app also write to the diagnostics log why the session was or was not left for the extension to resume.
- The app could lock itself out of an account on servers that cap the sessions per account (often at 10): each
  connection that could not resume its stream, for example after iOS closed the app, bound a new random resource while the
  server kept the old session for several minutes, until every new connection was refused with "policy-violation: Too
  many active connections to this account" and the app kept reconnecting. The app now binds one fixed resource per
  install (`Mintzo-` plus eight characters), so a connection that cannot resume takes over the session the server still
  holds for it.
- The title of a chat with a long group subject overflowed its centre position after a swipe back that was cancelled:
  the subject now stays within the space between the toolbar buttons.
- A note to yourself sent from Mintzo did not show up in another client (for example a web client) unless that client was
  open when it was sent. The server removes the recipient from a message addressed to your own address, which some
  clients refuse to handle once they read it back from the archive. Notes are now addressed to your own full address (the
  resource of the sending session), which the server keeps, and a message from yourself without a recipient is read as a
  note to yourself, so notes written in other clients also appear in Mintzo.
- Muted groups still raised generic "New Message" alerts. Groups muted without an end are now left out by the server
  itself when it supports the push filter (`tigase:push:filter:muted:0`): the list is sent with the push registration and
  sent again whenever a mute changes. For the rest, the extension no longer treats a muted group whose archive it cannot
  read (the account has no standing in it) as an unknown: once every other group and the account archive have been read,
  the push is taken to be about that group and dropped. A note to yourself explains a push as well, and no longer gives a
  generic alert.
- The icon badge did not add up when several pushes arrived that nothing could explain: each one raised it to 1 or left it
  alone. Those alerts are now counted (they have no message in the database) and the icon shows the unread messages plus
  that count until the app is opened.
- The confirmation to delete a message appeared at the edge of the screen instead of next to the message. It is now
  attached to the message bubble.
- A push caused by a muted channel showed a generic "New Message" alert and raised the badge. The extension now reads
  muted rooms too, after the others and only while nothing explains the push yet, so the push is recognised and dropped;
  what they say is still never shown.
- The icon badge could stay at 1 with nothing unread until the app was restarted. It is now written again from the real
  unread count every time the app comes to the foreground.
- Notes to yourself did not always reach your other clients, and a note written just as the connection dropped could be
  lost. Chat messages now carry the store hint (XEP-0334), so the server archives them for devices that are offline. A
  note to yourself that was written to a stream which ended before the server handed it back is written again once the
  stream is back, with the same ids. The connection log tells for each note whether it was encrypted, whether it came
  back from the server, after how long, and whether the server gave it an archive id.
- Text messages did not raise any notification when the phone was locked soon after using the app or finishing a call,
  although the icon badge was right. The extension dropped the alert whenever its catch-up found nothing newly stored,
  and the app, which had stored the message itself, did not alert because push is on. Now whoever stores a message
  alerts it: the app alerts what it receives while inactive (and records it), the extension drops the server's alert
  only when it knows why (a message it found, however muted, a call, or something the app stored a moment ago), asks the
  archive again after two and after five seconds on the same connection when it found nothing, and otherwise lets the
  alert through with the badge raised to at least one.
- The notification log counts what each run looked at (archive items, messages stored or already known, calls, groups,
  retries) and why the alert was shown or dropped, and the lines of detailed logging no longer push the push and refresh
  lines out of it.
- iOS could end the app with a 0xDEAD10CC termination after it went to the background. Whatever file lock the process
  still held in the shared container (the outbox and OMEMO locks) is now let go of when the grace period ends or the time
  runs out, a flush of the outbox stops when its lock was taken away, and the extension log records when that happened
  (`suspend:` line) so the cause can be confirmed.
- A background refresh that iOS cut short could still end the app with a 0xDEAD10CC termination: the database and the
  file locks are now let go of the moment the system asks the refresh to stop, before the work is cancelled, and again
  when the wind-down ends. The extension log records it (`refresh: cut short by the system`).
- The chat, the conversation list, the avatars and the call history stop updating, and the chat showed an error window,
  when iOS interrupted the database while the app was in the background; they now pick up again when the app returns.
  Deleting a call or clearing the call history no longer fails silently.
- Messages sent in quick succession to one conversation could be queued out of order, and a message that could not be
  queued was still handed on to the sender; they are now queued one at a time, in the order they were sent, and a
  failure stops there. A contact is only forgotten by Siri suggestions when it was really removed.
- One message that cannot be sent no longer holds back every message behind it in the outbox: it is tried again later,
  and after five minutes it is marked as not sent. A failed archive catch-up is tried again (after 10, 30 and 90
  seconds), and a second sign-in started while one is running is refused instead of overwriting it.
- A very unusual address could crash the app when its bare form was built.
- A chat that cannot be opened shows a message with a "Try again" button instead of an endless spinner; the accuracy of a
  shared location is written with the units of the user's region; the audio session is released after a voice note.
- A storage failure at start-up and a failed refusal of a group invitation are worded for people instead of showing the
  raw system text.
- Every `try?` that hid a failure in the message transport and in the rooms now leaves a line in the connection log.
- The tab bar took about half a second to appear when going back from a chat. It is now drawn by Mintzo at the bottom
  of the main screen of each tab, as a floating capsule like the one iOS draws, instead of by the system: the chat opens
  over it and, going back (also with a slow swipe), the bar is already there, behind the chat. Every screen opened from
  a main screen (a chat, the pages of Settings) covers the bar, and the bar steps aside while the search field of Chats
  or Contacts is in use. The bar reacts to the finger like the system one: a lens of glass follows it along the bar and
  the tab it is on when the finger lifts is the one that opens.
- Opening an `xmpp:…?join` link showed the join window with nothing filled in. The window now starts with the address and
  password of the link (and the suggested nickname) instead of filling them in after it appears; with Detailed logging
  on, the diagnostics log records, as lengths only, what the sheet was given and what it showed.
- Links inside a fenced code block (```) were not clickable; they are now, and the code stays as written. Links inside
  `` `monospace` `` spans are covered by tests.
- A chat that opens with a very long message could show a white window or stay blank until a scroll gesture, and a
  chat could jump while a conversation synced or a link preview or a reaction arrived. The chat no longer estimates
  the height of rows it has not drawn: the messages loaded are built with their real height from the start (a very
  long text is laid out in small pieces, cut at line breaks, inside the same bubble), and work that a row used to
  start when it was built (downloading a file, loading a thumbnail, asking for a link preview) now waits until the row
  has been on screen. Link previews already known are drawn at their final size, and a preview still loading keeps the
  room of a finished one when its picture is known. Where a chat with a long message ends up and how its content moves
  are written to the diagnostics log (numbers only).
- The scroll position of a chat was measured without the space the message field takes, so a chat at its end looked
  90 points past it, as if it had scrolled beyond the end, and the logic that keeps the end in view scrolled again after
  every layout change. That could leave empty space under the last message while rows were still being measured. Where
  a chat is placed, its jumps of content, the empty space under the last message and every scroll to the end, with the
  reason, are written to the diagnostics log (numbers only) while Detailed logging is on.
- The chat header could end up aligned to the left. The title is no longer stretched to fill the bar; it keeps its own size
  (with a little room at each side to tap it), so the bar centres it.
- In a reply, the text under the quote started half-way across the bubble when it was narrower than the quote (more so
  when the quote was a long link). The content of a bubble that has a reply quote now lines up on the leading edge under
  it, and only the time stays on the trailing one; the width of the bubble does not change. With Detailed logging on, the
  widths of the quote, the text and the bubble of a reply are written to the diagnostics log (numbers only).
- The share extension said "Nothing to share" for text it could not read. It now tries every representation the system
  offers (and the text the host app gives along with the item), and each failure is written to the extension log without
  the content.
- `xmpp:` links in messages were not clickable (the address was rejected as having a forbidden character in its user
  part). Every link is now first split the way RFC 3986 splits a URI, on the Swift standard library alone, so
  `xmpp:room@host?join` is a scheme and a path and `xmpp:` can never be taken for the user of the address. The forms
  `xmpp://user@host?join`, `xmpp:xmpp:user@host` and a trailing `/` are accepted, hidden control characters in a link
  are ignored, and the link diagnosis (and every tap on a link) now says which step failed, which character was refused
  and where, and the shape of each part, never the text.
- Notes to oneself and OMEMO: a message that cannot be read, and every note written to our own address, now leave a line in
  the connection log (device numbers and counts only): which device wrote it, which devices it was written for, whether
  this device was among them. When another device of ours leaves this one out, the device list and the keys this device
  publishes are checked, and the list is published again if this device is missing from it.
- Tapping an empty part of the header of a chat threw the conversation back to its oldest message (iOS treats a tap on
  the navigation bar as "scroll to top"). The conversation no longer scrolls to the top from the header or the status
  bar.
- Tapping a quote that is a phrase taken from the middle of a message did nothing in some cases. The quoted text is now
  compared ignoring "…", "..." and quotation marks around it, accents, typographic quotes and dashes, no-break spaces
  and invisible characters, and as a last resort ignoring punctuation; when the 500 latest messages do not have it, the
  whole conversation is searched through the full-text index. The quote of a reply whose message is not known by id is
  looked up by its text too. With Detailed logging on, each tap writes a line to the diagnostics log (size and kind of the
  quote, and how it was looked up, never what it said).
- Blue text and icons were hard to read in dark mode (buttons such as "Choose from Contacts", suggested contacts, links,
  toolbar buttons). The accent color has a lighter variant for dark mode, with at least 6:1 contrast on the dark
  backgrounds. Backgrounds that carry white text (outgoing bubbles, unread badges, prominent buttons) keep the darker
  blue, in a separate `BrandFill` color.
- Scrolling a chat was less responsive than before and some areas did not react to the vertical drag, because every
  message carried its own gesture that competed with the scroll view. The reply swipe is now a UIKit recognizer that
  gives up as soon as a drag is not horizontal, and it works over the whole line of a message, not only the bubble.
- The list of rooms of a group service was hard to read in dark mode: rows keep the system label colors instead of the
  accent tint, and the badges have a visible background.
- Tapping a notification after the app had been in the background for a while could show "Database is suspended" and
  leave an empty screen with a spinner. The database is now resumed when the notification is tapped, and an action that
  still meets it suspended is retried.
- The connection status no longer moves the chat list when the app resumes or opens: it is shown in the navigation bar
  (the title reads "Connecting…", "Reconnecting…" or "Offline", next to a spinner or a retry button) instead of above the
  list, and "Connecting…" appears only if it lasts more than a moment.
- Outgoing video calls could end as soon as the contact answered, because some peers refuse an offer whose video section
  has two SSRCs. The video section of an outgoing offer is now sent without retransmission (RTX) streams, and the call
  log records the shape of each offer and answer.
- The share sheet never suggested contacts or groups: the system refuses the donations of a message intent unless the
  app and the share extension declare it in their `NSUserActivityTypes`. Both do now, and the extension log
  (Settings → Diagnostics) records when a donation fails. Suggestions appear once a message has been sent to a
  conversation, and groups are offered with their picture.
- The title of a group no longer falls back for a moment to the name given in its bookmark (often the channel's name)
  when the app opens or resumes: the name a room announces is kept, and a bookmark only names a room that has none.
- With link previews on, the text of a message was aligned to the right over the preview card; it now lines up with the
  card on the left.
- After opening a chat that had unread messages, the last message could drift toward the middle of the screen and leave
  an empty gap under it. The chat now keeps itself at the end whenever it was there when its layout changed, and it
  corrects any empty space under the last message once the scroll view is at rest.
- `xmpp:` links in chats are shown and tapped in more places: inside quotes (written as `>` lines and the box of a
  reply), in `/me` actions, when they follow text without a space (as in `room:xmpp:…` or `[room](xmpp:…)`) and when
  the address carries invisible formatting characters or a soft hyphen. Tapping one while another chat is open now
  works, and so does opening a chat from a notification while a chat is open.

### Security

- Notification previews (the decrypted text of a message on the lock screen) are now off until the user turns them on.
- Room messages remember the occupant id the room gives their sender, and a retraction or a correction from a room
  member is accepted only from the same occupant, not from anyone who took over the nickname.
- The device's own OMEMO identity can no longer be replaced by a second one: it is created only when absent, and a
  database that cannot be read is no longer taken for "no identity yet". A new device on the user's own account is
  trusted at first sight only while none of the account's devices has been verified, as for contacts.
- The share extension refuses files that live inside the app's own container.
- A file link in a message is no longer downloaded when it points to a private, local or numeric address (the account's
  own domain is always allowed) or carries credentials, and an encrypted upload is limited to 25 MB.
- A failed sign-in no longer runs the extra network probes (DNS, TCP and a TLS test that accepted any certificate).
- The connection log is written to the system log as private, and the logs shared from Settings → Diagnostics have
  addresses, hostnames and links replaced by placeholders.
- Release builds: GitHub Actions are pinned to a commit, the Apple intermediate certificates are checked against a
  known hash, the signing key is no longer pre-authorised for `security`, the package plug-in and macro validation
  skips are gone, the shared build cache is only read when its key matches exactly, GRDB is pinned to an exact version
  and the signing identity is no longer printed in the logs. `SECURITY.md` describes the threat model and its limits.

[Unreleased]: https://github.com/vggonz/mintzo/commits/main
