# Releasing to TestFlight / the App Store

Needs a paid Apple Developer Program account. Until then use the unsigned IPA + SideStore flow
([`SIDELOADING.md`](SIDELOADING.md)). Everything runs on GitHub's macOS runners; no Mac is needed.

The workflow is [`.github/workflows/release-testflight.yml`](../.github/workflows/release-testflight.yml)
(`workflow_dispatch` only). By default it archives the app with **cloud-managed signing** through an App Store Connect
API key (accounts whose name has non-ASCII characters need the local certificate described below instead), exports it
for `app-store-connect` and uploads it to TestFlight. In cloud mode no certificate or provisioning profile is stored in
the repository or in GitHub; Xcode has Apple create them the first time and reuses them afterwards. The only files it adds are
[`release/ExportOptions.plist`](../release/ExportOptions.plist) and
[`release/Mintzo.entitlements`](../release/Mintzo.entitlements) (used only when the `push` input is on); the optional
notification extension adds [`project-notifications.yml`](../project-notifications.yml) and the entitlements next to it
(see [Notification extension](#notification-extension)).

## One-time setup

1. **Enrol** in the Apple Developer Program (individual). In regions where the Apple Developer app supports enrolment, the
   web page sends you to the app, and everything is done on one iPhone with no Mac: *Apple Developer* app → **Account**
   tab → sign in → accept the agreement → **Enroll Now** → legal name and phone → photo of a government ID → Individual →
   subscribe (annual, auto-renewing). Other parts of the app ask for a developer account until you have one, which is
   expected. Requirements: the latest app version, a passcode or Face ID, iCloud signed in on the device, and an Apple
   Account with two-factor authentication whose legal name, address, phone, trusted phone and trusted devices are valid.
   Use the same device from start to finish. If *Enroll Now* is greyed out, contact Apple Developer Support
   (developer.apple.com/contact). Apple may take from a few hours to a couple of days to activate the membership. Note
   the **Team ID** (Membership details).
2. **Register the bundle ID** `com.denibol.mintzo` under Certificates, Identifiers & Profiles → Identifiers. Enable
   *Push Notifications* now if you want it later (Xcode can also enable it from the entitlement).
3. **Register your iPhone** under Devices. Xcode creates a development profile for the archive and refuses to do so on a
   team without any device ("Your team has no devices from which to generate a provisioning profile"). The UDID is shown by
   `idevice_id -l` (libimobiledevice) or by iLoader / SideStore.
4. **Create the app** in App Store Connect → Apps → New App (platform iOS, bundle ID `com.denibol.mintzo`, any SKU).
   TestFlight needs the app record before the first upload.
5. **Create an API key** in App Store Connect → Users and Access → Integrations → App Store Connect API. In cloud mode
   it needs the **Admin** role, which Xcode uses to create the cloud-managed distribution certificate. With a local
   certificate (see below) the key is only used to upload the build, so **App Manager** is enough and is the better
   choice: a leaked key can then do less. Download the `.p8` once (Apple does not show it again) and note the **Key ID**
   and the **Issuer ID** shown above the key list.
6. **Add four repository secrets** (Settings → Secrets and variables → Actions):

   | Secret | Value |
   |---|---|
   | `APPSTORE_KEY_ID` | Key ID of the API key |
   | `APPSTORE_ISSUER_ID` | Issuer ID (a UUID) |
   | `APPSTORE_API_KEY` | The whole content of the `.p8` file, including the `BEGIN`/`END` lines |
   | `APPLE_TEAM_ID` | Team ID (10 characters) |

   The workflow fails at once with the list of missing secrets if any is empty. Revoke the API key in App Store Connect
   if it ever leaks. The workflow writes the `.p8` to disk only for the upload step in local-certificate mode, and the
   logs of a run are attached as an artifact only when it fails. If the repository becomes public, store the secrets in a
   GitHub *Environment* with required reviewers and add `environment:` to the job, so that nothing else can use them.
7. **Add yourself as an internal tester** (App Store Connect → Users and Access, then TestFlight → Internal Testing →
   a new group) and install the *TestFlight* app on the iPhone.
8. **Only if the name on your developer account has non-ASCII characters** (á, ñ, ü, ç…): create a local distribution
   certificate and profile and add three more secrets, as described in the next section. Without it Apple rejects every
   upload with error 90035 (*Invalid Signature*).

## Signing with a local distribution certificate

Cloud-managed signing has an Xcode bug: when the certificate holder's name contains a non-ASCII character, the export
passes the signing requirement to `codesign` with that character in decomposed Unicode (`i` + combining accent), while the
certificate stores it precomposed. The signature then never satisfies its own requirement: `codesign --verify` on the
exported app says *does not satisfy its designated Requirement* and App Store Connect rejects the upload with 90035 for
the app binary and each embedded framework. Renaming the account is not a practical fix (existing certificates keep their
name, and the legal name of an individual account is not freely editable). A certificate created by you is not signed
through that code path, so it works.

1. **Create a key and a certificate signing request** on any machine with OpenSSL (the private key never leaves it):

   ```sh
   openssl req -new -newkey rsa:2048 -nodes -keyout mintzo-dist.key -out mintzo-dist.csr \
     -subj "/emailAddress=<your Apple Account email>/CN=Mintzo Distribution/C=<two-letter country>"
   ```

2. **Create the certificate**: developer.apple.com → Certificates, Identifiers & Profiles → Certificates → **+** →
   *Apple Distribution* → upload `mintzo-dist.csr` → download `distribution.cer`.
3. **Build the `.p12`**. The legacy encryption options are needed because macOS cannot import the default PKCS#12
   encryption of OpenSSL 3. Choose a password and remember it.

   ```sh
   openssl x509 -inform der -in distribution.cer -out distribution.pem
   openssl pkcs12 -export -inkey mintzo-dist.key -in distribution.pem -name "Mintzo Distribution" \
     -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -out mintzo-dist.p12
   ```

4. **Create the provisioning profile**: Profiles → **+** → *App Store Connect* (under Distribution) → App ID
   `com.denibol.mintzo` → select the certificate from step 2 → a name without accents (e.g. `Mintzo App Store`) →
   Generate → download the `.mobileprovision`. The App ID must have *Push Notifications* enabled, otherwise the profile
   lacks `aps-environment` and the export fails.
5. **Add three repository secrets**:

   | Secret | Value |
   |---|---|
   | `DIST_CERT_P12` | `base64 -w0 mintzo-dist.p12` |
   | `DIST_CERT_PASSWORD` | The password from step 3 |
   | `DIST_PROFILE` | `base64 -w0 <the downloaded>.mobileprovision` |

The workflow switches to this mode by itself when all three secrets exist (and fails if only some do). It then creates a
temporary keychain, imports the certificate, checks that the profile matches the bundle ID, is an App Store profile (with
push enabled when the `push` input is on) and contains the certificate, and signs both the archive and the export locally.
Nothing is created in Apple's cloud, so the account stops collecting *Created via API* certificates. In cloud mode (no
`DIST_*` secrets) every run creates a new *Apple Development: Created via API* certificate, because the runner is
discarded together with that certificate's private key; they are harmless and can be revoked in the portal. Keep
`mintzo-dist.key` safe: if it is lost, revoke the certificate and repeat the steps. Certificate and profile expire after a
year; repeat steps 1-5 (or 4-5 for the profile alone) before then. Apple allows only a few distribution certificates per
account, so reuse this one rather than creating a new one for every release.

## Notification extension

The extension (message text, one thread per conversation and the unread badge for pushes received with the app closed;
see [`PUSH.md`](PUSH.md#the-notification-service-extension)) is a second target with its own bundle ID and provisioning
profile, so it needs more portal objects than the app alone. It is signed with the local certificate (the cloud mode
would have to create everything by itself, which is the path that breaks the upload), so the three `DIST_*` secrets above
are required. It is built only when the workflow runs with the `notifications` input on; the default release is unchanged.

1. **App Group.** Certificates, Identifiers & Profiles → Identifiers → **+** → *App Groups* → identifier
   `group.com.denibol.mintzo`.
2. **App ID of the app.** Open `com.denibol.mintzo` → enable *App Groups* → Configure → select the group → Save. Push
   Notifications stays enabled.
3. **App ID of the extension.** Identifiers → **+** → *App IDs* → App → explicit bundle ID
   `com.denibol.mintzo.NotificationService`, enable *App Groups* and select the same group. (The extension does not need
   Push Notifications.)
4. **Profiles.** Profiles → **+** → *App Store Connect*:
   - **Regenerate the app's profile** (edit the existing one and save, or create a new one) so it now includes the App
     Group, and update the `DIST_PROFILE` secret with the new file. The old one lacks the group and the workflow refuses it.
   - **Create the extension's profile** for `com.denibol.mintzo.NotificationService` with the same distribution
     certificate and a name without accents (e.g. `Mintzo NSE App Store`).
5. **Add one repository secret**: `DIST_PROFILE_NSE` = `base64 -w0 <the extension's>.mobileprovision`.
6. **Run the workflow** with `notifications` on (and `push` on, which it requires). It checks both profiles (bundle ID,
   App Store type, no device list, the certificate inside, the group, and push for the app), signs the app and the
   extension each with its own profile and entitlements, and re-signs both if Xcode's export still fails verification.

The Keychain access group needs no portal step: the profiles of a team include `TEAMID.*`.

**Things to know before the first run with the extension**

- The first launch of the new build moves the database, downloaded files and avatars into the App Group container and
  **there is no going back** to a build without the group (it would start without the history and the OMEMO keys). See
  [`PUSH.md`](PUSH.md#storage-shared-with-the-app).
- Nothing about the extension can be checked without a device: its memory and time limits and the way the shared
  libraries are linked are only proven on the phone. Settings → About → Diagnostics → *Notification extension* shows each
  run, with the memory available, so a failing extension can be diagnosed from the app.
- The code of the extension is built in CI by every `check/*` run (`compile-check.yml` generates the notifications spec),
  so it is compiled before it reaches a release.
- Until Apple grants the filtering entitlement the extension cannot hide an alert, so a push that carries nothing new
  still shows "New Message"; see [`PUSH.md`](PUSH.md#after-apple-grants-the-filtering-entitlement) for the switch.

## Running it

Actions → *Release to TestFlight* → Run workflow.

| Input | Meaning |
|---|---|
| `runner` | `xcode-27` (default) or `macos-26` |
| `marketing_version` | Version users see, e.g. `0.2.0`. Empty keeps `MARKETING_VERSION` from `project.yml` |
| `build_number` | Must grow with every upload. Empty uses the run number of this workflow |
| `push` | Adds the `aps-environment` entitlement so the app can register for push. On by default; turn it off only to build without push |
| `notifications` | Builds with the notification service extension and the App Group (see [Notification extension](#notification-extension)). Off by default; needs push and the local certificate secrets plus `DIST_PROFILE_NSE` |

After a successful run the build appears in TestFlight once Apple finishes processing it (usually minutes). Builds
expire after **90 days**, so upload a new one before that. The signed build is not kept as an artifact (a failed run keeps
its logs for 3 days); it lives in App Store Connect.

Expected cost: a successful run (archive + export + upload) took about 3 billed minutes (≈$0.19), measured on the first
one that worked; see [`CI-BUDGET.md`](CI-BUDGET.md). The first upload may also surface App Store validation errors
(icons, missing Info.plist keys) that the unsigned build never checks, so budget one or two extra runs.

## Things to decide or check

- **Push.** TestFlight and App Store builds use the **production** APNs environment, so fpush's `environment` must be
  `production` and `topic` the bundle ID (see [`PUSH.md`](PUSH.md)). Builds installed from Xcode or a development
  profile use sandbox instead. The `push` input adds the entitlement; the app then asks iOS for a token and sends
  `<enable/>` to `MintzoPushServiceJID` (see [`PUSH.md`](PUSH.md)). To check it after installing from TestFlight:
  Settings → Notifications should say push is on, and the connection log should show the registration.
- **Export compliance.** `project.yml` sets `ITSAppUsesNonExemptEncryption: false`, which tells Apple the app uses no
  encryption beyond what iOS provides. Mintzo embeds OpenSSL and libsignal (OMEMO), so check that this declaration is
  accurate for your case before the first upload; if it is not, change the key and answer App Store Connect's encryption
  questions. It is a legal statement made by the account holder.
- **Privacy.** The App Store and external TestFlight testing require a privacy policy URL and the privacy
  questionnaire; internal testing does not.
- **Tips.** The in-app tips (coffee, star) need the Paid Apps Agreement, two consumable products and, for the first
  review, attaching them to the app version; see [`DONATIONS.md`](DONATIONS.md).
- **Signing without a device.** If you would rather not register a device, the workflow could archive unsigned and let
  the export step sign it. That is less common and untested here.

## Licence and publishing

*This is a summary of how the licences fit together, not legal advice.*

Mintzo is **AGPL-3.0** (`LICENSE`), and that is the licence it has to stay under while it contains the following code:

| Component | Licence | Owner |
|---|---|---|
| Martin | AGPL-3.0 ("other licensing options available upon request") | Tigase, Inc. |
| MartinOMEMO | GPL-3.0 | Tigase, Inc. |
| libsignal (fork of `signalapp/libsignal-protocol-c`) | GPL-3.0 | Signal / Tigase |
| GRDB, WebRTC, OpenSSL | MIT, BSD-3-Clause, Apache-2.0 | their respective projects |

GPL-3.0 and AGPL-3.0 may be combined (each allows linking with the other) and Apache-2.0 is compatible with both, so the
combined app is distributable as AGPL-3.0. A more permissive licence for the whole app (MIT, BSD, Apache) is not
possible without the permission of the owners above. You keep the copyright of your own code, so you may also license
it differently to others later; only the combined binary is bound to the AGPL.

**The App Store.** Apple does not forbid GPL-family licences, and many such apps are published (for example Signal,
Element, Mastodon). There is still a point of friction: the Free Software Foundation holds that the App Store's terms
(DRM, usage rules) add restrictions the GPL does not allow, and in 2011 VLC was removed from the store after one of its
copyright holders complained. As the owner of your own code you can publish it, but Martin, MartinOMEMO and libsignal
belong to others, and any of their holders could in principle object. What reduces that risk:

- Tigase itself publishes Siskin IM (GPL-3.0, built on Martin) in the App Store, and Martin's README offers other
  licences on request. Asking Tigase for a written permission (or a commercial licence) removes the uncertainty for
  Martin and MartinOMEMO.
- libsignal has no equivalent offer (it is Signal's GPL-3.0 C library), so that part stays a small residual risk.

**Checklist before a public release**

1. Make the repository **public** (and with it `LICENSE`, `project.yml`, the workflows and the sideloading guide), so every
   user can obtain the source of the version they run and build their own copy (AGPL §6, "installation information").
   On a public repository standard GitHub-hosted runners are free, so macOS minutes stop being a constraint *if* the
   `xcode-27` label is a standard runner; check it before relying on it.
2. Tag the commit of each build you submit and keep the tag.
3. Keep the licence list in Settings → Licenses up to date when dependencies change.
4. Add a privacy policy, a support URL and the source-code link to the App Store listing.
5. Optionally ask Tigase about permission or a commercial licence (above).
6. **Export compliance (decision pending).** The Info.plist key `ITSAppUsesNonExemptEncryption` is `false` for now, which
   is not strictly accurate: Mintzo ships OMEMO (libsignal), WebRTC and OpenSSL, which are standard algorithms that
   iOS does not provide. Before the first App Store submission, remove the key (or set it to `true`), answer App
   Store Connect's encryption questions truthfully, and decide about France: either leave it out of the app's
   availability or upload the French encryption declaration. Apple's table:
   [Export compliance documentation](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption).
   For the US side, the public source (item 1) is what keeps standard encryption out of the EAR; the BIS email
   notification for it was dropped in 2021. If the repository stayed private, an annual self-classification report
   would apply instead.
