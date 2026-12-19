# Push notifications

Mintzo registers for push notifications (XEP-0357) when it is built with the `aps-environment` entitlement, that is,
when it is signed with a paid Apple Developer account (the `push` input of the TestFlight workflow). A build signed
with a free Apple ID (the SideStore flow) cannot use the *Push Notifications* capability: iOS refuses to issue a token,
Settings → Notifications says push is unavailable, and the app behaves as before: it is suspended in the background,
messages arrive when it is opened (the connection resumes through Stream Management and the archive fills the gaps
through MAM), and local notifications appear only while the app runs.

The alert a push produces is generic ("New Message"): fpush sends no sender or text, and showing them would need a
notification service extension (see "What is still open").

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

## What is still open

1. **Message text and calls with the app closed (the next big feature).** fpush's alert ("New Message?", marked
   `mutable-content`, `apns-push-type: alert`) carries no sender or text, and with OMEMO the server cannot know the
   text, so the content has to be produced on the phone. That is what Monal and Signal do: a **notification service
   extension** wakes on every push (30 s of background time), opens its own XMPP connection, reads what arrived,
   decrypts it and rewrites the alert with the conversation and a preview. For a call (a JMI `<propose/>`), the same
   extension hands it to the app with `CXProvider.reportNewIncomingVoIPPushPayload`, and the app, which registers a
   PushKit VoIP registry, rings through CallKit. No server change and no separate VoIP push are needed (the server
   cannot tell a call from a message anyway). Requirements:
   - Apple must grant the **`com.apple.developer.usernotifications.filtering`** entitlement
     ([request form](https://developer.apple.com/contact/request/notification-service)); without it the extension may
     still rewrite alerts but cannot silence one, and `reportNewIncomingVoIPPushPayload` is not allowed.
   - An **App Group** shared by the app and the extension for the database (`AppLaunch.databaseURL()` and the
     attachments directory next to it: a path change plus a one-time copy) and a **Keychain access group** for the
     account password. The extension decrypts OMEMO, so it must use the same ratchet state as the app, and a message
     must never be decrypted twice (once by the extension and again by the app's catch-up).
   - A small session for the extension (connect, resume or catch up by MAM, decrypt, store, stop) that fits the
     extension's memory limit, which can only be checked on a device.
   - `UIBackgroundModes: voip` in the app.
2. **Order of work.** The extension cannot be tried without a signed build on a real device, so the generic push goes to
   TestFlight first (it validates APNs, fpush and Prosody, which the extension depends on), and the extension follows
   in later builds while the entitlement is pending.
3. **Disabled-notification events.** Martin reports when the server drops a registration
   (`NotificationsDisabledEvent`); the app does not react to it yet and relies on the next connection's `<enable/>`.
4. **Privacy.** The app server sees who is being notified and when. Pushes without message content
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
- If notification service extensions or PushKit are added later, add the App Group and Keychain access group and move
  the database to the group container on first launch (copy, verify, delete the old file).
