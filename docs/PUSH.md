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

### Layouts with a Snikket server

Snikket's Prosody already owns the s2s port (5269) and runs with host networking. Two layouts avoid a port clash:

1. **Component inside the Snikket Prosody (preferred; verified in a lab, see the dry run below).** Snikket includes
   `/snikket/prosody/*.cfg.lua` at the end of its config (`SNIKKET_TWEAK_EXTRA_CONFIG`). A file there declares the
   external component, which needs no global option ([`push.cfg.lua`](../scripts/push-check/push.cfg.lua)):

   ```lua
   Component ("push."..ENV_SNIKKET_DOMAIN)
       component_secret = FileLine("/snikket/prosody/push-component-secret")
   ```

   Prosody accepts XEP-0114 components on port 5347, by default only on `127.0.0.1`. Because the Snikket containers use
   host networking, an fpush container with `network_mode: host` (or fpush on the host) reaches it on localhost and the
   unencrypted component link never leaves the machine.
   For the users **of that same server** no DNS record or certificate is needed: the push component is one more local
   host of the Prosody and the publication is routed internally. Prosody only prints
   `No certificate for host push.… found` and falls back to the certificate of the main domain.
   Users of **other servers** would need `push.chat.example.org` reachable over s2s: a DNS record and a certificate that
   covers the name (Snikket's covers its domain and the `groups.` and `share.` subdomains, and it sets
   `s2s_secure_auth = true`). See "Users of other servers" below; that part has not been tried.
2. **Dedicated Prosody on another s2s port.** A second small stack (fpush plus a minimal Prosody with the same single
   `Component` entry) on its own domain, listening on a free port such as 5270, published with an
   `_xmpp-server._tcp` SRV record (`0 5 5270 host.example.org.`) and a router/firewall rule for that port. Its certificate
   can be issued with a DNS-01 challenge, so it does not depend on Snikket's web server. A second machine or IP works too.

Snikket's *Limited* role (`prosody:restricted` in its config; meant for guest or child accounts) cannot talk to other
servers, and its docs warn that such accounts may have trouble with non-Snikket apps that use push, because the
restriction also blocks the app's own push service. Snikket works around this for its own apps with
`isolate_except_domains = { "push.snikket.net", "push-ios.snikket.net" }`. With layout 1 that is not needed: in the lab a
Limited account registered and received pushes through the local component with no change to that list.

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

## Final setup on a Snikket server (once there is a paid account)

Nothing new has to be opened on the router for the users of the same server: the component link (port 5347) is
unencrypted and only listens on `127.0.0.1`, and fpush's own traffic to APNs is outbound (HTTPS/HTTP2 to
`api.push.apple.com`). **Never forward 5347.**

1. **APNs credential (Linux is enough).** In the Apple developer portal register the App ID `com.denibol.mintzo` with
   Push Notifications, then create an *Apple Push Notification service SSL (Sandbox & Production)* certificate for it
   using a CSR made with `openssl req -new -newkey rsa:2048 -nodes -keyout apns.key -out apns.csr`. Convert the downloaded
   file with `openssl x509 -inform der -in aps.cer -out aps.pem` and
   `openssl pkcs12 -export -inkey apns.key -in aps.pem -out apns.p12`. The certificate expires after a year. `topic` must
   be the bundle ID of the **signed** app, so check it against the build that is actually installed (the SideStore flow
   may rewrite the bundle ID).
2. **Prosody side** (as in the dry run): `push-component-secret` and `push.cfg.lua` in `snikket_data/prosody/`, then
   `docker compose restart snikket_server`.
3. **fpush container.** Copy [`deploy/fpush/`](../deploy/fpush) next to the Snikket compose file as `./fpush`. The
   `Dockerfile` builds fpush from a pinned commit (the upstream one needs Nix); the compose fragment
   ([`docker-compose.fpush.yml`](../deploy/fpush/docker-compose.fpush.yml)) adds the service with `network_mode: host`.
   Put `settings.json` (from [`settings.example.json`](../deploy/fpush/settings.example.json): component secret, `.p12`
   path and password, `topic`, `environment`) and `apns.p12` in `./fpush/config`, owned by uid 10001 with mode 600, and run
   `docker compose up -d --build fpush`. Use `"environment": "sandbox"` for development-signed builds and `"production"`
   for TestFlight/App Store. Tested without APNs: the image builds, runs as non-root, reads the config and keeps
   reconnecting to the component port until Prosody is up, so start order does not matter.
4. **Check.** `docker compose logs fpush` must show the component authenticated, and Prosody
   `External component successfully authenticated`.

### Users of other servers (not needed for accounts on this server)

Only people whose Mintzo account lives on **another** server need this: their server must reach `push.<domain>` over s2s.

- **DNS:** an `A`/`AAAA` record (or a `CNAME` to the main domain) for `push.<domain>`; s2s port 5269 is already forwarded
  for Snikket. No SRV record is needed while the default port is used.
- **Certificate.** Snikket's certificate manager (`certbot.cron` in `snikket-im/snikket-cert-manager`) runs
  `certbot certonly --webroot … ${SNIKKET_CERTBOT_OPTIONS-} … --expand --domain <domain> --domain share.<domain>
  --domain groups.<domain>`. Two ways to cover `push.<domain>` (neither tried):
  - *Per-host certificate in the component* (safer): issue a certificate for `push.<domain>` alone (for example DNS-01,
    so it does not depend on Snikket's web proxy) and point the component at it in `push.cfg.lua` with
    `ssl = { key = "…", certificate = "…" }`. A failure in it cannot affect the main certificate; renewal and a Prosody
    reload are manual or scripted.
  - *Extend Snikket's certificate:* `SNIKKET_CERTBOT_OPTIONS="--cert-name <domain> --domain push.<domain>"` in
    `snikket.conf`. `--cert-name` is needed because certbot would otherwise name the certificate after the first domain
    it sees. The HTTP-01 challenge for `push.<domain>` must succeed through Snikket's proxy (unverified), and if it does
    not, renewal of the **main** certificate fails too.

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
