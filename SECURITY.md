# Security policy

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's
[private vulnerability reporting](https://github.com/vggonz/mintzo/security/advisories/new) ("Report a vulnerability"
in the Security tab). Do not open a public issue or pull request for a vulnerability.

Include the affected version or commit, the steps to reproduce it and its impact. If the report concerns the protocol
implementation, say which server and client were involved.

Reports are acknowledged when received, and the reporter is kept informed until a fix is released. Reporters are credited
in the release notes unless they prefer not to be.

## Supported versions

Only the latest release, and the `main` branch, receive security fixes.

## Scope

In scope: the Mintzo app and the packages in this repository, including the TLS engine, the OMEMO implementation, the
handling of data received from the network, the notification service extension and the workflows in `.github`.

Out of scope: vulnerabilities in third-party libraries (report them to their maintainers, although a report that affects
how Mintzo uses them is welcome here), in XMPP servers and in Apple platforms.

## Threat model and known limitations

Mintzo protects messages in transit with TLS and, where OMEMO is on, end to end. It does not defend against a compromised
phone, and some metadata is visible to the server by design. These limitations are known and documented rather than
hidden:

- **Data at rest.** The database (which also holds the OMEMO identity and sessions), the downloaded files and the
  avatars live in one directory that is excluded from device backups and protected by iOS Data Protection with the class
  `completeUntilFirstUserAuthentication`. They are encrypted by the system until the first unlock after a restart and
  readable by the app, and by anything running with its privileges, afterwards, also while the screen is locked (the
  notification extension needs that). Mintzo does not encrypt the database or the attachments any further. Passwords are
  kept in the Keychain (`AfterFirstUnlockThisDeviceOnly`).
- **What OMEMO covers.** Message bodies only, including the links of encrypted files. The server still sees who talks
  to whom and when, message ids and the elements outside the body: reply references (the id and author of the message
  answered), reactions, delivery receipts, read markers and typing notifications. A conversation is encrypted by default
  only when the contact publishes OMEMO keys; otherwise messages go unencrypted, with a visible notice. Device keys are
  trusted on first use unless the contact already has a verified device, and the device lists come from the server, so
  verify the keys of contacts who matter.
- **The server is trusted for metadata.** The roster, presence, avatars, profiles, group membership and history come
  from the user's XMPP server, and Mintzo cannot check them. The operator of that server sees the account's contacts and
  activity.
- **Link previews** are off by default. When on, the device contacts the linked site, which sees its IP address and the
  time. The host is checked (public `https` hosts only, with limits on size, time and redirects) when the request is
  made, so in theory a name that resolves to a different address between that check and the connection (DNS rebinding,
  a time-of-check to time-of-use gap) is not caught.
- **Supply chain.** The direct dependencies are pinned to exact versions (binary frameworks also by checksum) and the
  workflows pin third-party actions by commit SHA, but `Package.resolved` is not committed: transitive dependencies are
  resolved when the app is built, and a re-tagged upstream release would be taken without notice. The release workflow
  compiles and signs the app in a single job, so the distribution key is in a temporary keychain while the packages are
  built. No package uses build-tool plugins or macros, and the validation that would stop a new one is not skipped.
  Building unsigned first and signing afterwards would reduce the exposure and is not done yet.
