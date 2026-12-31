**English** | [한국어](README.ko.md)

<div align="center">

<img src="assets/icons/snikt.png" width="128" height="128" alt="Snikt app icon">

# Snikt

**A Liquid Glass app bar for the edge of your screen — a macOS Dock replacement**

macOS 26 or later · Apple silicon · version 0.11.1

</div>

Snikt draws a bar made of several separate Liquid Glass blocks (`NSGlassEffectContainerView` · `NSGlassEffectView`). Next to your apps you can show the remaining quota of your AI tools and a few widgets. The bar always uses dark glass with light text, whatever the system appearance is.

By default Snikt leaves the system Dock alone. Turn on [replacement mode](#replacing-and-restoring-the-system-dock) if you want it to take the Dock's place.

<div align="center">

<img src="assets/screenshots/bar.png" width="100%" alt="Snikt bar with pinned apps, AI usage, battery and clock widgets">

<img src="assets/screenshots/settings.png" width="520" alt="Snikt settings window">

<sub>Demo setup with sample usage values.</sub>

</div>

> [!IMPORTANT]
> If you hid the system Dock and want it back, run `dock/restore-dock.sh` from the repository root. See [Replacing and restoring the system Dock](#replacing-and-restoring-the-system-dock).

## Contents

- [Requirements](#requirements)
- [Build](#build)
- [Install](#install)
- [Replacing and restoring the system Dock](#replacing-and-restoring-the-system-dock)
- [Features](#features)
- [AI usage lookups](#ai-usage-lookups)
- [Permissions](#permissions)
- [Settings](#settings)
- [Known limitations](#known-limitations)
- [Uninstall](#uninstall)
- [Contributing, security, changelog](#contributing-security-changelog)
- [License](#license)

## Requirements

- macOS 26 or later on Apple silicon
- Xcode 26 or later, or the matching command line tools with the macOS 26 SDK (`xcode-select --install`). The build only needs `swiftc`, not the Xcode app.
- The app's interface is in Korean only. This README gives the Korean label next to each menu item you need.

## Build

Run from the repository root.

```sh
dock/build.sh            # creates dock/Snikt.app
open -g dock/Snikt.app
```

- The app is signed ad hoc by default. To sign with a certificate, set `SNIKT_SIGN_ID` to its name. List your certificates with `security find-identity -v -p codesigning`.
- macOS may treat every ad-hoc build as a different app, so permissions such as Accessibility can be lost after a rebuild. Signing with the same certificate each time keeps them.

## Install

With a code signing certificate (a self-signed one made with Keychain Access's Certificate Assistant is fine), run from the repository root:

```sh
SNIKT_SIGN_ID="Certificate Name" ./install.sh
open -g /Applications/Snikt.app    # first install only
```

Without a certificate, copy the built app yourself. If you already have Snikt installed, quit it and delete the old app first.

```sh
dock/build.sh
ditto dock/Snikt.app /Applications/Snikt.app
open -g /Applications/Snikt.app
```

- `install.sh` refuses to install an ad-hoc signed app, because that would drop permissions you already granted.
- `install.sh` saves the existing `/Applications/Snikt.app` as a zip in `~/Library/Application Support/Snikt/backup/apps` (change it with `BACKUP_DIR`) before replacing it. If Snikt was running, it is quit and the new version is started.
- Snikt has no icon in the Dock or the menu bar. **Right-click the bar** for settings and to quit.
- A copy in `/Applications` registers itself to start at login by default (`startAtLogin`).

## Replacing and restoring the system Dock

### Restoring

The easiest way is to right-click the bar and turn off **원래 Dock 숨기기** (Hide the system Dock). If you cannot use the app, run the restore script from the repository root:

```sh
dock/restore-dock.sh
```

The script puts back the saved original values, applies them with `killall Dock`, and deletes the restore file. If there is no restore file it changes nothing and says so. If you start Snikt again while `replaceSystemDock` is `true`, the system Dock is hidden again.

### What replacement mode does

Turn it on by right-clicking the bar and choosing **원래 Dock 숨기기**, or by adding `"replaceSystemDock": true` to `config.json` and choosing **설정 다시 읽기** (Reload settings).

1. Snikt saves the current `autohide` and `autohide-delay` values of `com.apple.dock` (`null` for missing keys) to `~/Library/Application Support/Snikt/dock-restore.json`. An existing file is not overwritten.
2. It writes `autohide=true` and `autohide-delay=1000`, then applies them with `killall Dock`.
3. The bar is placed right up to the edge of the screen.

The system Dock is restored automatically (keys that did not exist are deleted) when:

- you turn off **원래 Dock 숨기기**
- Snikt quits normally or receives `SIGTERM` or `SIGINT`
- Snikt starts after a crash with `replaceSystemDock` off or with a broken settings file

If reloading finds an error in the settings file while the app is running, Snikt keeps the last valid settings and Dock state and only reports the error.

## Features

### Bar and layout

- Place the bar at the **bottom, top, left or right**.
- Adjust icon size (32–96), glass transparency (0–80%) and magnification on hover. If the bar runs out of room, icons shrink down to 24 pt.
- Block types are pinned apps (`apps`), running apps that are not pinned (`running`) and AI usage (`usage`).
- Recently quit unpinned apps (up to 3), minimized windows (needs Accessibility) and folder stacks each get their own glass plate.
- Hovering over an icon shows its name in a glass balloon.
- Running apps show their **CPU and memory use** under the icon. CPU is a percentage of all cores; memory is actual use (`phys_footprint`) as a percentage of physical memory. Values turn orange at 50% and red at 80%.
  - Choose between one line of numbers (`number`, default), a mini gauge (`gauge`, exact values in the name balloon) and a gauge with numbers on hover (`hybrid`).
  - Totals include helpers inside the app bundle, system helpers such as WebKit, open/save panels and Quick Look, and processes the app started, including commands run in a terminal.

### Launching and arranging apps

You edit pinned apps directly on the bar, as in the system Dock. Changes are saved to `config.json` at once and other keys are kept. A broken settings file is never overwritten.

| To do this | Do this |
|---|---|
| Reorder | Drag a pinned icon. The app drawer stays first and the Trash stays last. |
| Pin an app | Drag an icon from the `running` block, or an `.app` from Finder, onto the app block. |
| Unpin an app | Drag the icon at least 60 pt away from the bar and drop it. Dropping it near the bar cancels. |
| Make a folder | Drop an icon on the **middle 50%** of another icon, or choose **옵션 ▸ 새 폴더에 넣기** (Options ▸ Put in new folder). |
| Take an app out of a folder | Drag it out of the open folder, or choose **옵션 ▸ 폴더에서 빼기** (Options ▸ Remove from folder). |
| Open a file with an app | Drop files or folders on the app's icon. |
| Trash | Drop items on it to move them to the Trash. Right-click to open it or to empty it (asks first). |

- **Folders**: the tile shows four installed apps in a 2×2 grid. Click it to open a five-column glass panel, which scrolls once it is taller than 60% of the screen. Click the name in the panel to rename the folder. A folder with one app left is dissolved, and an empty one disappears. Finder cannot be unpinned or put in a folder.
- **Launch bounce**: an icon bounces until its app has started (at least once, at most 8 seconds). It does not bounce when Reduce Motion is on.
- **Right-click menu**: running apps offer their window list (needs Accessibility), show all windows, hide/show (`⌥` hides others) and quit (`⌥` force quits, except Finder). Apps that are not running offer open. The **옵션** (Options) submenu has keep in Dock, open at login, show in Finder and the folder commands.
- **Modifier clicks**: `⌘`-click shows the app in Finder. `⌥`-click hides the active app, or switches to another app and hides the previous one. `⌥⌘`-click switches and hides all other apps.

To find an app's bundle ID, run `mdls -name kMDItemCFBundleIdentifier /Applications/AppName.app`.

### App drawer

The first slot of the pinned apps opens a full-screen grid of your apps.

- **Sources**: `.app` files in `/Applications`, `/System/Applications`, `~/Applications` and their direct subfolders. Each bundle ID appears once.
- **Layout**: 7 columns × 5 rows over blurred glass (fewer on small screens), with page dots.
- **Search**: start typing part of a name. `Return` opens the first result.
- **Change page**: two-finger scroll, mouse wheel, dragging an empty area, the left and right arrow keys, or the page dots.
- **Close**: `Esc`, click an empty area, open an app, or click the drawer button again.
- **Organize**: drag icons to reorder them (hold one at the left or right edge to change page) or drop one on another to make a folder. Right-click and choose **Dock 에 추가** (Add to Dock) to pin an app. App files are never deleted.
- **Storage**: the layout is saved separately in `~/Library/Application Support/Snikt/drawer.json`. Newly installed apps are added at the end, and a broken file is not overwritten.

### Folder stacks

Right-click an empty part of the bar and choose **폴더 스택 추가 (다운로드 등)…** (Add folder stack), or add one in the settings window.

- Sort by name, date modified, date added or kind, and view as a grid or a list. An open stack shows up to 40 items.
- A `~/Downloads` stack shows a thin progress bar while something is downloading and bounces once when it finishes (not with Reduce Motion). If Snikt cannot read the folder, this is silently turned off.

### Widgets

Four widgets can sit on their own glass plate next to the bar. All are off at first.

| Widget | Shows |
|---|---|
| Music (`music`) | Playback info and controls for Music or Spotify when it is running. Snikt never launches them. |
| Battery (`battery`) | Charge of the built-in battery and connected devices |
| Next event (`calendar`) | Your next calendar event. Click to open Calendar. |
| Clock (`clock`) | Time and date |

Widgets switch between small and wide sizes to fit the space. If more are on than `widgetsPerSet` allows, or space runs out, they are split into sets; click the dots at the end or scroll to change sets. Widgets that are off run no timers, watchers or notification subscriptions.

### Auto-hide

| Mode | Behavior |
|---|---|
| Always visible (`never`, default) | The bar is never hidden. |
| Smart (`smart`) | Hides only when a normal app window on the current space of the main display overlaps the bar. |
| Always hide (`always`) | Hides when the pointer leaves and appears when it touches the screen edge. |

While hidden, touching the outer 2 pt of the screen edge slides the bar in over 0.25 seconds. It slides out over 0.3 seconds, 0.4 seconds after the pointer leaves. It does not hide while a menu or popover is open or during a drag.

### Settings window and menu

- **설정…** (Settings) window: appearance and layout (size, transparency, position, auto-hide, CPU and memory display, magnification), widgets (on/off, order, number per set), folder stacks, AI usage, Accessibility, start at login, hiding the system Dock, and the settings file.
- **Right-click menu**: size, transparency, position, auto-hide, magnification, widgets, add folder stack, start at login, hide the system Dock, settings, refresh usage now, open the settings file, reload settings, quit.

## AI usage lookups

When `usageCommand` is empty (the default), Snikt checks the remaining quota of the AI tools you are signed in to every 5 minutes. Providers that are not installed or have no sign-in are hidden. There are two exceptions: if `agy` is installed without a sign-in you see a sign-in hint, and if the only `grok` CLI found is not Grok Build you see a note saying Grok Build is needed.

| Provider | Default | Files and keychain items read | Commands run | Addresses Snikt contacts itself |
|---|---|---|---|---|
| Claude (`claude`) | **Off** | OAuth token in `$CLAUDE_CONFIG_DIR/.credentials.json` (default `~/.claude`). If missing or expired, the keychain item `Claude Code-credentials` | `/usr/bin/security` (keychain) | `https://api.anthropic.com/api/oauth/usage` |
| Codex (`codex`) | On | In `$CODEX_HOME` (default `~/.codex`): whether `auth.json` exists, and the quota (`token_count`) lines at the end of recent `sessions/**/*.jsonl` files | None | None |
| Gemini (`gemini`) | On | Whether `~/.gemini/antigravity-cli/antigravity-oauth-token` or a keychain item named `gemini` exists (the secret is not read) | `/usr/bin/security`, `agy -p /usage` | None (`agy` makes its own requests) |
| Grok (`grok`) | On | Whether `~/.grok/auth.json` exists (contents are not read) | `grok usage --json` | None (`grok` makes its own requests) |

> [!WARNING]
> **The direct Claude lookup is unofficial.** It sends this Mac's Claude sign-in token to an address that Anthropic does not document, and it may be blocked or change at any time. Select **Claude (비공식)** in the settings window's agent list and confirm the warning to turn it on, or set `claudeDirectUsageEnabled`. While it is off, Snikt does not read the credentials file or the keychain item and sends no request; Claude appears on the bar only if your `usageCommand` reports it.
>
> When it is on, the token is sent only to the address above, and neither the token nor the response body is written to files, logs or the screen. macOS may ask once for keychain access. If you deny it, Snikt does not ask again until you choose **사용량 지금 갱신** (Refresh usage now).

If you set `usageCommand`, the built-in lookups are turned off and the command's output is used instead. It runs without a shell every 5 minutes and must exit with code 0 within 30 seconds.

- Click the block to see reset times, a status note per provider and the time of the last update. Token columns for today and the last 30 days appear only when there are values.
- Right-click the block or its popover to show or hide providers (`hiddenProviders`).
- Provider icons are chosen in this order: the file in `icons`, the icon of the installed app (`claude`, `codex`, `gemini`), the bundled logo (`claude`, `codex`, `gemini`, `cursor`, `grok`), then a letter badge.
- Missing values are shown as `—`. If an update fails, the last values are kept (for built-in lookups, up to 15 minutes) and the popover shows the reason.

<details>
<summary><b>JSON format expected from usageCommand</b></summary>

Standard output must be a JSON array like this:

```json
[
  {
    "provider": "claude",
    "label": "Claude",
    "available": true,
    "session": {"leftPct": 72, "resetsAt": 1798443429000},
    "weekly": {"leftPct": 96, "resetsAt": 1798966800000},
    "tokens": {"today": 1200000, "last30d": 350000000}
  },
  {
    "provider": "cursor",
    "label": "Grok",
    "available": true,
    "session": null,
    "weekly": null,
    "billing": {"totalPercentUsed": 4.85, "cycleEnd": 1799113364000},
    "tokens": {"today": 50000, "last30d": 1200000}
  }
]
```

- `provider`, `label` and `available` are required. Everything else may be missing or `null`.
- `leftPct` is the percentage left (0–100) and `resetsAt` is the reset time in epoch milliseconds.
- If both `session` and `weekly` are missing and `billing.totalPercentUsed` is present, the quota shown is `100 − totalPercentUsed`, clamped to 0–100, and its reset time is `billing.cycleEnd` (epoch milliseconds).
- `note` (optional string) is shown in the popover as the reason when a provider has no quota values.
- Providers with `available` set to `false` are hidden unless they had a quota value within the last 15 minutes; a provider that is omitted or returned without quota values likewise keeps its last quota value for up to 15 minutes. Unknown fields are ignored.
- Malformed items are skipped and counted in the popover. If no item is usable, the update counts as failed.

</details>

## Permissions

Launching, quitting and pinning apps, folder stacks and the app drawer need no extra permission. What the AI usage lookups read is listed under [AI usage lookups](#ai-usage-lookups).

| Permission | Why it is needed |
|---|---|
| Accessibility (optional) | Window lists, showing and restoring minimized windows, notification badges from the system Dock |
| Automation: `System Events` (optional) | The open at login option for an app |
| Automation: `Finder` (optional) | Emptying the Trash when `~/.Trash` cannot be read directly. Full Disk Access is not required. |
| Automation: `Music`, `Spotify` (optional) | The music widget |
| Calendars (optional) | The next event widget |

- **Accessibility**: Snikt asks once, on first launch, and records that in `accessibilityPrompted` in the `io.github.lokihost.snikt` defaults domain. Later you can open System Settings with **권한 허용…** (Allow) on the **손쉬운 사용** (Accessibility) row of the settings window. Everything else works without it.
- **Calendars**: if you deny access, the widget only shows a note. Ad-hoc signed builds may lose the permission each time you reinstall.
- The **battery and clock widgets** need no extra permission.
- **System Dock**: outside replacement mode, Snikt only reads the Dock's position, size and auto-hide values.

> [!WARNING]
> The command in `usageCommand` runs with your user account's permissions. Only use commands you trust.

## Settings

Settings are stored in `~/Library/Application Support/Snikt/config.json`, which is created with default values on first launch. After editing it by hand, choose **설정 다시 읽기** (Reload settings). If the file is broken, Snikt does not overwrite it and locks editing.

| Key | Default | Meaning |
|---|---|---|
| `blocks` | `apps` (Finder, Safari, System Settings), `running`, `usage` | Blocks in order, left to right or top to bottom |
| `usageCommand` | `[]` | Empty: use the built-in lookups. Otherwise use this command's JSON output. The first value is an absolute path and the rest are arguments. |
| `claudeDirectUsageEnabled` | `false` | Look up Claude usage directly at an unofficial address. See [AI usage lookups](#ai-usage-lookups). |
| `icons` | `{}` | Icon file for each provider (the `provider` value) |
| `replaceSystemDock` | `false` | Hide the system Dock and use its place |
| `startAtLogin` | `true` | Start at login. Applies only to a copy in `/Applications`, and never turns an item back on that you turned off in System Settings. |
| `hiddenProviders` | `[]` | Providers to hide |
| `appearance` | see below | Look and behavior of the bar |
| `stacks` | `[]` | Folder stacks: `path`, `sortBy` (`name`, `dateModified`, `dateAdded`, `kind`), `viewMode` (`grid`, `list`) |
| `widgets` | all four off | Which widgets (`music`, `battery`, `calendar`, `clock`) are on, and their order |
| `widgetsPerSet` | `"2"` | Most widgets in one set: `"auto"` (split only when space runs out), `"1"`, `"2"` or `"3"` |

Keys in `appearance`:

| Key | Default | Meaning |
|---|---|---|
| `iconSize` | `44` | 32–96 |
| `opacity` | `1.0` | Glass opacity from 0.2 to 1.0, matching 0–80% transparency in the menu. Icons and text are always opaque. |
| `position` | `"bottom"` | `bottom`, `top`, `left` or `right`. Anything else is an error. |
| `hideMode` | `"never"` | `never`, `smart` or `always`. If missing, the older `autoHide` value is used (`true` means `always`). |
| `magnification` | `false` | Magnify icons on hover |

Numbers out of range are set to the nearest limit.

The CPU and memory display style is stored in `defaults`, not in the settings file. Change it in the settings window, or run this and choose **설정 다시 읽기**:

```sh
defaults write io.github.lokihost.snikt resourceStyle number   # number | gauge | hybrid
```

<details>
<summary><b>Example config.json</b></summary>

```json
{
  "blocks": [
    {"type": "apps", "apps": ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", {"folder": "Tools", "apps": ["com.apple.dt.Xcode", "com.apple.ActivityMonitor"]}]},
    {"type": "running"},
    {"type": "usage"}
  ],
  "usageCommand": ["/usr/local/bin/my-usage", "--json"],
  "claudeDirectUsageEnabled": false,
  "icons": {"cursor": "~/Pictures/my-icon.png"},
  "replaceSystemDock": false,
  "startAtLogin": true,
  "hiddenProviders": [],
  "appearance": {"iconSize": 44, "opacity": 1.0, "position": "bottom", "hideMode": "never", "magnification": false},
  "stacks": [{"path": "~/Downloads", "sortBy": "dateAdded", "viewMode": "grid"}],
  "widgets": [
    {"type": "music", "enabled": false},
    {"type": "battery", "enabled": false},
    {"type": "calendar", "enabled": false},
    {"type": "clock", "enabled": false}
  ],
  "widgetsPerSet": "2"
}
```

The path in `usageCommand` is only an example. Use the absolute path of your own command.

</details>

<details>
<summary><b>Rules for blocks</b></summary>

- `apps`: one plate of pinned apps and app folders. Mix bundle ID strings and `{"folder": "Name", "apps": ["bundle.id", ...]}` objects. Add `title` for a label. Folders cannot be nested. Apps that are not installed are skipped.
- `running`: running apps that are not in the `apps` block or its folders. Drawn once.
- `usage`: AI usage. Drawn once.
- If there are several `apps` blocks or an old `{"type": "trash"}` block, Snikt backs up the original to `~/Library/Application Support/Snikt/backup/` and merges them into the first `apps` block.

</details>

## Known limitations

- Replacement mode cannot reserve screen space, so maximized windows and windows that reach the edge go under the bar.
- The bar appears on the main display only.
- With very many apps, icons shrink to 24 pt; if they still do not fit, both ends are cut off.
- Attention requests from other apps (`requestUserAttention`) are not detected, because macOS has no public API for them.
- Notification badges, window lists and restoring minimized windows need Accessibility. Without it they are silently left out.
- To add up CPU and memory of system helpers and WebKit, Snikt looks up a private macOS function (`responsibility_get_pid_responsible_for_pid`) at run time. If it is missing, some helpers may not be counted.
- The usage and widget blocks cannot be dragged. Change widget order in the right-click menu or the settings window.
- Clicking an app whose windows are all minimized sends it a reopen event. If the app does not restore its windows, the macOS default applies.
- The built-in lookups show only remaining quota and reset times, not token counts or costs.
- `agy -p /usage` may also start your agy MCP servers, every 5 minutes.
- The Codex quota is read from local session files, so it is as of the last time you used Codex.
- `SIGKILL` (`kill -9`) or a power loss skips restoring the Dock. See [Restoring](#restoring).

## Uninstall

1. Right-click the bar, turn off **원래 Dock 숨기기** (Hide the system Dock) and **로그인 시 자동 시작** (Start at login), then choose **Snikt 종료** (Quit).
2. Delete the app.

   ```sh
   rm -r /Applications/Snikt.app
   ```

3. To delete your settings, layout and backups as well, run this. It cannot be undone.

   ```sh
   rm -r ~/Library/Application\ Support/Snikt
   defaults delete io.github.lokihost.snikt
   tccutil reset All io.github.lokihost.snikt    # resets permissions granted to the app
   ```

If the system Dock is still hidden, run the [restore script](#restoring) before deleting your settings.

## Contributing, security, changelog

- Building, testing and proposing changes: [CONTRIBUTING.md](CONTRIBUTING.md)
- Reporting a vulnerability: [SECURITY.md](SECURITY.md)
- Release history: [CHANGELOG.md](CHANGELOG.md)

## License

[MIT](LICENSE). Sources and licenses of the third-party logos in the app are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
