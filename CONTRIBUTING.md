# Contributing to Snikt

Issues and pull requests are welcome, in English or Korean.

## Build and test

You need macOS 26 or later on Apple silicon, with the macOS 26 SDK (Xcode 26 or later, or the matching command line tools). There are no other dependencies. Run from the repository root:

```sh
dock/build.sh    # creates dock/Snikt.app (ad-hoc signed)
dock/test.sh     # logic tests; must end with 0 failures
```

`test-install.sh` checks `install.sh` with fake apps in a temporary folder. It never touches `/Applications`. It needs a real code signing certificate, because `install.sh` refuses ad-hoc signed apps:

```sh
SNIKT_SIGN_ID="Certificate Name" ./test-install.sh
```

To try a build without touching your own settings or the system Dock's restore file, point it at an empty folder:

```sh
SNIKT_SUPPORT_DIR="$(mktemp -d)" dock/Snikt.app/Contents/MacOS/Snikt
```

## Source layout

| Path | Contents |
|---|---|
| `dock/Core.swift` | Logic that does not depend on the screen: settings, layout, drag decisions, Dock restore |
| `dock/Usage.swift` | Built-in AI usage parsers and collectors |
| `dock/main.swift` | Bar, menus, settings window, app drawer, widgets |
| `dock/test/main.swift` | Logic tests |
| `dock/restore-dock.sh` | Restores the system Dock |
| `dock/VERSION` | Version number |
| `install.sh` | Builds and installs to `/Applications` |
| `assets/icons/` | App icon, provider logos, icns script |

## Proposing a change

1. For anything larger than a small fix, open an issue first so we can agree on the approach.
2. Branch from `main` with a prefix such as `feat/`, `fix/` or `docs/`.
3. Add a test to `dock/test/main.swift` that fails without your change. Every bug fix and new behavior needs one.
4. Make sure `dock/build.sh` and `dock/test.sh` pass. Warnings are errors; fix the code rather than relaxing the flags.
5. If you change behavior or settings, update both `README.md` and `README.ko.md`, and add a line under "Unreleased" in `CHANGELOG.md`.
6. Open a pull request that says what changed, why, and how you checked it. Add a screenshot for visual changes.

If you add an icon or other third-party file, record its source and license in `assets/icons/SOURCES.md` and `THIRD_PARTY_NOTICES.md`.

Contributions are licensed under the [MIT License](LICENSE). Report security problems as described in [SECURITY.md](SECURITY.md), not in a public issue.
