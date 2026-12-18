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

### Where the component lives

Mintzo is meant to be published, so its users come with their own servers and the app server is a **public service**.
It runs in a **dedicated stack on a domain of its own** ([`deploy/push-server/`](../deploy/push-server), see "Public push
service" below), not inside someone's personal Prosody or Snikket: its availability does not depend on a home server,
its certificate has its own lifecycle (Snikket's certificate manager issues only for the main domain plus `groups.` and
`share.`; extending it ties the push name to the renewal of the main certificate) and the s2s port 5269 of a Snikket host
is already taken. The user's own Snikket account then uses that same public push domain, like everyone else.

An alternative, a component inside the Snikket Prosody, is what the dry run below uses to check the server side without any
extra DNS, certificate or port. It only serves accounts of that same server:

**Component inside the Snikket Prosody (dry run and private use; verified in a lab).** Snikket includes
`/snikket/prosody/*.cfg.lua` at the end of its config (`SNIKKET_TWEAK_EXTRA_CONFIG`). A file there declares the
external component, which needs no global option ([`push.cfg.lua`](../scripts/push-check/push.cfg.lua)):

```lua
Component ("push."..ENV_SNIKKET_DOMAIN)
    component_secret = FileLine("/snikket/prosody/push-component-secret")
```

Prosody accepts XEP-0114 components on port 5347, by default only on `127.0.0.1`. Because the Snikket containers use
host networking, an fpush container with `network_mode: host` (or fpush on the host) reaches it on localhost and the
unencrypted component link never leaves the machine. For the users **of that same server** no DNS record or certificate
is needed: the push component is one more local host of the Prosody and the publication is routed internally. Prosody
only prints `No certificate for host push.… found` and falls back to the certificate of the main domain.

Snikket's *Limited* role (`prosody:restricted` in its config; meant for guest or child accounts) cannot talk to other
servers, and its docs warn that such accounts may have trouble with non-Snikket apps that use push, because the
restriction also blocks the app's own push service. Snikket works around this for its own apps with
`isolate_except_domains = { "push.snikket.net", "push-ios.snikket.net" }`. With the in-Prosody component that is not
needed: in the lab a Limited account registered and received pushes through the local component with no change to that
list. With the public service the push domain is a foreign server, so the operator would have to add it to that list for
Limited accounts (not tried).

If the server in use does not advertise `urn:xmpp:push:0`, there is no push for that account whatever the app does.

## Dry run on a Snikket server (no Apple account needed)

Everything up to the call to APNs can be checked before paying for a developer account, using the helpers in
[`scripts/push-check/`](../scripts/push-check). The fake token and the `pushModule` value are made up; only the APNs
call at the end is missing.

1. **Component.** In `snikket_data/prosody/` (the volume mounted at `/snikket` in the compose file) create
   `push-component-secret` (`openssl rand -hex 24 > push-component-secret`) and copy `push.cfg.lua` next to it, then
   restart the server container. The log must show `Activated service 'component' on [127.0.0.1]:5347`.
2. **Stand-in app server.** `component_stub.py --domain push.<domain> --secret-file <path to the secret>` connects as the
   component, logs each publication and answers it. Prosody logs `External component successfully authenticated`.
3. **Simulated device.** With two throwaway accounts (an invite from `create-invite` each), `client.py enable` registers
   a fake token on the first one and disconnects it, and `client.py send` sends it a message from the second one. The
   stub must print one `PUSH from <domain> node=…` with the `pushModule` it was enabled with. Passwords are typed on the
   terminal and only sent to the XMPP server.
4. **Real fpush without APNs.** Stop the stub and run fpush with its built-in demo module instead
   (`cargo build --release`, then `RUST_LOG=info fpush settings.json`):

   ```json
   {
       "component": {
           "componentHostname": "push.chat.example.org",
           "componentKey": "<the secret>",
           "serverHostname": "127.0.0.1",
           "serverPort": 5347
       },
       "pushModules": {
           "demo": { "type": "demo", "is_default_module": true }
       },
       "timeout": { "xmppconnectionError": "20s" }
   }
   ```

   Repeat the enable/send step with `--module demo`; fpush logs `Selected push_module demo …` and
   `demo: Send push message to token …`.

Results of this dry run in a lab (`snikket/snikket-server:dev`, Prosody trunk, same extra-config mechanism, host-style
loopback component link, fpush at `9c69814`):

- The component is accepted and the server publishes to it for an offline account, with the token as `node` and the
  `pushModule` of the registration in `publish-options`. Payload: message count and a placeholder body
  (`New Message!`), no sender and no message text.
- fpush answers the publication with an IQ result. An unknown `pushModule` gets `bad-request` back.
- A Limited account works the same way, and no certificate for the push domain was needed.
- **fpush ignores tokens shorter than 64 or longer than 512 characters** when its rate limit is enabled (the default),
  logging `Ignoring push request … due to ratelimit`. APNs tokens are normally 64 hex characters (Apple allows longer
  ones), so Mintzo must send the hex-encoded token as the node.

Not covered: delivery by APNs (needs the `.p12` certificate, the bundle ID as topic and `sandbox` or `production`), the
app waking up, and users of other servers reaching the component over s2s.

## Public push service (once there is a paid account)

Users of any XMPP server must be able to reach the app server, so it is a public service run by the app's publisher, as
Monal, Conversations (p2) and Snikket do for their apps:

```
 any user's server ──s2s :5269──▶ push.<domain>: Prosody (one component, no users) ──component link──▶ fpush ──▶ APNs
```

[`deploy/push-server/`](../deploy/push-server) is that stack: the official `prosodyim/prosody` image configured with a
single component and nothing else ([`prosody.cfg.lua`](../deploy/push-server/prosody.cfg.lua): no client or web
listeners, nothing stored on disk), and the fpush image from [`deploy/fpush/`](../deploy/fpush) (built from a pinned
commit; the upstream Dockerfile needs Nix). Only the s2s port is published. The component port 5347 stays on the
internal Docker network: the link is unencrypted, so **never forward 5347**. fpush only makes outbound connections to
Apple (`api.push.apple.com`).

Decisions to make once:

- **Domain.** Pick one to keep for good. Every user's server stores it in the push registration. The app re-sends
  `<enable/>` on each connection, so a later change recovers by itself, but only for users who update the app.
- **Host.** A small VPS suits it better than a home server (public s2s port, stable address, uptime) and the load is
  tiny. On a machine whose 5269 is taken (for example by a Snikket), set `S2S_PORT` to another port, publish
  `_xmpp-server._tcp.push.<domain>. 0 5 <port> <host>.` in DNS and open that port. Remote servers follow SRV records.
- **Certificate.** One for the push name alone, issued with certbot (standalone on port 80, or DNS-01), so a failure never
  touches anything else. [`certbot-deploy-hook.sh`](../deploy/push-server/certbot-deploy-hook.sh) copies it where the
  Prosody container reads it and reloads Prosody on every renewal.

Steps:

1. **DNS** `A`/`AAAA` for `push.<domain>` (plus the SRV record above if the port is not 5269). Open the s2s port inbound.
2. **Certificate:**
   `certbot certonly --standalone -d push.<domain> --deploy-hook "$PWD/deploy/push-server/certbot-deploy-hook.sh"`
   (run as root, from the repository root), which fills `deploy/push-server/certs/`.
3. **Configuration** in `deploy/push-server/`: copy `.env.example` to `.env` and set `PUSH_DOMAIN`; put a random secret
   in `secrets/component-secret` (`openssl rand -hex 24`, mode 644, it only protects the internal link); create
   `fpush-config/` with `settings.json` and `apns.p12` (owned by uid 10001, mode 600). Start from
   [`settings.example.json`](../deploy/push-server/settings.example.json), which already has `"serverHostname": "prosody."`
   (the trailing dot makes fpush's resolver skip the host's DNS search domains, which broke the bare name `prosody` in the
   lab); set `"componentHostname"` to `PUSH_DOMAIN` and `componentKey` to the secret.
4. **APNs credential** (Linux is enough). In the Apple developer portal register the App ID `com.denibol.mintzo` with Push
   Notifications, then create an *Apple Push Notification service SSL (Sandbox & Production)* certificate for it using a
   CSR made with `openssl req -new -newkey rsa:2048 -nodes -keyout apns.key -out apns.csr`. Convert the downloaded file
   with `openssl x509 -inform der -in aps.cer -out aps.pem` and
   `openssl pkcs12 -export -inkey apns.key -in aps.pem -out apns.p12`. `topic` must be the bundle ID of the **signed**
   app (the SideStore flow may rewrite it). Use `"environment": "sandbox"` for development-signed builds and
   `"production"` for TestFlight/App Store.
5. `docker compose up -d --build` in `deploy/push-server/`, then check `docker compose logs`: Prosody
   `External component successfully authenticated` and fpush connected.

The same stack can also serve a Snikket's own users, which then reach it over s2s like everyone else; the component
inside Snikket's Prosody is not needed.

### Lab results

Checked in Docker with two Prosody 13.0 servers (a user's server `remote.lab` and the push stack `push.example.lab`),
self-signed certificates, fpush's demo module and `client.py` as the device:

- A user's server reached the push domain over s2s (TLS 1.3, dialback because the certificates were self-signed) and
  published the notification. fpush logged `demo: Send push message to token …` and the IQ result came back to the user's
  server, which therefore keeps the registration alive.
- The component's own certificate (`ssl` inside the `Component` block) is the one presented to other servers for that
  name, and `prosodyctl reload --force` inside the container makes Prosody serve a renewed file (the `--force` is needed
  because the image refuses `reload` otherwise).
- Needed in the config, found the hard way: the `tls` module (without it servers get `unsupported-stanza-type` on
  STARTTLS) and a placeholder `VirtualHost` (Prosody refuses to start with only a component).
- Only the s2s port is published; the component port is not reachable from the host.
- Lab pitfalls, not production ones: Prosody's resolver (libunbound) treats `.test` as non-existent and does not read
  `/etc/hosts`, so the lab uses `.lab` names and forwards DNS to Docker's resolver.

Not verified: real DNS and SRV records, a Let's Encrypt certificate, servers that enforce certificate validation on s2s,
APNs delivery, the app waking up, and arm64 hosts.

### Running it

- **APNs certificate** expires after a year. When it does, push stops for every user without any visible error on the
  XMPP side: set a reminder.
- **Rate limit.** fpush's default is one push per token every 20 seconds and drops tokens shorter than 64 characters.
- **Privacy.** For each push the app server sees the user's server domain, the device token and the time. The payload
  only carries a counter and a placeholder, never the message text. Whether the user's own address also appears depends
  on the user's server. The App Store listing needs a privacy policy that says so.
- **Who gets push.** Only accounts on servers that advertise `urn:xmpp:push:0` and can reach the push domain over s2s:
  servers without push support, and Snikket *Limited* accounts unless their operator allows the domain.
- **Self-hosting.** The push domain should be one build-time constant in the app (a single place, overridable) so a
  fork can point to its own service.

## What changes in the app

1. **Entitlements and capability:** add `aps-environment`; the bundle ID `com.denibol.mintzo` must be registered with the
   Push Notifications capability.
2. **Token and enable:** `AppDelegate` callbacks for the token; the session sends `<enable/>` on **every** connection once
   authenticated, when the server advertises `urn:xmpp:push:0` (push JID = the public push domain, a single constant;
   `node` = the 64-hex APNs token, because fpush ignores shorter ones; `pushModule` = the fpush module name), and
   `<disable/>` on sign-out. Sending it every time also covers servers that forget registrations (Snikket only restores
   them by SASL2 `client_id`, which Mintzo's SASL1 login does not provide). Keep the feature behind a switch in Settings.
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
