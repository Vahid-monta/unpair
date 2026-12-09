# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-09

### Added

- Menu bar app (`MenuBarExtra` popover, no Dock icon) listing every paired Bluetooth device with its connection state and a manage switch.
- Per-device rules: Mac idle, no audio on the device's own output, lid closed (hidden on Macs without a lid), screen locked, combined with all or any, plus an optional daily time window.
- Actions: disconnect (verified by polling, one retry), opt-in mute of the Mac output with the previous mute state restored when the device reconnects, reconnect on unlock.
- Reconnect grace period: a device Unpair dropped that comes back is left alone for 10 minutes, so a manual power-on wins.
- Presets for headphones and speakers (idle and silent for 5 minutes, disconnect) and for keyboards, mice and trackpads (lid closed or screen locked, never idle).
- Bluetooth Low Energy only devices are shown greyed out and never acted on.
- Bluetooth permission is requested from an explicit onboarding button, off the main thread.
- Rule editor window: idle threshold (5, 10, 15, 30 minutes), launch at login (offered from an Applications folder, with a link to Login Items when approval is needed), pause for one hour, live status, recent activity log (last 50 events).
- Decisions logged with `os.Logger` (subsystem `io.github.vahid-almasi.unpair`).
- `--status` flag that prints the signals and paired devices the app sees.
- Settings stored as JSON in `~/Library/Application Support/Unpair/`.
- Rule engine in a separate `UnpairCore` library with unit tests.
- `scripts/build-app.sh` and a Makefile (`make app`, `make install` to ~/Applications) that need only the Command Line Tools.
- Homebrew formula that builds from source and ships an `unpair-install` helper, CI and release workflows.

[Unreleased]: https://github.com/vahid-almasi/unpair/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/vahid-almasi/unpair/releases/tag/v0.1.0
