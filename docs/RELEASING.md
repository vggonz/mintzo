# Releasing to TestFlight / the App Store

Needs a paid Apple Developer Program account. Until then use the unsigned IPA + SideStore flow
([`SIDELOADING.md`](SIDELOADING.md)). Everything runs on GitHub's macOS runners; no Mac is needed.

The workflow is [`.github/workflows/release-testflight.yml`](../.github/workflows/release-testflight.yml)
(`workflow_dispatch` only). It archives the app with **cloud-managed signing** through an App Store Connect API key,
exports it for `app-store-connect` and uploads it to TestFlight. No certificate or provisioning profile is stored in
the repository or in GitHub; Xcode has Apple create them the first time and reuses them afterwards. The only files it adds are
[`release/ExportOptions.plist`](../release/ExportOptions.plist) and
[`release/Mintzo.entitlements`](../release/Mintzo.entitlements) (used only when the `push` input is on).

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
5. **Create an API key** in App Store Connect → Users and Access → Integrations → App Store Connect API. Give it the
   **Admin** role, which Xcode needs to create the cloud-managed distribution certificate. Download the `.p8` once
   (Apple does not show it again) and note the **Key ID** and the **Issuer ID** shown above the key list.
6. **Add four repository secrets** (Settings → Secrets and variables → Actions):

   | Secret | Value |
   |---|---|
   | `APPSTORE_KEY_ID` | Key ID of the API key |
   | `APPSTORE_ISSUER_ID` | Issuer ID (a UUID) |
   | `APPSTORE_API_KEY` | The whole content of the `.p8` file, including the `BEGIN`/`END` lines |
   | `APPLE_TEAM_ID` | Team ID (10 characters) |

   The workflow fails at once with the list of missing secrets if any is empty. Revoke the API key in App Store Connect
   if it ever leaks.
7. **Add yourself as an internal tester** (App Store Connect → Users and Access, then TestFlight → Internal Testing →
   a new group) and install the *TestFlight* app on the iPhone.

## Running it

Actions → *Release to TestFlight* → Run workflow.

| Input | Meaning |
|---|---|
| `runner` | `xcode-27` (default) or `macos-26` |
| `marketing_version` | Version users see, e.g. `0.2.0`. Empty keeps `MARKETING_VERSION` from `project.yml` |
| `build_number` | Must grow with every upload. Empty uses the run number of this workflow |
| `push` | Adds the `aps-environment` entitlement so the app can register for push. On by default; turn it off only to build without push |

After a successful run the build appears in TestFlight once Apple finishes processing it (usually minutes). Builds
expire after **90 days**, so upload a new one before that. The signed build is not kept as an artifact (only the logs, for
3 days); it lives in App Store Connect.

Expected cost: the build of the unsigned IPA takes about 2 billed minutes (≈$0.12), and archive + export + upload should
be roughly twice that. This is an estimate, not a measurement; record the real figure in
[`CI-BUDGET.md`](CI-BUDGET.md) after the first run. The first upload may also surface App Store validation errors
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
