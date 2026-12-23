# Architecture

## Targets

| Target | Role |
| --- | --- |
| `MacPrefApp` | SwiftUI single-window UI, small AppKit integrations, read coordination, and serialized mutation submission |
| `MacPrefCore` | Domain types, scoped file safety, background/default application/input method services, backup storage, localization |
| `MacPrefHelper` | Bundled one-shot executable for system-file quarantine and restore |
| `TestFixtures` / `FixtureBuilder` | Marked temporary environments and synthetic preview data; never packaged in the app |
| `MacPrefCoreTests` | Isolated maintenance, failure/recovery, localization, and language preference checks |
| `MacPrefAppTests` | Navigation, list filtering, module availability and confirmation tests |

No external package manager dependencies or legacy runtime are needed. Resource bundles and the helper travel inside the application bundle.

The workspace owns one native toolbar across navigation changes. It hosts permission actions, background reads, Wi-Fi batch actions and word paging. The sidebar opens Settings. MacPref checks live access and opens the authorization sheet automatically once per permission and signed build when entering a page that needs it. An explicit switch read or authorization action with missing access opens the sheet again even if macOS has already prompted or the user previously chose Later. Granting access and returning resumes a pending background switch read. Location requests follow Core Location authorization status. The Items menu opens backups from the latest operation.

## Application Support

MacPref stores personal modules and backups below `~/Library/Application Support/MacPref`. The privileged helper stores system backup records below `/Library/Application Support/MacPref`. Backup manifests refer to payloads by relative path and keep the original system paths and owner IDs.

The app validates directory type, owner, and permissions before opening module data or backups. Loading the module catalog creates the personal directory. Authorized maintenance creates the system backup directory as needed. Settings shows both locations.

## Optional feature packages

A package owns one user task and its local program. Navigation, shared native views, trusted system adapters, authorization, and recovery are provided by the host. The smallest unit is a task that makes sense to install on its own. Single and batch Auto-Join editing share validation and undo. Browsing Wi-Fi networks works independently of editing.

| Area | Installable tasks |
| --- | --- |
| Background items | Inspect files, read system registrations, quarantine files, reset background records |
| File associations | Query defaults, change defaults, repair icons and previews, lock associations |
| Wi-Fi | List and filter saved networks, edit Auto-Join and undo, remove saved networks |
| Chinese input | Inspect stores, create a learning-data backup, back up and clear learning data, browse and copy words, edit preferences, restart an input method, test candidates, compare learning files |

Quarantine requires file inspection, changing defaults requires lookup, Auto-Join editing requires the network inventory, and clearing learning data requires store inspection. Other optional tasks install independently. Settings lists modules and previews dependency changes. Shared backup history and restoration remain available with zero optional modules.

The signed resource bundle carries an offline source for every program. `FeatureStore` writes the actual installed programs to a per-user binary plist next to the backups. An exclusive module lock and atomic replacement cover the complete dependency change. A stale confirmation cannot overwrite another change. Loading validates installed bytes against the shipped catalog, refreshing only installed entries. JavaScriptCore evaluates approved programs as pure functions; it receives ordinary data and has no native callbacks. The host interprets their results through fixed Swift operations. Uninstall removes program bytes from this installation and releases its handlers. It leaves the shared native implementation, offline sources, permissions, system preferences, and user data in place.

## Saved Wi-Fi networks

`WiFiService` reads saved `CWConfiguration.networkProfiles` for every available Wi-Fi interface, including disabled and out-of-range profiles. Identity combines interface name, raw SSID bytes, and security type. Unidentified profiles remain visible and read-only; display names are never used to target changes. The snapshot contains no passwords and is not persisted outside isolated previews.

macOS may redact every saved SSID until the app has Location Services authorization. Such a snapshot remains distinct from an empty inventory: the page offers an explicit permission request or Location Services Settings, without displaying interchangeable unnamed toggles. `WiFiLocationAccess` retains a main-thread `CLLocationManager` solely for authorization status and `requestWhenInUseAuthorization`; it never requests coordinates or starts updates. Preview mode does not create a location manager. Packaging includes localized usage descriptions and the location resource entitlement on the main app, while retaining hardened runtime. Authorization changes and app activation trigger a fresh read.

`WiFiProfileAccess` isolates the nonpublic `disabled`/`setDisabled:` selectors, checks argument/return ABI before calling them, and treats missing capabilities as unknown or read-only. The nonpublic `payloadUUID` getter is also guarded; a missing management check disables writes. This adapter is an OS compatibility boundary and requires validation on supported macOS releases. It does not edit the known-networks plist, use KVC, remove/re-add networks, or touch the keychain.

Single and batch edits share one service. It checks the full selection before requesting network authorization. For each interface, the backend fetches a fresh configuration after authorization, revalidates the targets and commits once through CoreWLAN. Other profiles and their order are preserved. The service reads back each interface's edits before proceeding. A failure stops subsequent commits and reports verified changes separately.

The UI keeps the latest verified Auto-Join changes in memory for undo. Removal requires a separate confirmation listing the profiles and any known active connection. MacPref cannot undo removal. A disappearing interface or newly redacted matching profile prevents a positive removal report.

The fixture backend only reads/writes `wifi-networks.json` within the marked fixture Home. Tests cover the service through an in-memory backend and construct synthetic CoreWLAN configurations to verify byte/security targeting and preservation, without committing real network changes. Current connection badges depend on macOS returning an SSID; absent identity is not inferred to mean disconnected. Returning to the app refreshes a visible Wi-Fi page; no continuous monitor or scan is installed.

API references: [remembered profiles](https://developer.apple.com/documentation/corewlan/cwconfiguration/networkprofiles), [authorized configuration commits](https://developer.apple.com/documentation/corewlan/cwinterface/commitconfiguration(_:authorization:)), and [macOS Wi-Fi settings](https://support.apple.com/guide/mac-help/mh11935/mac).

Permission references: [macOS purpose description](https://developer.apple.com/documentation/bundleresources/information-property-list/nslocationusagedescription) and [location resource entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.personal-information.location).

## Operations and recovery

The workspace shows maintenance results with links to the corresponding backup records. System and personal file quarantine report their results independently. A verified switch backup remains available from the result when the subsequent reset fails or is canceled. Default application changes validate the confirmed file type and application against the current form before dispatch.

`AppState` owns navigation, selection, current reads, and the single mutation slot. Read operations execute outside the main thread. Submitted maintenance survives page navigation and disables conflicting operations. Per-scope file leases also guard overlapping processes. Administrator work goes through a bounded Codable request to the bundled helper, not an arbitrary shell command API.

`MaintenanceEnvironment` defines allowed user/system folders and validates fixture boundaries. `FileSafety` rejects links and unexpected types, rechecks object identity and SHA-256, and uses exclusive moves. `BackupStore` atomically records versioned stages so interruption remains visible. Background restores preflight every destination before moving anything; input restores first save current data and preserve rollback originals.

The input source picker lists enabled, selectable keyboard sources and checks the selected ID after a user action. The word browser waits for the shared inventory read before querying a page of entries. SQLite uses its backup API for committed WAL data. Models are treated as whole recognized datasets. Maintenance uses a separate allowlist of safe sources, validates the corresponding processes, stops them, checks quiet state before writes, and attempts to restore the original source afterward. Format and permission errors remain distinct from missing data.

## Language preference

`InterfaceLanguage` has stable raw values `system`, `en`, and `zh-Hans`, persisted under the app-owned `interfaceLanguage` preference. It does not write `AppleLanguages` or system preferences. `L10n` guards its effective override with a lock; nil follows the macOS preference order.

The language picker in Settings is disabled while a mutation is submitted. Changing language updates the SwiftUI environment and model observation, refreshes AppKit placeholders, and reloads rendered service descriptions. Each read carries a language revision: a stale result is discarded and repeated instead of reintroducing the previous language. Navigation IDs, paths, and selections are not recreated. Transient rendered result banners are dismissed; saved diagnostics retain their original language. The helper receives the current language in its typed request.

macOS-owned menu items and the Finder application name follow macOS's app language setting; the in-app selector updates MacPref's own interface immediately. Candidate test text, learned entries, filenames, identifiers, and backup schema are not translated.

## Distribution boundaries

`scripts/build.sh` resolves SwiftPM's output directory, stages a fresh bundle, embeds the resources and root license, and signs the helper and app. It replaces the previous bundle after verification and removes staging files on success. `verify.sh` checks deployment targets, architectures, scope, resources, runtime links, version and signatures.

`release.sh` packages the signed app in a ZIP and writes its release manifest and checksums. Public builds additionally require Developer ID signing, notarization, stapling, and Gatekeeper assessment.

## Open With

`AssociationService` discovers extensions from a starter list and app bundle declarations. It resolves each suffix through `UTType` and queries `NSWorkspace` once per distinct type for both the current default and candidate apps. A suffix is shown with a type only when a direct lookup resolves to that identifier. The catalog is built off the main thread and kept in memory. Manual lookups are included on subsequent refreshes during the session.

`AssociationCatalog` indexes the same rows by application path, counting each type once per installation. The default count is a subset of the supported count. Each view keeps its own search, sort, filters, and table layout. The edit flow checks the current type and previous default again before writing, verifies the result through `NSWorkspace`, and refreshes both views together.

## Background inventory

`BackgroundInventory` combines the scoped file scan and an explicit `sfltool dumpbtm` snapshot. The snapshot covers the current UID, shared system (-2), root (0), and records with unspecified scope. The main list groups services by resolved app path. Standalone launch files keep the executable name and service label across system record reads. The default view shows apps and services. Search and the type filter can also show developer records and empty configurations. When a registration changes the grouping of a selection, the inspector follows the unique row sharing its file or registration identity. The Items menu opens any unassociated records in the same inspector.

The file scan keeps readable launch configuration metadata even when the file is locked. Helper bundles are listed as directories and excluded from file quarantine. The Read Issues menu exposes permission errors on individual files and errors scanning entire launch directories.

A launch configuration and its uniquely referenced helper form one service, including a helper bundle when the configuration points to an executable directly in its `Contents/MacOS` directory. Legacy app ownership requires a matching `SMPrivilegedExecutables` declaration and matching helper contents. System registrations attach through matching configuration paths or a unique match of executable, service label, and scope. Each original file keeps its identity and quarantine eligibility.

App details include related records such as extensions and Dock tiles when an app path, a resolvable parent, or a unique bundle match identifies their owner. These records appear in details and search results. Service entries supply permissions, service state, and activity.

Developer registrations with the same developer identifier share one inventory row across account scopes. The inspector keeps each source record and its scope. Records with no reliable owner remain available in the unassociated records inspector. When present, their path, identifier, and registration UUID help identify them.

App and service permission uses the complete `allowed`/`disallowed` disposition tokens. A developer's displayed registration permission uses `enabled`/`disabled`. The inspector shows permission and scope on each registration and identifies the record behind Last Recorded Use. The system settings action opens the actual background controls. The file scan reads job state from launchd and checks its configuration path in the current GUI session or system domain. The inspector shows the main process and service observations apart from the launch configuration files. Empty launch configurations are excluded from residue detection.

On refresh, MacPref reads live executable paths for the current user. It recognizes the app bundle's main executable and the declared executable of a login helper in `Contents/Library/LoginItems`. If an app replaces its launcher with another executable in its `Contents/MacOS` directory, MacPref verifies the app job against the live PID and the bundle's declared launcher. An external helper needs an explicit system parent or a unique embedded registration reference and a live process that matches its bundle's executable. This evidence appears in the inspector alongside the states of the main process and each launchd service. Launch configuration ownership continues to determine the file actions.

System reads are explicit through the toolbar. System Records and Last Recorded Use appear after the first successful read. The inspector shows separate timestamps for observations and system records. The last successful registration data stays visible after a failed read, and a runtime refresh updates job observations without reading the protected registry.

The residue filter uses missing local executable, application, or registration paths as candidates for review. The inspector shows the missing paths next to their source. For these candidates the app-level quarantine shortcut targets manageable files with a missing launch target. Other files in the candidate can be selected explicitly in the inspector. The Actions menu in Background Items and the Items menu bar command share one system-wide reset. MacPref reads fresh registrations and verifies the saved switch backup under the user's maintenance lock. It invokes `sfltool resetbtm` in the signed-in user's session so macOS can present its authorization prompt. MacPref clears the captured snapshot after the command confirms the reset.

Backups & Restore lists switch backups alongside file and input backups. Restoration matches account scope, registration identity, and path against a fresh registration read. With Accessibility access, it sets the uniquely identified System Settings switches and reads the controls back. Removed, managed, or ambiguous items are skipped.
