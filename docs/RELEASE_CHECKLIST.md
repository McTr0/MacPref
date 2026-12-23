# Release acceptance checklist

Record actual results and dates in `VALIDATION.md`; unchecked items are not implied to pass.

- [ ] Version and clean committed source match the intended tag.
- [ ] All isolated tests and both native macOS 26 CI jobs pass on the release commit.
- [ ] Built-in language switching works both ways, follows the system, and survives relaunch.
- [ ] Long paths, tables, confirmation sheets, minimum window, light/dark appearance, keyboard use, and accessibility labels are reviewed.
- [ ] Background quarantine/restore, input backup/clear/restore, conflicts, permissions, cancellation, and interrupted recovery are checked with fixtures.
- [ ] Real administrator authorization acceptance/refusal/cancellation and system-file restoration are separately tested on disposable data.
- [ ] Real input source/process handling and actual supported learning datasets are tested with a verified rollback plan.
- [ ] Real default-app changes, icon refresh/rebuild, and association locking are separately verified.
- [ ] macOS 26 and current macOS, Apple Silicon and Intel runtime status are recorded honestly.
- [ ] Universal slices, minimum OS, resources, helper, license, and code signatures pass verification.
- [ ] Public binary signing, notarization, stapling, Gatekeeper, and fresh-machine extraction pass.
- [ ] Checksums and release manifest match the exact final artifacts.
- [ ] GitHub private vulnerability reporting and branch/CI protection are enabled.
- [ ] Draft release notes include unresolved limits; final publication is reviewed by a maintainer.
