# Contributing to MacPref

English and Simplified Chinese are both welcome. For a bug, include the macOS version, processor, app version, source revision if available, steps and expected behavior. Describe permission states without attaching raw system reports. Follow [Security](SECURITY.md) for private reports.

## Working locally

Use macOS 26 or later and Swift 6. The project uses system frameworks and SwiftPM. The [English](README.md) and [Chinese](README.zh-CN.md) guides show how to build a preview with synthetic data.

```sh
bash scripts/test.sh
bash scripts/build.sh
bash scripts/verify.sh dist/MacPref.app
bash scripts/test-packaging.sh
```

- Make a focused change on a branch. Put system adapters and file handling in `MacPrefCore`, interface changes in `MacPrefApp` and regression cases in the corresponding test suite.
- Add failure and cancellation tests using fixtures or an in-memory backend. The test suite should run without changing live settings or requesting administrator access.
- Update both [language catalogs](LOCALIZATION.md) for user-facing text. Check light and dark appearances, keyboard focus, narrow windows and the language switch.
- For file operations, recheck identity and scope before writing. Preserve recovery copies when an operation fails. Keep the helper limited to its typed requests. See [architecture](docs/ARCHITECTURE.md).
- Explain user-facing changes in the [changelog](CHANGELOG.md). Distinguish fixture results from checks on a real Mac.

## Before opening a pull request

Review `git diff --cached` and run `python3 scripts/source-archive.py` with the intended files staged. The check uses Python 3.9+ and Git. The app itself does not require Python.

Use sample names and fake networks in screenshots. Remove usernames, real file paths, SSIDs, learned text and signing details. Do not upload backups, raw background records, crash reports or built apps in a source change.

Contributions use the project's [MIT license](LICENSE). Please follow the [community guidelines](CODE_OF_CONDUCT.md).
