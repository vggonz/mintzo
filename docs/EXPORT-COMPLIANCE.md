# Export compliance (encryption)

*This is a summary of what Apple asks and what the app does, not legal advice. The account holder makes the declaration
and is responsible for it.*

Nothing here blocks **internal** TestFlight testing (the current flow): the build only needs the Info.plist key. It
matters before the first App Store submission and before **external** TestFlight testing, which go through App Review.

## What Mintzo uses

Everything below is a published standard, implemented by open-source libraries or by Apple's own frameworks. There is no
proprietary or unpublished cryptography.

| Purpose | Algorithms and protocols | Provided by |
|---|---|---|
| Connection to the XMPP server | TLS 1.2 and 1.3 (X25519/ECDHE, AES-GCM, ChaCha20-Poly1305, SHA-2, RSA/ECDSA certificates), STARTTLS (RFC 6120) or Direct TLS (XEP-0368) | **OpenSSL 3.6.5**, linked into the app (`MintzoTLS`); certificate trust decided by Apple's Security framework |
| Sign-in | SCRAM-SHA-1 and SCRAM-SHA-256 (RFC 5802, RFC 7677): HMAC, PBKDF2, SHA-1/256 | Martin (Tigase), on Apple's CommonCrypto |
| End-to-end encryption of messages | OMEMO, XEP-0384 0.3: Signal protocol (X3DH, Double Ratchet, Curve25519/XEdDSA, AES-CBC, HMAC-SHA256); message payload AES-128-GCM | libsignal (Tigase fork of `libsignal-protocol-c`), MartinOMEMO, AES-GCM from OpenSSL |
| Encrypted files | `aesgcm://` (AES-256-GCM, random key and IV per file) | OpenSSL |
| Voice and video calls | DTLS-SRTP (RFC 5764, RFC 7714), ICE | Google WebRTC (BoringSSL) |
| Local storage | Credentials in the Keychain; database and files under iOS Data Protection | Apple |

Nothing is used for anything but protecting the user's own communication (no DRM, no obfuscation of code, no
cryptocurrency).

## What to answer in App Store Connect

App Store Connect → the app → **App Information** → **App Encryption Documentation** → **+**. The wording of the
dialogs may differ slightly from the summary below.

1. *Does your app use encryption?* **Yes.**
2. *Does it implement proprietary or non-standard algorithms?* **No.**
3. *Does it implement standard algorithms instead of, or in addition to, the encryption in Apple's operating system?*
   **Yes** (OpenSSL, libsignal, WebRTC).
4. *Will it be available on the French App Store?* This decides everything else, see below.

Apple's table ([source](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)):
standard algorithms outside the operating system need **only the French encryption declaration**, and only if the app is
distributed in France. No CCATS is needed because nothing is proprietary.

Before uploading anything, Apple asks for the **App Description** and the app's **availability** to be filled in first
("Without this information, Apple can't determine whether the app encryption documents are sufficient"). That is what the
"short description of the functionality and purpose of your app" prompt is about: use the store description, for example:

> Mintzo is a free, open-source messenger for XMPP, the open standard for instant messaging (RFC 6120). Sign in with an
> account on any XMPP server and chat with people on any compatible service.
>
> • One-to-one and group chats
> • End-to-end encryption with OMEMO, on by default when your contact supports it
> • Voice and video calls
> • Photos, videos, files, voice messages and location
> • Reactions, replies, edits and deletion
> • Push notifications
> • Free; optional tips support development
>
> Mintzo protects the connection to your server with TLS and, with OMEMO, encrypts messages and files end to end with the
> Signal protocol. It only uses published, standard algorithms (TLS, AES, SHA-2, Curve25519, DTLS-SRTP) from open-source
> libraries; it contains no proprietary cryptography.

## France: two ways out

French law (LCEN art. 30, decree 2007-663) puts the supply of cryptology means, secure communications included, under a
declaration to ANSSI. Apple enforces it for the French storefront.

**A. Leave France out of the availability** (App Store Connect → Pricing and Availability). No declaration, no
documents. French users cannot download the app from the App Store. It can be added later by doing B. Check whether the
overseas territories appear as separate countries in the list and decide about them too.

**B. Declare to ANSSI and upload the receipt.** Free, no fee. The steps come from the decree and from ANSSI's published
procedure as relayed by third parties (ANSSI's site was not reachable from the environment this was written in), so check
the current form and address on cyber.gouv.fr before sending.

1. Download ANSSI's form ("déclaration et demande d'autorisation d'opérations relatives à un moyen de cryptologie",
   annex 1) from cyber.gouv.fr → *Réglementation → Contrôles réglementaires de la cryptographie*, and tick the
   declaration of supply (*fourniture*) in France.
2. Attach a technical description of the cryptographic functions (the table above, plus key sizes and how keys are
   generated and stored), and ask for the **"grand public"** (mass-market) classification in the same file.
3. Send it by email to `controle@ssi.gouv.fr` with the subject `[formalités] <name> – Mintzo`, the editable form and the
   signed scan attached (the paper route to ANSSI's Paris address also exists).
4. ANSSI has one month. If it stays silent you may proceed, but ask for the **attestation** that confirms the
   declaration was made: that is the document Apple wants.
5. In App Store Connect upload the attestation under App Encryption Documentation. Apple expects to clear it in about
   two business days and then shows a **compliance code**.
6. Put the code in `project.yml` as `ITSEncryptionExportComplianceCode` and set `ITSAppUsesNonExemptEncryption: true`
   (Apple: the self-classification report for the US is not needed once Apple has the documentation). Without those
   keys, App Store Connect asks the encryption questions again with every build.

## Info.plist

`project.yml` sets `ITSAppUsesNonExemptEncryption: false`. Apple says `NO` is right when the app uses encryption
that is *exempt from the documentation requirements*; with France excluded (path A) that is the case, and the
questionnaire should end with "no documentation required". **Path A is the current choice: France has been removed
from the app's availability, so the key stays `false` and no further change is needed.** With path B the keys change as
in step 6. If App Store Connect's questionnaire ever concludes otherwise for this app, follow its conclusion.

If France is added back to the availability later, do B first: otherwise `false` would be wrong for French
distribution.

## United States

Mintzo is distributed from the US (App Store Connect uploads there), so the Export Administration Regulations apply to
the binary. The source code is published under the AGPL; publicly available encryption source code, and object code
built from it, is not subject to the EAR (the email notification that used to be required was dropped in March 2021).
That is one more reason for the repository to be public before the first submission (see
[`RELEASING.md`](RELEASING.md), "Licence and publishing"). If the repository stayed private, an annual
self-classification report to BIS would apply instead.
