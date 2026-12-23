# Validation status · 0.1.0

This source preview has been exercised locally on Apple Silicon with macOS 27.2 and Swift 6.4.2. The minimum deployment target is macOS 26.0.

| Check | Local result | Scope |
| --- | --- | --- |
| Core tests | 121 passed | Fixtures, data handling, Wi-Fi batch removal and partial failures, recovery and localization |
| App tests | 31 passed | Navigation, permission prompts by build, automatic and manual background access sheets, word filters, input source selection and Wi-Fi confirmation logic |
| Native interface | Spot checked | Search focus, toolbar menus, table widths, Open With navigation, permission rows, the switch access sheet with simulated authorization and learning data selection |
| Universal 2 | Built and verified | Both the app and helper contain arm64 and x86_64 slices |
| Packaging | Locally signed | Resource, version, deployment target and package checks |

The test suite uses temporary data and simulated backends for changes to system settings. Local read-only checks also covered application associations and background items. The screenshots use sample associations.

## Outstanding checks

- GitHub-hosted CI, native Intel execution and hands-on testing on macOS 26.
- Actual Wi-Fi edits, default-app changes, Accessibility writes, administrator cancellation and system-file recovery on a disposable setup.
- Real input source changes and system permission prompts, input data changes across system versions, complete VoiceOver navigation and a fresh-machine installation.
- Developer ID signing, Apple notarization and Gatekeeper assessment for any public binary.

See the [release checklist](docs/RELEASE_CHECKLIST.md). Record additional checks with the source revision and scope. Keep machine-specific inventories and private logs out of this file.
