# Contributing to Mintzo

Bug reports, feature requests and pull requests are welcome. This document describes how the repository is organized,
how to run the tests and which conventions the code follows.

Vulnerabilities must be reported privately; see [SECURITY.md](SECURITY.md).

## Getting started

```sh
git clone https://github.com/vggonz/mintzo.git
cd mintzo
./scripts/test-core.sh   # MintzoCore tests (Docker, runs on Linux)
./scripts/test-tls.sh    # MintzoTLS tests (Docker, runs on Linux)
```

Building the app needs macOS with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen); see
[Building](README.md#building) in the README. [Architecture](README.md#architecture) describes the packages and how they
fit together.

## Where code goes

| Kind of change | Location |
|---|---|
| Models, storage, decisions that do not need an Apple framework | `Packages/MintzoCore`, with tests |
| TLS and cryptographic primitives | `Packages/MintzoTLS`, with tests |
| XMPP modules, account session, OMEMO, notification catch-up | `Packages/MintzoXMPP` |
| Call media and CallKit | `Packages/MintzoCalls` |
| Screens and view models | `Mintzo/Features/<area>` |
| Code that the app and the notification extension both compile | `Mintzo/Shared` (no app-only types) |

Keep logic that can be expressed without Apple frameworks in MintzoCore. It is the only part that is tested on Linux,
and pure functions over library-free types are easy to cover. The app reads the database and the observable account
session; it does not call the XMPP library directly.

## Tests

- Run `./scripts/test-core.sh` for every change in MintzoCore and `./scripts/test-tls.sh` for MintzoTLS. Both suites
  must pass.
- Add tests for behavior a change introduces or fixes. Prefer extending the existing test files.
- MintzoXMPP, MintzoCalls and the app depend on Apple frameworks and cannot be built on Linux. If a change touches them
  and cannot be compiled locally, say so in the pull request so that a maintainer can run the compile check.

## Conventions

- **Language.** Source code, comments, documentation, commit messages and issues are written in English. Only
  user-facing strings are localized.
- **Strings.** Add new UI text to `Mintzo/Resources/Localizable.xcstrings` (keyed by the English text) with its Spanish
  translation; a string without a translation in some language is shown in English there. Text shown by the system
  (permission prompts and similar) goes in `Mintzo/Resources/InfoPlist.xcstrings`. Fixes to the other translations
  are welcome as pull requests. Every language listed under `CFBundleLocalizations` in `project.yml` has an entry.
- **Style.** Follow the surrounding code. Comment only what is not evident from the code, usually the reason for a
  decision rather than what the code does. `.editorconfig` defines indentation and line endings.
- **Concurrency.** MintzoCore builds in the Swift 6 language mode. The app and MintzoXMPP use Swift 5 with targeted
  strict concurrency; keep the XMPP library behind the account session.
- **Protocol behavior.** Never degrade silently: an encrypted conversation must not fall back to clear text, and
  authentication must not proceed without TLS. Treat everything that comes from the network as untrusted, including
  names, sizes, timestamps and ids.
- **Commits.** One logical change per commit, with a short imperative subject ("Fix the crash when tapping a
  notification") and a body that explains why when the reason is not obvious.
- **Dependencies.** Versions are pinned. A new dependency must be compatible with the AGPL-3.0 and is declared in the
  package manifest and in `project.yml`.

## Adding support for an XMPP extension

1. Read the XEP and decide what belongs in MintzoCore: parsing into a library-free value, the rules that decide whether
   an input is accepted, and the storage.
2. Add a migration when the schema changes. Migrations are append-only and never edited once released.
3. Implement the stanza handling as a Martin module in `Packages/MintzoXMPP` and register it in `XMPPAccountSession`.
   Advertise the namespace through the module's `features` so that it is included in the entity capabilities.
4. Reject input that does not come from who the protocol says it must come from (the account itself, a roster contact or
   the room), and bound anything a remote party can make large.
5. Add tests in MintzoCore for the parsing, the rules and the storage.
6. Update the table of [supported standards](README.md#supported-standards).

## Pull requests

- Describe what changes and why, and how it was verified.
- Keep a pull request focused; unrelated cleanups belong in their own.
- By contributing, you agree that your contribution is licensed under the [AGPL-3.0](LICENSE).
