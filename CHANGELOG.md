# Changelog

Versions follow `dock/VERSION`. Dates are the commit dates; no versions have been tagged yet.

## Unreleased

- When `usageCommand` omits a provider, marks it `available: false` or returns it without quota values, Snikt keeps that provider's last quota value for up to 15 minutes; for providers returned without quota values, any `note` reason is shown in the usage popover.
- The direct Claude usage lookup is now **off by default**. Select **Claude (비공식)** in the settings window's agent list and confirm the warning to turn it on, or set `claudeDirectUsageEnabled`.
- The bundle ID changed from `lab.docklab` to `io.github.lokihost.snikt`, and the executable from `DockLab` to `Snikt`. macOS treats this as a new app, so permissions such as Accessibility must be granted again and start at login may need to be turned on again.
- On first launch, settings are copied from the old `lab.docklab` defaults domain and `~/Library/Application Support/DockLab` to the new locations. The old ones are left in place.
- Environment variables were renamed from `DOCKLAB_*` to `SNIKT_*`.
- Builds are signed with the certificate named in `SNIKT_SIGN_ID`, or ad hoc if it is not set. `SIGN_ID` is no longer used.
- Backups are now stored in `~/Library/Application Support/Snikt/backup`. Existing backups are not moved.
- `install.sh` now replaces an installed Snikt that has a different bundle ID, and no longer looks for the old `DockLab.app`.
- Added an English README, contributing guide, security policy, changelog and third-party notices.

## 0.11.1 — 2026-12-30

- Gemini (`agy`) sign-ins stored in the keychain are recognized, with a hint when signed out.
- Usage lookups: keychain token cached in memory, refresh retries fixed.
- Added bundled Claude, Codex and Gemini logos.

## 0.11.0 — 2026-12-30

- Added built-in AI usage lookups for Claude, Codex, Gemini and Grok.

## 0.10.3 — 2026-12-29

- The bar always uses a dark appearance; text and symbol halos removed.

## 0.10.2 — 2026-12-29

- Bar text and gauge colors chosen per light or dark appearance.

## 0.10.1 — 2026-12-29

- Removed the background plates behind usage and widgets; colors match the CPU and memory numbers.

## 0.10.0 — 2026-12-29

- **Renamed the app from DockLab to Snikt**, with a new icon. The installer replaced an installed `DockLab.app`.

## 0.9.2 — 2026-12-29

- Clearer auto-hide names and descriptions, and an Accessibility permission prompt.

## 0.9.1 — 2026-12-29

- Added the number of widgets per set and a new page indicator.

## 0.9 — 2026-12-29

- Added the settings window, four widgets (music, battery, next event, clock), a Grok logo and billing quota display.

## 0.8 — 2026-12-29

- Added start at login, smart auto-hide and download progress.

## 0.7 — 2026-12-29

- App drawer scrolling and drag paging, and repeated bounce while an app launches.

## 0.6 — 2026-12-29

- Three CPU and memory display styles; several `apps` blocks are merged into one.

## 0.5.1 — 2026-12-29

- CPU is measured again shortly after launch and after the bar reappears.

## 0.5 — 2026-12-29

- Better contrast for running indicators and text on transparent glass.

## 0.4 — 2026-12-29

- See the commit history.

## 0.3 — 2026-12-28

- See the commit history.

## 0.2 — 2026-12-28

- App icon.

## 0.1 — 2026-12-28

- First version with a version number and an install script.
