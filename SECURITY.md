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
