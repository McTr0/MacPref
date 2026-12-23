# Security

## Reporting

If available, use **Security → Report a vulnerability** on the project repository. Otherwise choose **Request a private channel** when opening an issue. Share only the request in public. Keep technical details, learned text, paths, network names, backups and credentials private. See [GitHub's private reporting guide](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability).

如需报告安全问题，请优先使用仓库的私密报告功能。若入口不可用，请使用「申请私密联系」模板。公开内容中请勿包含复现细节、网络名、词条、路径或备份。

During the source preview, fixes target the current main branch. Include the source revision in a private report when possible. There is no automatic updater. Current validation status is recorded in [VALIDATION.md](VALIDATION.md).

## Boundaries

The app is unsandboxed because its maintenance features inspect and modify specific locations outside an app container. The bundled helper runs once after administrator authorization for scoped system-file quarantine and restore. File operations revalidate directory scope, owner, object identity, and backup records. Resetting macOS login and background records invokes the fixed system command in the signed-in user's session, where macOS authorizes the request.

Background switches are backed up from a fresh registration read in the signed-in user's data directory. MacPref requests Accessibility access once on the first visit that requires it. The page links to the macOS authorization setting while access is limited. MacPref uses this access for the corresponding controls in System Settings, matches items using registration identity and path, and reads each value back after a change. System background data reads and resets have their own on-demand authorization.

Wi-Fi Auto-Join uses a separate, on-demand macOS network settings authorization in the app process. Targets are revalidated after authorization using interface, SSID bytes, security, and previous state, and managed or unsupported profiles cannot be edited. A guarded runtime adapter accesses CoreWLAN's nonpublic per-profile flag; OS changes may make it unavailable. The app does not read Wi-Fi passwords or directly rewrite Wi-Fi preference files. Each submitted change is read back before success is reported; Wi-Fi settings are not part of file backups and can be reversed with the same toggle or in System Settings.

Location Services authorization may be needed to unredact Wi-Fi names. MacPref requests it once on the first affected Wi-Fi visit and offers a settings shortcut after denial. The app has the location resource entitlement and localized purpose descriptions, but never starts location updates, requests coordinates, or stores coordinates. Denial keeps unidentified networks read-only. Synthetic previews do not create a location manager or request authorization.

Backups contain original data and are not additionally encrypted. System backups use a separate root-owned directory. The app does not upload, collect, or remotely process any data. SHA-256 checksums detect changes; they are not a substitute for provenance or access controls. A user with control of the account or root can alter user-owned data and binaries; this is not protection against a compromised Mac.

Symbolic links, unsupported file types, unknown input method formats, restore conflicts, and incomplete operations are handled conservatively. Maintenance can still affect application behavior or fail during operating-system updates and races. Isolated test coverage does not establish correctness for every private input method format or macOS release.

## Distribution

Do not distribute ad-hoc CI/local builds as notarized releases. Use Developer ID Application signing with hardened runtime, notarize, staple, validate the ticket, and assess with Gatekeeper using the public release script. Never advise disabling Gatekeeper or removing quarantine attributes as an installation step. Keep signing identities and notarization profiles outside the repository.
