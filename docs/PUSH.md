# Push notifications

Mintzo registers for push notifications (XEP-0357) when it is built with the `aps-environment` entitlement, that is,
when it is signed with a paid Apple Developer account (the `push` input of the TestFlight workflow). A build signed
with a free Apple ID (the SideStore flow) cannot use the *Push Notifications* capability: iOS refuses to issue a token,
Settings → Notifications says push is unavailable, and the app behaves as before: it is suspended in the background,
messages arrive when it is opened (the connection resumes through Stream Management and the archive fills the gaps
through MAM), and local notifications appear only while the app runs.

The alert a push produces is generic ("New Message"): fpush sends no sender or text. Builds with the notification service
extension rewrite it on the phone (see "The notification service extension").

## How push works for XMPP (XEP-0357)

```
 iPhone ──APNs token──▶ Mintzo ──<enable/> IQ──▶ XMPP server ──publish──▶ app server (fpush) ──▶ APNs ──▶ iPhone
```

1. The app asks iOS for a device token (`UIApplication.registerForRemoteNotifications`).
2. It sends the XMPP server an `<enable xmlns='urn:xmpp:push:0' jid='APP-SERVER-JID' node='…'>` request naming the push
   app server and carrying the token as the node. No publish options are sent: fpush rejects any field other than
   `pushModule`, and with none it uses its default module.
3. When a message arrives for an offline or inactive client, the server publishes a notification to that app server.
4. The app server forwards it to APNs. fpush sends a **visible** alert with a generic text (no sender, no message).
5. iOS shows the alert. Opening the app reconnects it, and the archive (MAM) fills in what arrived meanwhile.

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
| `aps-environment` entitlement | `release/Mintzo.entitlements` | Added by the TestFlight workflow when `push` is on; `development` there becomes `production` on export. `project.yml` has no entitlements, so sideloaded builds stay installable with a free account |
| Enable/disable IQs | `MintzoXMPP` (`XMPPAccountSession+Push.swift`) | Martin's `PushNotificationsModule`; the decisions live in `MintzoCore` (`PushSync`), tested on Linux |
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

Mintzo is meant to be published, so its users come with their own servers and the app server is a **public service**: its
domain has to be reachable over s2s by any server. That does not need a machine of its own. Two layouts work on the host
that already runs a Snikket, and both are covered below ("Public push service"):

| | A. Inside the Snikket's Prosody | B. Dedicated stack ([`deploy/push-server/`](../deploy/push-server)) |
|---|---|---|
| Extra machine, port or SRV record | None: the s2s port 5269 Snikket already serves handles it | Another s2s port plus an SRV record on a host whose 5269 is taken, or a second IP |
| Moving parts | One config file, one certificate, fpush | A second Prosody, fpush, a certificate |
| Servers that can use it | Those with a valid s2s certificate: Snikket sets `s2s_secure_auth = true` for every host (see below) | Also servers that only offer dialback (`s2s_secure_auth = false`) |
| Coupling | Push stops while the Snikket is down or being upgraded | Independent of the Snikket |
| Verified in a lab | Remote server with strict TLS → component in Snikket → stub app server, certificate renewal with reload | Remote server → component-only Prosody → fpush, certificate renewal with reload |

If the host already runs a Snikket, A is the simplest. B is the choice when the service should outlive that server or
move elsewhere later: the push domain is stored in every user's server, so it should be one that stays. The user's own
Snikket account then uses the same public push domain, like everyone else.

**What "dialback" means here.** When another server connects over s2s it has to prove it owns its domain. Normally it
presents a TLS certificate valid for that domain. A server without one (self-signed certificate, a certificate for
another name, no TLS) can fall back to *Server Dialback* (XEP-0220): the receiving server asks the server that DNS
returns for that domain whether the connection is really its own. Snikket refuses the fallback, so such servers cannot
federate with a Snikket at all; in practice they are home labs or neglected servers, since any server with a Let's
Encrypt certificate is fine. Layout B allows dialback and A does not, which is the only difference in who can use the
service.

The component inside the Snikket Prosody is also what the dry run below uses to check the server side without any extra
DNS, certificate or port (it then only serves accounts of that same server):

**Component inside the Snikket Prosody (verified in a lab).** Snikket includes
`/snikket/prosody/*.cfg.lua` at the end of its config (`SNIKKET_TWEAK_EXTRA_CONFIG`). A file there declares the
external component, which needs no global option ([`push.cfg.lua`](../scripts/push-check/push.cfg.lua) for the dry run,
[`deploy/fpush/push.cfg.lua`](../deploy/fpush/push.cfg.lua) for the public service, the same content):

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
`isolate_except_domains = { "push.snikket.net", "push-ios.snikket.net" }`. With the component inside the Snikket's own
Prosody (layout A) that is not needed: in the lab a Limited account registered and received pushes through the local
component with no change to that list. With a dedicated stack (layout B) the push domain is a foreign server, so the
operator would have to add it to that list for Limited accounts (not tried).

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

Not covered here: delivery by APNs (needs the `.p12` certificate, the bundle ID as topic and `sandbox` or `production`) and
the app waking up. Users of other servers reaching the component over s2s are covered in the lab results of "Public push
service" below.

## Public push service (once there is a paid account)

Users of any XMPP server must be able to reach the app server, so it is a public service run by the app's publisher, as
Monal, Conversations (p2) and Snikket do for their apps:

```
 any user's server ──s2s :5269──▶ push.<domain>: a Prosody with one component ──component link──▶ fpush ──▶ APNs
```

The Prosody is either the Snikket's own (layout A) or a minimal dedicated one (layout B,
[`deploy/push-server/`](../deploy/push-server)). Both use the fpush image from [`deploy/fpush/`](../deploy/fpush), built
from a pinned commit because the upstream Dockerfile needs Nix. The component port 5347 is never published: the link is
unencrypted, so **never forward 5347**. fpush only makes outbound connections to Apple (`api.push.apple.com`).

Decided once, whatever the layout:

- **Domain.** `push.<snikket domain>` in layout A; pick one to keep for good in layout B. Every user's server stores it
  in the push registration. The app re-sends `<enable/>` on each connection, so a later change recovers by itself, but
  only for users who update the app.
- **Certificate.** In layout A the best fit is to add `push.<domain>` as one more name of the certificate Snikket's own
  certificate manager already issues and renews (step 2 below); the alternative is a separate certbot certificate for
  that name alone with a deploy hook, which keeps its renewals apart from Snikket's. Layout B has its own certificate
  and hook.
- **APNs credential** (Linux is enough; it is configured in the developer portal, not in App Store Connect). In
  developer.apple.com/account → Certificates, IDs & Profiles → Identifiers, open `com.denibol.mintzo`, tick *Push
  Notifications* and save. Then, under Certificates → **+**, create an *Apple Push Notification service SSL (Sandbox &
  Production)* certificate for that App ID, uploading a CSR made with
  `openssl req -new -newkey rsa:2048 -nodes -keyout apns.key -out apns.csr -subj "/CN=Mintzo APNs"`. Convert the downloaded file
  with `openssl x509 -inform der -in aps.cer -out aps.pem` and
  `openssl pkcs12 -export -inkey apns.key -in aps.pem -out apns.p12` (a `.p12` made by OpenSSL 3.5 opens fine with the
  OpenSSL 3.0 in fpush's image). Keep `apns.key` and `apns.p12` private and out of git. fpush's `topic` must be the
  bundle ID of the **signed** app (the SideStore flow may rewrite it). Use `"environment": "sandbox"` for
  development-signed builds and `"production"` for TestFlight/App Store. The certificate lasts one year.

### Layout A: inside the Snikket's Prosody

No extra machine, port or SRV record: other servers reach `push.<domain>` on the s2s port Snikket already serves, as they
do `groups.<domain>`.

1. **DNS.** An `A`/`AAAA` record for `push.<domain>` with the same address as the Snikket's. Port 5269 is already open.
2. **Certificate**, before touching Prosody. Two ways; the first needs the least:

   **2a. As a fourth name of Snikket's own certificate (recommended, verified in a lab).** Snikket's certificate manager
   (`snikket_certs`) runs `certbot certonly --webroot` daily for `<domain>`, `share.<domain>` and `groups.<domain>` and
   appends whatever is in `SNIKKET_CERTBOT_OPTIONS`; it is read from the container's environment, so `snikket.conf` is
   the place (unquoted, spaces are fine):

   ```
   SNIKKET_CERTBOT_OPTIONS=--cert-name <domain> --domain push.<domain>
   ```

   `--cert-name` pins the existing certificate, which certbot then expands (the script already passes `--expand`). After
   `docker compose up -d --force-recreate snikket_certs` check that `snikket_data/letsencrypt/live/<domain>/cert.pem` lists the four names
   (`openssl x509 -noout -ext subjectAltName`). Prosody needs nothing else: it finds the certificate for the component by
   name, as for `groups.`, and Snikket's own daily job (`/etc/cron.daily/refresh-certs` in the server container, the one
   that already handles every renewal) reloads it. In the lab a forced renewal reached the component after that job with
   no restart.

   Two things to know:

   - **The challenge for `push.<domain>` must be answered by whatever sits in front on port 80.** Snikket's own web
     proxy only serves `/.well-known/acme-challenge` for its three names and answers `404` for any other host, so it is
     not enough to forward the new name to it. Serve the directory `snikket_certs` writes to (`./acme_challenges` next to
     the compose file, mounted as `/var/www/.well-known/acme-challenge`) for that name, for example with nginx:

     ```nginx
     server {
         listen 80;
         listen [::]:80;
         server_name push.chat.example.org;
         location /.well-known/acme-challenge/ { alias /srv/snikket/acme_challenges/; }
         location / { return 404; }
     }
     ```

     The nginx user needs read access to that directory. Nothing else is served on that name: the s2s traffic goes
     straight to 5269.
   - **The names share one certificate, so they share its renewal.** If `push.<domain>` ever fails the challenge (record
     removed, nginx block lost), certbot refuses the whole renewal. The existing certificate stays untouched and Snikket
     leaves a `has-errors` marker in `snikket_data/letsencrypt`, but chat, groups and share would run out of certificate
     when it expires (certbot renews 30 days ahead). Remove the option again if the push service is dropped. The option
     is read from the image's script, not from a documented interface, so re-check it after big Snikket updates.

   **If the certificate does not get the fourth name.** Work through these in order:

   1. The option reaches the container only when it is *recreated*: `docker compose restart snikket_certs` keeps the old
      environment (this is what went wrong on the real server). Run
      `docker compose up -d --force-recreate snikket_certs` and check
      `docker exec snikket-certs env | grep SNIKKET_CERTBOT_OPTIONS`. A forced run that prints only
      `Certificate not yet due for renewal` means certbot never saw the extra name (with it, certbot says `Renewing an
      existing certificate for push.<domain> and 3 more domains`): the variable is missing from the container, or was
      added to a different `snikket.conf` than the one the compose file reads.
   2. The job runs once a day through anacron (at container start and then hourly checks), so a restart of the same
      container on the same day may do nothing. Force it:
      `docker exec snikket-certs /etc/cron.daily/certbot`; its output is certbot's own. Do not loop it: Let's Encrypt
      allows 5 failed validations per name per hour.
   3. Why it failed: `docker exec snikket-certs cat /var/log/letsencrypt/errors.log` (the CA's per-name error detail),
      `docker exec snikket-certs tail -80 /var/log/letsencrypt/letsencrypt.log`, and the marker
      `snikket_data/letsencrypt/has-errors`. A previous run's log is kept as `letsencrypt.log.old`.
   4. For a challenge error, put a file in the challenge directory and fetch it **from outside the LAN** (mobile data),
      since Let's Encrypt validates from the Internet: `echo probe > acme_challenges/probe`, then
      `curl -i http://push.<domain>/.well-known/acme-challenge/probe` must return `200` and `probe`. A `404` means the
      front web server does not serve that directory for that name; a redirect to `https` means the challenge location
      sits behind a catch-all redirect; a timeout means DNS or the port forward. A stray `AAAA` record that points
      nowhere also fails validation, because Let's Encrypt prefers IPv6.
   5. `docker exec snikket-certs certbot certificates --config-dir /snikket/letsencrypt` lists each certificate with
      its names. Once it shows four, load it with `docker exec snikket /etc/cron.daily/refresh-certs`.

   **2b. As a separate certificate** with your own certbot, when the push name should not be coupled to Snikket's
   certificate (the authenticator that already works for you, for example the nginx webroot):

   ```sh
   SNIKKET_DIR=/srv/snikket certbot certonly <your usual authenticator> -d push.<domain> \
       --deploy-hook /path/to/mintzo/deploy/fpush/certbot-deploy-hook.sh
   ```

   [`certbot-deploy-hook.sh`](../deploy/fpush/certbot-deploy-hook.sh) installs `fullchain.pem` and `privkey.pem` under
   `<snikket_data>/prosody/push-cert/` with the owner of `snikket_data` (the user Snikket's Prosody runs as inside the
   container) and runs `prosodyctl --root reload` in the `snikket` container, with a restart as fallback. Give the hook
   `SNIKKET_DIR` through the environment certbot runs in, for example
   `--deploy-hook "env SNIKKET_DIR=/srv/snikket /path/to/certbot-deploy-hook.sh"`; the hook given at issuance is stored in
   the renewal configuration, so it only runs for this certificate. This variant uses
   [`push-own-cert.cfg.lua`](../deploy/fpush/push-own-cert.cfg.lua) in the next step.
3. **Prosody.** In `<snikket_data>/prosody/` create `push-component-secret` (`openssl rand -hex 24 >
   push-component-secret`) and copy [`deploy/fpush/push.cfg.lua`](../deploy/fpush/push.cfg.lua) there (for 2b, copy
   `push-own-cert.cfg.lua` under the name `push.cfg.lua`), then `docker compose restart snikket_server`. The log must show
   `push.<domain>:tls Certificates loaded` and `Activated service 'component' on [127.0.0.1]:5347`. With 2b the
   `No certificate for host push.… found` line printed by the entrypoint is harmless: it comes from the import of
   Snikket's own certificates, which does not look at that one.
4. **fpush.** Copy [`deploy/fpush/`](../deploy/fpush) next to the Snikket compose file as `./fpush`; the compose fragment
   ([`docker-compose.fpush.yml`](../deploy/fpush/docker-compose.fpush.yml)) adds the service with `network_mode: host`,
   like the Snikket containers. Put `settings.json` (from
   [`settings.example.json`](../deploy/fpush/settings.example.json): component secret, `.p12` path and password, `topic`,
   `environment`) and `apns.p12` in `./fpush/config`, owned by uid 10001 with mode 600, and run
   `docker compose up -d --build fpush`. Tested without APNs: the image builds, runs as non-root, reads the config and
   keeps reconnecting to the component port until Prosody is up, so start order does not matter.
5. **Check.** `docker compose logs fpush` shows the component authenticated, and Prosody
   `External component successfully authenticated`.

Snikket sets `s2s_secure_auth = true` for the whole Prosody (global, not per host), so servers whose s2s certificate does
not validate cannot publish to the component, exactly as they cannot federate with the Snikket's users. Servers that
offer only dialback are served by layout B.

### Layout B: dedicated stack

[`deploy/push-server/`](../deploy/push-server) is the official `prosodyim/prosody` image configured with a single
component and nothing else ([`prosody.cfg.lua`](../deploy/push-server/prosody.cfg.lua): no client or web listeners,
nothing stored on disk, dialback allowed), plus fpush. Only the s2s port is published. On a host whose 5269 is taken (for
example by a Snikket), set `S2S_PORT` to another port, publish `_xmpp-server._tcp.push.<domain>. 0 5 <port> <host>.` in
DNS and open that port; remote servers follow SRV records. A small VPS or a second IP avoids that.

1. **DNS** `A`/`AAAA` for `push.<domain>` (plus the SRV record above if the port is not 5269). Open the s2s port inbound.
2. **Certificate:**
   `certbot certonly --standalone -d push.<domain> --deploy-hook "$PWD/deploy/push-server/certbot-deploy-hook.sh"`
   (run as root, from the repository root; use another authenticator if port 80 is taken), which fills
   `deploy/push-server/certs/` and reloads Prosody on every renewal.
3. **Configuration** in `deploy/push-server/`: copy `.env.example` to `.env` and set `PUSH_DOMAIN`; put a random secret
   in `secrets/component-secret` (`openssl rand -hex 24`, mode 644, it only protects the internal link); create
   `fpush-config/` with `settings.json` and `apns.p12` (owned by uid 10001, mode 600). Start from
   [`settings.example.json`](../deploy/push-server/settings.example.json), which already has `"serverHostname": "prosody."`
   (the trailing dot makes fpush's resolver skip the host's DNS search domains, which broke the bare name `prosody` in the
   lab); set `"componentHostname"` to `PUSH_DOMAIN` and `componentKey` to the secret.
4. `docker compose up -d --build` in `deploy/push-server/`, then check `docker compose logs`: Prosody
   `External component successfully authenticated` and fpush connected.

### Lab results

**Layout A.** `snikket/snikket-server:dev` with its stock config (only a lab DNS forwarder line added), a private CA and
strict TLS on both sides, a user's server (`remote.lab`, Prosody 13.0, `s2s_secure_auth = true`), the stand-in app server
of the dry run and `client.py` as the device:

- The user's server connected to `push.chat.lab`, validated the component's own certificate and published the
  notification; the stand-in got `PUSH from remote.lab node=… pushModule=demo` and the IQ result came back over a
  connection the user's server authenticated with SASL EXTERNAL, so the registration stays alive.
- Renewal: the hook installed the new files and `prosodyctl --root reload` inside the Snikket container made Prosody serve
  the new certificate for that name (a different fingerprint on the s2s port) without a restart, and a push sent after
  the reload was delivered.
- Snikket's entrypoint gives the Prosody process the uid of the `snikket_data` owner, and the files under
  `snikket_data/prosody` follow it on container start, which is why the hook (2b) installs them with that owner.

Certificate as a fourth name (2a), with Pebble (a local ACME server) issuing for the real `snikket-cert-manager:dev` and
`snikket-server:dev` images:

- The stock run issued `<domain>`, `share.` and `groups.`. Re-running the daily script with
  `SNIKKET_CERTBOT_OPTIONS=--cert-name <domain> --domain push.<domain>` expanded the same certificate to four names (same
  `live/<domain>` directory); without `--cert-name` certbot also found the existing lineage by
  itself, so the option is only for being explicit. A third run said `Certificate not yet due for renewal`, so it does not
  reissue on every daily run.
- Snikket's server container imported the four names, loaded the certificate for `push.<domain>` with no TLS setting in
  the component, and served it on the s2s port for that name (checked with `openssl s_client -starttls xmpp-server
  -xmpphost push.<domain>`).
- A forced renewal followed by the stock `/etc/cron.daily/refresh-certs` made Prosody log `Certificates reloaded` for
  all four hosts and serve the new certificate with no restart.
- A name that failed its challenge (unreachable) made the whole issuance fail: the existing certificate was left
  untouched and `snikket_data/letsencrypt/has-errors` appeared.
- The Snikket web proxy template only has `server_name` blocks for the three names and a default server that returns
  `404`, so it cannot answer the challenge for `push.<domain>` itself.
- Docker Compose 5.8 reads `SNIKKET_CERTBOT_OPTIONS=--cert-name … --domain …` from an `env_file` with the spaces intact.

**Layout B.** Two Prosody 13.0 servers (a user's server `remote.lab` and the push stack `push.example.lab`),
self-signed certificates, fpush's demo module and `client.py` as the device:

- A user's server reached the push domain over s2s (TLS 1.3, dialback because the certificates were self-signed) and
  published the notification. fpush logged `demo: Send push message to token …` and the IQ result came back to the user's
  server.
- The component's own certificate (`ssl` inside the `Component` block) is the one presented to other servers for that
  name, and `prosodyctl reload --force` inside the container makes Prosody serve a renewed file (the `--force` is needed
  because the image refuses `reload` otherwise).
- Needed in the config, found the hard way: the `tls` module (without it servers get `unsupported-stanza-type` on
  STARTTLS) and a placeholder `VirtualHost` (Prosody refuses to start with only a component).
- Only the s2s port is published; the component port is not reachable from the host.

Lab-only pitfalls: Prosody's resolver (libunbound) treats `.test` as non-existent and does not read `/etc/hosts`, so the
labs use `.lab` names and forward DNS to Docker's resolver; Python 3.13+ validates certificates strictly, so a private CA
needs `keyUsage`, `subjectKeyIdentifier` and `authorityKeyIdentifier` (Let's Encrypt certificates have them).

Not verified: real DNS and Let's Encrypt (the labs used a private CA and Pebble), the reverse proxy in front of Snikket
(the nginx block above was checked to serve the challenge directory and to return `404` for everything else, but it is a
template: the setup in front of a real Snikket was not seen), APNs delivery, the app waking up, arm64 hosts, and a server with
an invalid certificate against layout A (refused by Snikket's configuration, not tried). The full publish-through-s2s run
of layout A used the own-certificate variant (2b); with 2a only the certificate part differs, and it was checked up to
Prosody serving it for the component's name.

### Running it

- **`PushErrors(CertLoading)` panic at start.** fpush reports it only when it cannot *open* the file named by
  `certFilePath` (a wrong or unreadable `.p12` content gives a different message). The usual cause is permissions:
  `openssl pkcs12 -export` writes the file with mode 600 for the host user, while the container runs as uid 10001 (it reads
  `settings.json`, which is why the config loads, and then fails on the `.p12`). Check with
  `docker compose run --rm --no-deps --entrypoint sh fpush -c 'ls -ln /config; grep certFilePath /config/settings.json'`
  and fix with `chown 10001:10001 fpush/config/apns.p12 && chmod 600 fpush/config/apns.p12`. `certFilePath` is the path
  *inside* the container (`/config/<name>.p12`), not on the host.
- **APNs certificate** expires after a year. When it does, push stops for every user without any visible error on the
  XMPP side: set a reminder.
- **Rate limit.** fpush's default is one push per token every 20 seconds and drops tokens shorter than 64 characters.
- **Privacy.** For each push the app server sees the user's server domain, the device token and the time. The payload
  only carries a counter and a placeholder, never the message text. Whether the user's own address also appears depends
  on the user's server. The App Store listing needs a privacy policy that says so.
- **Who gets push.** Only accounts on servers that advertise `urn:xmpp:push:0` and can reach the push domain over s2s
  (with a valid certificate in layout A): servers without push support are out, and so are Snikket *Limited* accounts
  unless their operator allows the domain.
- **Self-hosting.** The push domain is one value, `MintzoPushServiceJID` in the Info.plist section of `project.yml`, so
  a fork can point to its own service (empty or missing turns push off).

## Alerts with nothing to read

Symptom: "New Message" alerts arrive that match no message (sometimes in bursts, every 20 s or so), and fpush logs
`Send push message to token …` for each one. This is not a bug in the app.

- **Why.** While the app is closed, the server keeps the session in a hibernating state (XEP-0198, up to 72 hours when
  push is registered) and publishes a push for **every stanza** it queues: presence updates, typing notifications,
  delivery receipts, reactions, PEP updates and the key-transport messages OMEMO uses to set up sessions. Prosody
  (`mod_cloud_notify`) marks the pushes that are worth an alert as "important" (a non-empty body, an OMEMO message,
  a call proposal) and puts the flag into the publication, but **fpush ignores it**: every publication becomes the same
  visible "New Message" alert. fpush also rate-limits to one push per token per 20 seconds, which is the
  `Ignoring push request … due to ratelimit` line.
- **What fixes it.** Not the app: iOS shows the alert before the app can run, and the only client-side tool is a
  notification service extension that drops the alert, which needs the filtering entitlement that is still pending
  (see below). Until then, drop the useless pushes on the server, before they reach fpush:
  [`deploy/fpush/mod_push_important_only`](../deploy/fpush/mod_push_important_only/mod_push_important_only.lua) is a
  Prosody module for the user host that blocks a publication when Prosody did not mark it important, or when it is an
  OMEMO key transport (an `<encrypted>` element with no `<payload>`, which Prosody does call important).
  Text messages, OMEMO messages with a payload and call proposals still push. Nothing that could have shown something
  readable is dropped; the app catches up with MAM when it is opened, as before.
- **Install** (Snikket, next to the fpush files):
  1. Copy `deploy/fpush/mod_push_important_only/` into `./fpush/` (the compose fragment mounts it read-only at
     `/etc/prosody/modules/mod_push_important_only` in the Snikket container; Snikket's Prosody already searches
     `/etc/prosody/modules`).
  2. Copy [`push-filter.cfg.lua`](../deploy/fpush/push-filter.cfg.lua) to `<snikket_data>/prosody/` next to
     `push.cfg.lua`. It re-enters the user host and appends the module to the modules Snikket already enabled.
  3. `docker compose up -d` (recreates `snikket_server` with the new mount), then check that the log has no
     `push_important_only` error. `docker exec snikket prosodyctl shell "module:list('chat.example.org')"` lists it, with
     the real domain.
- **Check** with the dry-run device: `client.py send --kind chat-state|receipt|omemo-key-transport|message|omemo-message`
  sends that kind of stanza to the account that holds a fake registration. With the module loaded, the stub (or the fpush
  log) sees a push for `message` and `omemo-message` only; without it, it sees one for every kind. Verified in a lab
  with a Snikket `:dev` image.
- **Limits.** The module cannot make the alert show the text; that is the extension's job. A genuine message still
  produces the generic "New Message" alert, and fpush's 20 second rate limit still applies to it.

## How the app behaves

- **Token.** `AppDelegate` asks iOS for a token at launch, when the Settings switch is turned on, and whenever the app
  becomes active while it has none. The token is not stored; `RemotePush` keeps the current one in memory. Registration
  fails without the entitlement, and Settings says so.
- **Enable.** The session sends `<enable/>` on **every** new stream (not on a resumed one) once the server's features
  have arrived and include `urn:xmpp:push:0`: push JID = `MintzoPushServiceJID`, `node` = the 64-hex APNs token (fpush
  ignores shorter ones), no publish options. Sending it every time also covers servers that forget registrations
  (Snikket only restores them by SASL2 `client_id`, which Mintzo's SASL1 login does not provide). When the token
  changes, the old registration is removed first. A refusal is shown in Settings and retried on the next connection.
  A request that gets no answer (the stream dropped, or the server stayed silent) is not read as a refusal; it is
  retried with the next stream.
- **What the server holds.** The server keeps a registration until it is told otherwise, so the app remembers the one
  it last confirmed per account (`UserDefaults`, key `mintzo.push.<account>`: service and token, no secret). It is
  removed when the switch goes off or the token changes, even if that happens while offline and only gets done
  at the next connection.
- **Disable.** Turning the switch off, or signing out while connected, sends `<disable/>`. If the app is offline when
  the user signs out, the server keeps the registration and keeps sending generic alerts for an account the app no
  longer has; signing in again and signing out while online clears it. Deleting the account needs nothing: it takes the
  registration with it.
- **Alerts.** While the app is active, alerts that arrive through push are not shown; when the app becomes active,
  the ones still in the notification center are removed. Within the 20 seconds after leaving the app, the
  local alert is skipped when push is active, because the server pushes too and one alert is enough.
- **Mute.** Muting a chat in Mintzo only silences the local alerts: the server cannot tell the app server which
  conversation a push is about, so a muted chat still produces the generic alert while the app is closed.
- **Taps.** `LocalNotifications` is the notification delegate and is installed in `didFinishLaunching` (iOS loses the
  tap that launched the app otherwise). It uses the completion-handler forms of `willPresent` and `didReceive` and
  answers on the main thread. The `async` forms crash on every tap with "Call must be made on main thread": the
  compiler's bridge calls UIKit's completion from the cooperative thread pool, and UIKit asserts. A tap that arrives
  before the account is up (a cold start) is kept for up to a minute and opens its chat once the app is ready.

## The notification service extension

fpush's alert ("New Message?", marked `mutable-content`, `apns-push-type: alert`) carries no sender, text, conversation
or unread count, and with OMEMO the server cannot know the text, so the content has to be produced on the phone. That
is what Monal and Signal do, and what the **notification service extension** (`NotificationService/`, target
`MintzoNotificationService`) does. iOS runs it for every push that carries `mutable-content` and gives it about 30
seconds, in a separate process with a small memory budget.

- **Run.** It opens the shared database (role `appExtension`), reads the account and its password from the Keychain
  and runs `PushCatchUp` (MintzoXMPP): a minimal session with no presence (so the server does not mark the account
  as online), a MAM query for the latest 30 items from the stored archive anchor, OMEMO decryption, storage, and the
  delivery receipt and chat marker. The app's own anchor is not moved, so the app still reconciles on its next start. The
  run holds a cross-process lock for its whole duration and gives up after 17 seconds; a watchdog at 24 seconds delivers
  the generic alert if anything is stuck, and iOS's own expiry hands the generic alert too.
- **Decision.** `PushPlanner` (MintzoCore, tested on Linux) turns the outcome into one of three results:
  - **show**: the newest message becomes the alert, with the contact's name as title, the text as body (only when
    "Show previews" is on; otherwise "New message"), `threadIdentifier` = the conversation (so iOS groups the alerts per
    conversation), `summaryArgument` = the contact, and the conversation JID in `userInfo` so a tap opens that chat.
    Up to 5 earlier news from other conversations are posted as local notifications with their own thread.
  - **suppress**: nothing new to show (typing state, receipt, a message already seen, a muted conversation). It
    needs the filtering entitlement (below); without it the result degrades to the generic alert.
  - **generic**: the catch-up could not finish (no network, the app is syncing, the archive was never synced,
    a decryption failure). The alert stays the generic one and only the badge is set when it is known.
- **Badge.** The extension sets the app icon number from the shared database: unread incoming messages in
  conversations that are not muted. The app keeps the same number up to date while it runs.
- **Open race.** The extension and the app can both be alive for a moment (the app in the foreground while a push is
  delivered). They are ordered by a file lock around the OMEMO decryption and SQLite handles the rest, so a message is
  decrypted once. The app waits at most 8 seconds for the lock and then goes on without it, which accepts a very rare
  double attempt instead of a stuck app. An extension that runs while the app is in the foreground only finds duplicates
  and produces the generic alert, which `willPresent` hides.
- **Calls with the app closed.** Found in the same archive read and reported to CallKit with
  `reportNewIncomingVoIPPushPayload` (see [Calls with the app closed](#calls-with-the-app-closed)); a plain "Incoming
  call" alert while the entitlement is missing. Mentions-only filtering is not covered yet.
- **Groups.** The server needs nothing beyond what 1:1 chats need: Snikket's `muc_offline_delivery` (on by default)
  forwards a room's message to the bare JID of every member who is not in the room, and `mod_cloud_notify` counts a
  groupchat message with a body as important, so `mod_push_important_only` lets its push through. The extension then
  reads what the rooms said since the app last looked:
  - **Which rooms.** Those the app joins automatically and that are not muted, the 10 most recently active (more than
    that and the run is reported as incomplete, so the generic alert stays if nothing was found).
  - **How.** A MAM query addressed to the room's JID, *without joining it* (joining would show us as present and cost
    time), starting after the newest archive id the app has stored for that room, at most 30 items per page, 3 pages
    and 5 seconds per room. A room with nothing stored yet reads only its last 3 items and only keeps the ones from the
    last 3 minutes, before decrypting them, so nothing is decrypted and thrown away.
  - **What is stored.** Everything up to the point reached, in the room's order and with no gaps, our own messages
    included, plus reactions and retractions: the app resumes a room from its newest stored message, so a gap would be
    skipped for good. The first message that cannot be stored (an OMEMO message that cannot be decrypted yet, or a
    database error) stops that room; the rest is left to the app. A message is only reported when it is new, incoming,
    counts as unread and is at most 10 minutes old.
  - **Trust.** Only items that the queried room itself archived under its own address are used. The account archive
    never yields group messages (a live or archived `groupchat` stanza there is dropped before it is decrypted), because
    anyone can claim to be a room. OMEMO senders are resolved through the nickname map the app stored
    (`RoomDirectory.loadStored`); a nickname the app never saw makes the message unreadable and stops that room.
  - **Alert.** Title = the room's name, body = "nick: text" (or the generic preview text), thread = the room.
  - **Limits.** Reading a room's archive without joining needs the room to allow it: members-only rooms (Snikket's
    default) do; open rooms are unverified. Only the newest 10 rooms are read, and a burst of more than 90 messages in
    a room is left to the app.
- **What the extension shows in Settings → About → Diagnostics.** A "Notification extension" section lists the last
  runs (timestamp, outcome, available memory at start, time taken). It never contains message text or JIDs, only
  the kind of failure. It can be shared or cleared there. It is empty in builds without the extension.

### Storage shared with the app

The app and the extension read and write the same SQLite file and the same OMEMO state, so they live in the **App Group**
`group.com.denibol.mintzo`.

- `SharedContainer` (`Mintzo/Shared`, compiled into both targets) returns the App Group directory when the build has the
  entitlement and the app's own Application Support directory otherwise. On the first launch of a build that has the
  group, the database, downloaded files and avatars are moved into the group (`StorageMigration.adopt`, which only moves
  when the destination holds no files). If the move fails the data stays where it was.
- **Do not go back to a build without the App Group after the data moved**: the older build would find an empty
  directory and start without the history and, worse, without the OMEMO keys, so its devices would look new to
  everyone. Sideloaded builds (free account) have no group and keep using the old location; do not alternate between a
  sideloaded and a TestFlight build on the same phone with the same account. To go back to a sideloaded build, delete
  the TestFlight one first (which also deletes its data), after removing its OMEMO device from the account.
- The database is opened with `role: .appExtension` in the extension: a 5 second busy timeout, and it never creates or
  migrates the schema. If the database is missing (nobody signed in) or the app has not applied all the migrations this
  extension build knows (an update the app has not run yet), the extension falls back to the generic alert.
  When the app is about to be suspended it closes its database (`suspendAll`), because iOS kills an app that holds a
  lock on a SQLite file in a shared container while suspended (`0xdead10cc`). It opens it again on `resumeAll`.
- **Keychain.** The password stays in the Keychain with `AfterFirstUnlockThisDeviceOnly`. The default access group of
  the app (`$(AppIdentifierPrefix)com.denibol.mintzo`) is declared in both targets' entitlements, so items saved by
  older builds stay readable and the extension reads them. After a restart and before the first unlock the extension
  cannot read it and produces the generic alert.

### Enabling it in a build

The extension is only built from `project-notifications.yml` (the plain `project.yml` has none, so SideStore builds and
the unsigned build workflow are not affected). The release workflow's `notifications` input selects it and needs extra
portal objects and a secret; see [`RELEASING.md`](RELEASING.md#notification-extension). `compile-check.yml` always builds
the notifications spec, unsigned, so a compile error in the extension is found before a release.

### After Apple grants the filtering entitlement

Without `com.apple.developer.usernotifications.filtering` ([request
form](https://developer.apple.com/contact/request/notification-service)) the extension can rewrite an alert but not drop
it, so a push that carries nothing new still shows "New Message". Once Apple approves:

1. Enable the capability on the extension's App ID and regenerate the extension's provisioning profile (and the app's,
   if Apple asks for it there) and update the `DIST_PROFILE_NSE` secret.
2. Add the entitlement to `release/NotificationService.entitlements`:
   `<key>com.apple.developer.usernotifications.filtering</key><true/>`.
3. Set `MintzoCanSuppress` to `true` in the extension's Info.plist block of `project-notifications.yml`. Until then the
   extension never suppresses, so the generic alert is the worst case.
4. With the module `mod_push_important_only` also loaded on the server, the remaining wasted alerts are those from
   servers without the module, which the extension then drops.

The same entitlement is what allows `CXProvider.reportNewIncomingVoIPPushPayload`, so ringing for an incoming call with
the app closed needs nothing else from Apple: see [Calls with the app closed](#calls-with-the-app-closed) below, which is
built and only waits for the steps above.

### Calls with the app closed

Without a VoIP push service (there is none: the server only knows ordinary XEP-0357 pushes), the notification extension
is the one that notices a call. The path, end to end:

1. The caller sends the Jingle Message Initiation `<propose/>` (XEP-0353). The server sees a message addressed to a
   hibernated account and sends the usual push (`mod_cloud_notify` counts a propose as important, so
   `mod_push_important_only` lets it through).
2. The extension's `PushCatchUp` reads the newest items of the account archive. Among them it looks for a propose whose
   sender is a contact (`isTrusted`), that is less than 75 seconds old and that nobody has retracted, answered or
   rejected since (`CallProposalTracker`, MintzoCore, tested on Linux). It does this *before* anything else, so the phone
   rings while the caller still waits.
3. With `MintzoCanSuppress` on, the extension calls `CXProvider.reportNewIncomingVoIPPushPayload` with the call
   (`PushCall.payload`: id, caller, media, time, account and the contact's name) and the alert is dropped.
   `CallLedger` (a set of recent call ids in the shared defaults) keeps the app and the extension from ringing twice for
   one call.
4. The system starts the app and calls PushKit's `didReceiveIncomingPushWith` (`CallPushRegistry`). `CallKitHost` reports
   the call to CallKit **immediately**, which is the contract: a pushed call that is not reported makes the system stop
   starting the app for pushes. The phone rings, with the contact's name.
5. `AppLaunch.wakeForCall` brings the account up (there is no window in this launch, so nothing else would), waits up to
   20 seconds for the connection and hands the pending calls to `CallManager.adoptPushedCalls`. `CallSignaling.adopt`
   opens a responder session through the same checks as a live propose and sends the `<proceed/>` when the user answers.
   If the user answered or declined on the call screen before the account was ready, that is applied the moment the
   session exists. A call the account cannot take over is ended on the call screen.
6. After the call (or when nothing is going on), the usual 20 second grace period applies and the connection is dropped.

Without the entitlement nothing of this runs: the extension still finds the call, but it only shows a plain "Incoming
call" / "Incoming video call" alert (not suppressible, and not tied to a mute), so a missed call is never silent.

What the setup needs, on top of the three steps above:

- `UIBackgroundModes: [audio, voip]` (already in `project.yml`). App Review wants a reason for `voip`: the app is a
  voice and video client and reports every pushed call to CallKit.
- Nothing new in the entitlements of the app. Do not add the filtering entitlement to
  `release/NotificationService.entitlements` before the capability is on the App ID and the profile has been
  regenerated: the signing step would fail.

Limits to know about:

- **The server must archive the propose.** The extension reads the archive, so a server that does not store JMI
  messages (they carry no body) will not ring the phone. Mintzo adds a `<store/>` hint to the proposals and retractions
  it sends itself; calls from other clients depend on the server's MAM policy. Check with a call while the app is
  closed: the extension log ("Diagnostics") says "call found" or not.
- **fpush rate limit.** fpush ignores a second push for the same token within about 20 seconds. A call push that follows
  a message push closely can be dropped; the app then catches up when it is opened and logs a missed call.
- **Microphone permission.** A background launch cannot show the permission prompt. If the microphone was never allowed
  (the app asks the first time it rings or places a call), answering from the call screen fails. Make one call with the
  app open.
- **Keychain.** After a restart and before the first unlock the password cannot be read, so neither the extension nor
  the app can connect: the generic alert is the result.
- **Do Not Disturb / Focus.** If the system refuses to show the call, the app records nothing and the call is a missed
  one for the other side.
- **Calls the user is already in.** A second call while one is going on is refused as busy, as before.
- **Everything is checked on a device only.** The call tracker is tested on Linux; PushKit, CallKit and the extension
  can only be tried with a TestFlight build once Apple has granted the entitlement.

### Limits that can only be checked on a device

- **Memory.** An extension is killed above a limit (roughly 24 MB up to 50 MB depending on the device and iOS version).
  It links Martin, OpenSSL, libsignal and GRDB. Each run writes the memory available at start to the log. If the
  extension is killed, iOS shows the generic alert and nothing is lost: the app catches up with MAM when opened.
- **Time.** The 17 second run timeout and the 24 second watchdog assume the 30 seconds iOS gives. A slow link just
  produces the generic alert.
- **Library embedding.** Swift packages used by both the app and the extension may be linked as frameworks embedded in
  the app, found through the extension's `@executable_path/../../Frameworks` runpath. This is configured but unproven.

## What is still open

1. **Disabled-notification events.** Martin reports when the server drops a registration
   (`NotificationsDisabledEvent`); the app does not react to it yet and relies on the next connection's `<enable/>`.
2. **Privacy.** The app server sees who is being notified and when. Pushes without message content
   (`tigase:push:filter:*` and the encrypted variants help) are the default here.

## Moving from a free to a paid account (checklist)

- Create the App IDs again under the paid team (the bundle ID may stay the same if it is free in that team).
- Register the Push Notifications capability for the bundle ID and create the APNs certificate for fpush (see above).
- Replace the unsigned-IPA + SideStore flow with signed archives uploaded to TestFlight: the
  `release-testflight.yml` workflow and its one-time setup are described in [`RELEASING.md`](RELEASING.md).
  Leave its `push` input on.
- Revisit the licence: see "Licence and publishing" in [`RELEASING.md`](RELEASING.md). Martin is AGPL-3.0 and its OMEMO
  and Signal libraries GPL-3.0. A private build for yourself has no obligation; distributing the app through TestFlight
  or the App Store requires publishing the source under a compatible licence.
- Calls with the app closed are built (PushKit registry, `UIBackgroundModes: voip`); they start working once the
  filtering entitlement is granted (see "Calls with the app closed"). The App Group and Keychain access group already
  exist with the notification extension.
