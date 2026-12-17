# Installing Mintza on your iPhone (no Mac, no paid account)

Test device: iPhone 12 Pro, iOS 27.3. Account: free Apple ID (Personal Team).

## Requirements

- iPhone with **Developer Mode** enabled (Settings → Privacy & Security → Developer Mode).
- [iLoader](https://github.com/nab138/iloader) on your Linux machine (installs SideStore and generates the *pairing file*).
- **LocalDevVPN** (App Store) on the iPhone, needed so SideStore can refresh from the device itself.
- Recommended: a **dedicated Apple ID** for sideloading.

## Steps

1. Run the **Build IPA** workflow on GitHub Actions and download the `Mintza-unsigned.ipa` artifact (deleted after 3 days).
2. Connect the iPhone over USB, open iLoader, sign in with your Apple ID and install **SideStore**.
3. On the iPhone: Settings → General → VPN & Device Management → trust your profile.
4. In SideStore, import the pairing file if asked and add the Mintza `.ipa` (*My Apps → +*).
5. SideStore renews the profile every 7 days (needs LocalDevVPN active and network access).

## Free account limits

- At most **3 active apps** (SideStore + Mintza + 1).
- At most **10 new App IDs per 7 days** (which is why the app uses no extensions).
- **7-day** profiles: when they expire the app stops launching until renewed.
- No Push Notifications, App Groups, iCloud or Associated Domains.

## Known issues

- If installation fails with a "maximum App IDs" error, wait for the 7-day counter to expire or use another Apple ID.
- After an iOS update you may need to regenerate the pairing file with iLoader.
