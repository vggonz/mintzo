# Tips ("Support Mintzo")

Mintzo is free. People who want to support it can leave a tip from **Settings → Support Mintzo**:

| Tip | Product id | Type | Price you set |
|---|---|---|---|
| Coffee | `com.denibol.mintzo.donation.coffee` | Consumable | 1.29 € (see "Prices" below) |
| Star | `com.denibol.mintzo.donation.star` | Consumable | 6.49 € |

Both can be bought as many times as the person likes. Neither unlocks anything. After a tip, a badge with the number of
coffees and stars appears under the user's name in Settings and in their profile, and next to the "Support Mintzo" row.

They are plain StoreKit 2 in-app purchases: no server, no account, no extra entitlement and no change to the signing
profile. The wording in the app is "tip", not "donation", on purpose (see "App Review").

## What to set up in your Apple account

Do this once, in this order. None of it needs a new build.

1. **Paid Apps Agreement.** App Store Connect → Business → Agreements. Accept the *Paid Apps* agreement (the free-apps
   one you already have is not enough), then fill in the **bank account** and the **tax forms** it asks for. The status
   must be *Active*. Until it is, the products do not load, not even in TestFlight.
2. **EU trader status.** Business → Compliance (Digital Services Act). Declare whether you are a *trader*. A developer
   who earns money from the app, tips included, normally is, and then the address, phone and email you give are shown
   on the app's page in the EU storefronts. Without a declaration the app is withdrawn from the EU.
3. **Small Business Program** (recommended). Business → Programs. Apple's commission falls from 30 % to 15 % for
   developers under 1 M USD a year. Approval applies from the next fiscal month.
4. **Create the products.** App Store Connect → your app → Monetization → In-App Purchases → **+**. For each tip:
   - Type: **Consumable**.
   - Reference name: `Coffee` / `Star` (internal).
   - Product ID: exactly the ids in the table above. **A product id can never be reused, even after the product is
     deleted**, and the app looks for these two strings (`Packages/MintzoCore/Sources/MintzoCore/Donations.swift`).
   - Availability: all countries (the default).
   - Price: pick the base country (Spain) and the price point; Apple fills in every other storefront.
   - App Store localization: add **English** and **Spanish**, each with a display name and a description
     (`Coffee` / `Café`, `Star` / `Estrella`, and a one-line description such as "A small thank-you").
   - Review information: a **screenshot** of the Support Mintzo screen (take one on the phone from TestFlight) and, in
     the notes, the sentence in "App Review" below.
   - Leave *Family Sharing* off. The status must reach **Ready to Submit**; *Missing Metadata* means something above
     is still empty.
5. **Attach them to a version.** The first time, in-app purchases are reviewed together with an app version: on the
   version page (iOS App → the version) → *In-App Purchases and Subscriptions* → select both → submit with the app.
   Later changes can be submitted on their own.
6. **App ID check.** Certificates, Identifiers & Profiles → Identifiers → `com.denibol.mintzo` → Capabilities: *In-App
   Purchase* is ticked by default. If it was ever unticked, tick it and regenerate the app's provisioning profile
   (`DIST_PROFILE`); otherwise the existing profile keeps working and nothing in the entitlements changes.

### Prices

Apple only sells its own price points. For the euro they end in `.x9` at this range, so **1.30 € and 6.50 € do not
exist**: the closest are **1.29 €** and **6.49 €**. The list is in the price menu; if you need other values, pick the
nearest one it offers. The app never hardcodes a price: it shows what the App Store returns, in the person's currency.

What reaches you, roughly (Spain, 21 % VAT is included in the price, then Apple's commission):

| Price | Net of VAT | With 15 % commission | With 30 % commission |
|---|---|---|---|
| 1.29 € | 1.07 € | ≈ 0.91 € | ≈ 0.75 € |
| 6.49 € | 5.36 € | ≈ 4.56 € | ≈ 3.75 € |

Other countries use other VAT rates and the price follows the exchange rate. Tax on the income is yours; ask an
adviser about how tips are declared.

## Testing

TestFlight builds buy in the **sandbox**: the purchase sheet says *[Environment: Sandbox]* and nobody is charged. Install
the build from TestFlight, open Settings → Support Mintzo, and buy a coffee and a star.

- If both buttons stay disabled with "Tips aren't available right now", the products did not load: the agreement is not
  active yet, a product is not *Ready to Submit*, the product id is misspelled, or the app is a SideStore build (those
  cannot sell anything).
- A test purchase is flagged as a test and counts in the badge **only in a TestFlight build**. The same phone running
  the App Store version later does not show it, so tips made while testing do not show up in the released app.
- Test tips stay in the Keychain across reinstalls (on purpose, see below), so TestFlight builds keep showing them. The
  App Store build never counts them.

## How the badge is kept

- Consumable purchases cannot be restored by the App Store, so the app keeps its own record of every tip: one item per
  StoreKit transaction in the **iCloud Keychain** (`DonationVault`). It survives reinstalling the app, follows the
  person to their other devices when iCloud Keychain is on, and two devices adding tips at once cannot overwrite each
  other (one item per tip). Signing out of an XMPP account does not touch it.
- `DonationLedger` (MintzoCore, tested on Linux) counts each transaction id once, treats a refund as final (a refunded
  tip stops counting even if an older copy of it turns up later) and separates test purchases from real ones.
- `DonationStore` listens to `Transaction.updates` from the moment the first window appears, so a purchase that
  completes while the app was closed (Ask to Buy approved by a parent, a payment that was interrupted) or a refund is
  picked up. A transaction is told to the App Store as finished only after the record has been kept, so a failed
  Keychain write is retried at the next launch instead of losing the tip.
- The badge is **local**: it is not sent to contacts or to any server. Nothing in XMPP can prove a tip, and a badge
  anyone can claim would mean little. If you ever want contacts to see it, that needs a signed claim checked by a
  server of yours; it is deliberately not part of this change.

## App Review

Apple allows tips for the developer as consumable in-app purchases, as long as they unlock nothing and the app does not
steer people to another way of paying. Therefore:

- Keep the wording to *tip* / *support*. "Donation" suggests fundraising, which Apple reserves for approved nonprofits.
- Do not add a link to GitHub Sponsors, Ko-fi, PayPal or similar inside the app.
- Review notes for the in-app purchases: *"Optional tips for the developer. They are consumable, can be bought
  repeatedly and unlock nothing: the whole app is free. They only add a badge with the number of tips to the user's own
  Settings screen."*
- The privacy questionnaire needs no extra entry: Apple handles the payment and Mintzo keeps the count only on the
  person's own devices.

## Known limits

- The first purchase flow has only been checked by reading the StoreKit documentation: the code has not been compiled on
  macOS or run on a device yet.
- A refund is noticed when the app next starts (or when the App Store delivers it); until then the tip still counts.
- The Keychain item stores only the product kind, the transaction id and the date. A person with a jailbroken device can
  edit their own badge; that harms nobody.
