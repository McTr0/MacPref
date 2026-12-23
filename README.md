# MacPref

[简体中文](README.zh-CN.md) · [MIT](LICENSE) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

**A native macOS utility for the everyday system preferences macOS makes hard to manage** — clean up orphaned **Login Items & Background Items**, **batch forget saved Wi-Fi networks** and toggle Auto-Join, manage **Open With / default apps** by extension or app, and **back up, inspect, or reset macOS Chinese input method learned words**.

Runs 100% locally with no account, no telemetry, no third-party dependencies and no persistent privileged daemon.

**macOS 26+ · Swift 6 · Native SwiftUI · English & Simplified Chinese · v0.1.0 Preview**

![Open With showing seven sample file types and their default apps](docs/images/open-with-en.png)

*Open With groups extensions that share a file type (UTI). Changing the default app for JPEG clearly previews all affected extensions before applying.*

## What problems does MacPref solve?

### 1. Leftover macOS Login Items & Background Items (`LaunchAgents` / `LaunchDaemons`)
Uninstalled an app, yet it still lingers in **System Settings → General → Login Items & Extensions → Allow in the Background**?
- Inspect `LaunchAgents`, `LaunchDaemons`, and `PrivilegedHelperTools` grouped by owning app, alongside live running process state.
- Spot **orphaned / leftover background items** whose target executable or app path no longer exists, and safely **quarantine (with backup & restore)** instead of blindly deleting files.
- Read macOS background registrations (`sfltool dumpbtm`), sync matching System Settings background switches, and reset background records (`sfltool resetbtm`) with a verified switch backup so you can restore desired switches afterward.

### 2. Batch remove saved Wi-Fi networks & toggle Auto-Join
macOS System Settings only lets you forget saved Wi-Fi networks one by one.
- List, search, and filter all saved Wi-Fi profiles across interfaces by Auto-Join status.
- **Batch toggle Auto-Join** on or off for multiple networks at once, with one-click **Undo** for the last change.
- **Batch remove / forget saved Wi-Fi networks** in one confirmation and one network authorization prompt, with clear warnings if the currently connected network is selected. Managed profiles stay safely read-only; MacPref never reads Wi-Fi passwords.

### 3. Manage default apps & "Open With" file associations without Finder tedium
Tired of opening Finder **Get Info → Open With → Change All** for every file extension?
- Browse file associations **By Type** (extension / UTI) or **By App**, see all extensions sharing a single type (such as `.jpg`, `.jpeg`, `.jpe`), and query any missing extension directly by typing `.ext` or picking a file (`⌘O`).
- Preview every affected extension before confirming a default-app change.
- Includes optional advanced repairs for **refreshing broken file icons / previews** and **locking file associations**.

### 4. Fix & maintain macOS built-in Chinese Input Method (Pinyin / Stroke lexicons)
Built-in macOS Chinese Pinyin or Stroke input method getting sluggish, suggesting typos or unwanted learned words, or stuck needing a restart?
- Switch between enabled input sources and **browse or search learned words** across Simplified Pinyin, Simplified Stroke, and Traditional Pinyin lexicons.
- **Back up, selectively clear, or restore** supported lexicons and dynamic language models (individually, by type, or by Simplified/Traditional script)—every restore automatically backs up your current data first.
- **Restart a stuck Chinese input method** (`SCIM` / `TCIM`), test candidate output, and compare learning files before and after changes.

### 5. Local Backups, Conflict Checks & Modular Features
- Review quarantine and learning-data backups in **Backups & Restore**, inspect conflicts before restoring, or move eligible backups to the Trash.
- Open **Settings (`⌘,`) → Feature Modules** to enable or uninstall optional task modules offline—even with all optional modules removed, backup history and restore remain available.

## Quick start

### Download preview release (Universal 2)
Download the latest pre-release from [GitHub Releases](https://github.com/McTr0/MacPref/releases).

> **Note on signing:** `0.1.0` pre-release binaries are locally ad-hoc signed and **not Apple notarized**. If you prefer not to run an unnotarized binary, build directly from source below. See [Validation status](VALIDATION.md) for tested checks and remaining limits.

### Build from source
Install Xcode or Command Line Tools with the macOS 26 SDK or later. From the directory containing `Package.swift`, run:

```sh
bash scripts/build.sh
open dist/MacPref.app
```

The build script packages the app, its helper, and language resources with a local ad-hoc signature and zero external Swift package dependencies. For a Universal 2 (`arm64` + `x86_64`) build, run `bash scripts/build.sh --arch universal`.

## Feature overview

| Page | Key workflows |
| --- | --- |
| **Background Items** | Inspect running processes, launch files, and orphaned residues by app; hide/show the detail inspector from the rightmost toolbar button; read and toggle matching System Settings background switches. |
| **Wi-Fi Networks** | Search and filter saved networks; right-click to copy name, toggle Auto-Join, or remove; check multiple networks for batch Auto-Join or batch removal from the `…` toolbar menu or context menu. |
| **Open With** | Search `.jpg` or press `⌘O` to pick a file; switch between **By Type** and **By App**; preview shared extensions before changing a default app; access icon repair and association locking in Advanced Repair. |
| **Chinese Input** | Switch enabled input sources, search learned words, back up and selectively clear/restore Pinyin/Stroke lexicons and models, restart the input method, and compare learning files. |
| **Backups & Restore** | Inspect saved file, switch, and learning-data backups, review restore conflicts, restore individual backups, or move eligible backups to the Trash. |

Press `⌘F` to search the current list, `⌘R` to refresh, and `⌘,` to open Settings.

Open With starts from common extensions and declarations in the standard Applications folders. Counts only cover the types in the list. In **By Type**, enter a missing extension with a leading dot and press Return to query macOS directly. The file picker uses the extension only.

## Permissions, privacy & recovery

- **Background Items** shows running processes and launch files without Accessibility access. When access is missing, opening Background Items for the first time or choosing **… → Read Background Switches** opens an authorization sheet. The read resumes when you return to MacPref after granting access. Reading system registrations, resetting background records, and quarantining system files require administrator authorization on demand.
- **Wi-Fi Networks** may need Location Services to display network names and network authorization for edits. MacPref never reads passwords or requests coordinates. Managed networks stay read-only. Some controls depend on nonpublic macOS behavior.
- **Chinese Input** may need Full Disk Access to read protected lexicons and models. Maintenance may temporarily switch to ABC and restart the input method. Restoring learning data backs up the current data first.
- **Backups** can contain private files and learned words. Personal data lives in `~/Library/Application Support/MacPref/`. System backups live in `/Library/Application Support/MacPref/Backups/`. MacPref adds no separate encryption. Backups do not cover all settings, including Wi-Fi and default apps.

Review **Settings → Permissions** to see why each permission is used. If you defer a request, use the access button on that page later. macOS requests administrator or network authorization only when an operation requires it.

Choose learning data individually, by type, or by script. Simplified Chinese includes eligible Pinyin and Stroke lexicons and the Simplified Chinese model. Switching input sources leaves the cleanup selection unchanged.

The word browser lists Simplified Pinyin, Simplified Stroke, and Traditional Pinyin with their entry counts or availability. **Clear Record** discards only the current session’s reference and comparison results and leaves learning data intact.

## Development & isolated preview

```sh
bash scripts/test.sh
fixture_home="$(swift run FixtureBuilder)"
bash scripts/build.sh --preview "$fixture_home" --language en
open "dist/MacPref Preview.app"
```

Preview uses synthetic files, input data, and Wi-Fi profiles, skips real default-app changes, and never invokes the privileged helper. Open With can still show apps installed on your Mac—check screenshots before sharing them.

[Architecture](docs/ARCHITECTURE.md) · [Localization](LOCALIZATION.md) · [Dependencies](DEPENDENCIES.md) · [Changelog](CHANGELOG.md) · [Release guide](docs/RELEASING.md)
