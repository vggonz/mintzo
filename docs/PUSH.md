# Push notifications (prepared, not active)

Mintzo has no push yet. A free Apple ID cannot use the *Push Notifications* capability, so there is no APNs token to
register, and the app is suspended in the background: messages arrive when the app is opened (the connection resumes
through Stream Management and the archive fills the gaps through MAM), and local notifications appear only while the
app runs. This document lists what changes the day a paid developer account is available.

## How push works for XMPP (XEP-0357)

```
 iPhone ──APNs token──▶ Mintzo ──<enable/> IQ──▶ XMPP server ──publish──▶ app server (fpush) ──▶ APNs ──▶ iPhone
```

1. The app asks iOS for a device token (`UIApplication.registerForRemoteNotifications`).
2. It sends the XMPP server an `<enable xmlns='urn:xmpp:push:0' jid='APP-SERVER-JID' node='…'>` request naming the push
   app server and carrying the token (and a shared secret) in the node and publish options.
3. When a message arrives for an offline or inactive client, the server publishes a notification to that app server.
4. The app server forwards a **silent** push (`content-available`) or a visible one to APNs.
5. iOS wakes the app (or its notification service extension), which reconnects, fetches what is new and shows a
   notification.

The server being used (a Snikket, that is Prosody) advertises `urn:xmpp:push:0` plus the `tigase:push:*` features (encrypted
and filtered pushes, originally defined by Tigase and implemented by Prosody's `mod_cloud_notify_extensions`, which
Snikket enables together with `mod_push2`), so the server side of step 3 exists. Settings → Server features shows the
`Push` row.

## What is needed

| Piece | Where | Notes |
|---|---|---|
| Paid Apple Developer Program account | Apple | Needed for APNs and for the capabilities below |
| APNs credential | Apple → app server | Tied to the team and the bundle ID, so only the app's publisher can push to it. fpush's README configures a `.p12` certificate plus the bundle ID as topic (Apple's `.p8` key is the alternative; check which one the fpush version in use accepts) |
| App server | One per app, run by its publisher | [fpush](https://github.com/monal-im/fpush) (monal-im): XEP-0114 component, APNs and FCM modules. See "Who runs the app server" below |
| `aps-environment` entitlement | `project.yml` | `development` for sideloaded builds, `production` for TestFlight/App Store |
| Enable/disable IQs | `MintzoXMPP` | Martin has a XEP-0357 module (`PushNotificationsModule`); wire it to the token callbacks and send `<disable/>` on sign-out |
| Server-side XMPP configuration | Server | Prosody (Snikket): `mod_cloud_notify` and `mod_cloud_notify_extensions` are already enabled; the app server is added as a component (see below) |

## Who runs the app server

The app server is **per app, not per XMPP server**. The user's own server only publishes to whatever push JID the app
put in `<enable/>`, over normal server-to-server (s2s) federation, so one app server serves users of any server that
supports XEP-0357. It cannot be shared between apps, because APNs only delivers to the bundle ID of the credential's
owner: Mintzo cannot reuse the push service of another client.

Other clients do the same, each with its own service:

- Conversations: its own app server, [p2](https://codeberg.org/iNPUTmice/p2) (FCM), at `p2.siacs.eu`.
- Snikket: a push service operated by the Snikket developers (`push-ios.snikket.net` for the iOS app).
- Monal: the authors of fpush; they run it with their own Apple credentials.

For Mintzo that means **one** fpush instance under a domain of its own (for example `push.example.org`), with:

- a DNS record, a valid TLS certificate and an open s2s port (5269, or another one published through an SRV record) for
  that domain, so that every user's server can reach it;
- fpush connected as an XEP-0114 component to an XMPP server that handles those s2s connections (the component link is
  not encrypted: same host or a private network such as WireGuard).

### Layouts with a Snikket server (nothing here has been tried yet)

Snikket's Prosody already owns the s2s port (5269) and runs with host networking. Two layouts avoid a port clash:

1. **Component inside the Snikket Prosody (preferred).** Snikket includes `/snikket/prosody/*.cfg.lua` at the end of its
   config (`SNIKKET_TWEAK_EXTRA_CONFIG`). A file there declares the external component, which needs no global option:

   ```lua
   Component "push.chat.example.org"
       component_secret = "a long random secret"
   ```

   Prosody accepts XEP-0114 components on port 5347, by default only on `127.0.0.1`. Because the Snikket containers use
   host networking, an fpush container with `network_mode: host` (or fpush on the host) reaches it on localhost and the
   unencrypted component link never leaves the machine. Remote servers reach the component through the existing 5269.
   Needs a DNS record for `push.chat.example.org` and a **certificate that covers it**: Snikket's certificate is set up
   for its domain and the `groups.` and `share.` subdomains, and Snikket sets `s2s_secure_auth = true`.
   `SNIKKET_CERTBOT_OPTIONS` may allow an extra name, but that is unverified and Snikket warns that such tweaks can break
   a setup.
2. **Dedicated Prosody on another s2s port.** A second small stack (fpush plus a minimal Prosody with the same single
   `Component` entry) on its own domain, listening on a free port such as 5270, published with an
   `_xmpp-server._tcp` SRV record (`0 5 5270 host.example.org.`) and a router/firewall rule for that port. Its certificate
   can be issued with a DNS-01 challenge, so it does not depend on Snikket's web server. A second machine or IP works too.

Snikket's *Limited* role (`prosody:restricted` in its config; meant for guest or child accounts) cannot talk to other
servers, and its docs warn that such accounts may have trouble with non-Snikket apps that use push, because the
restriction also blocks the app's own push service. Snikket works around this for its own apps with
`isolate_except_domains = { "push.snikket.net", "push-ios.snikket.net" }`; a Limited account would need our push domain
added to that list (how to do it from the extra config files is not verified). Normal and admin accounts are not affected.

If the server in use does not advertise `urn:xmpp:push:0`, there is no push for that account whatever the app does.

## What changes in the app

1. **Entitlements and capability:** add `aps-environment`; the bundle ID `com.denibol.mintzo` must be registered with the
   Push Notifications capability.
2. **Token and enable:** `AppDelegate` callbacks for the token; the session enables push after authentication and when the
   token changes, and disables it on sign-out. Keep the feature behind a switch in Settings so it can be turned off.
3. **Silent push handling:** `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` reconnects, catches up
   through MAM and calls the handler within the time iOS allows (about 30 s). `BackgroundGrace` already provides the
   "stay connected briefly" part.
4. **Encrypted messages in the notification:** a notification service extension cannot read OMEMO without the same
   database and keys as the app, so it needs an **App Group** (the database path is built in one place,
   `AppLaunch.databaseURL()`, and the attachments directory next to it; moving both to the group container is a path
   change plus a one-time copy) and a **Keychain access group** for the account password. Until then the push can only
   say "new message" and the app decrypts when it opens.
5. **Calls:** incoming calls need **PushKit (VoIP) pushes** to ring with the app closed. fpush does not send VoIP pushes,
   so this needs its own path (a JMI `<propose/>` reaching the server must trigger a VoIP push). Until then calls ring
   only while the app runs.
6. **Privacy:** prefer pushes without message content (`tigase:push:filter:*` and the encrypted variants help); the app
   server sees who is being notified and when.

## Moving from a free to a paid account (checklist)

- Create the App IDs again under the paid team (the bundle ID may stay the same if it is free in that team).
- Add the entitlements above (push, App Group, Keychain access group) and regenerate the project with XcodeGen.
- Move the database to the App Group container on first launch (copy, verify, delete the old file).
- Replace the unsigned-IPA + SideStore flow with signed archives: App Store Connect API key in GitHub secrets, `xcodebuild
  archive` + `-exportArchive`, upload to TestFlight.
- Revisit the licence: Martin is AGPL-3.0 and its OMEMO and Signal libraries GPL-3.0. A private build for yourself has
  no obligation; distributing the app through TestFlight or the App Store requires publishing the source under a
  compatible licence.
