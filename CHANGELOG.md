# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-09

### Added

- Menu bar app (no Dock icon) listing every paired Bluetooth device with its connection state.
- Per-device rules: Mac idle, no audio playing, lid closed, screen locked, combined with all or any, plus an optional daily time window.
- Actions: disconnect, mute the Mac output before and two seconds after disconnecting, reconnect on unlock.
- Presets for headphones and speakers (idle and silent for 5 minutes, disconnect and mute) and for keyboards, mice and trackpads (lid closed or screen locked, never idle).
- Settings window: device rule editor, idle threshold (5, 10, 15, 30 minutes), launch at login, pause for one hour, live status, recent activity log (last 50 events).
- `--status` flag that prints the signals and paired devices the app sees.
- Settings stored as JSON in `~/Library/Application Support/Unpair/`.
- Rule engine in a separate `UnpairCore` library with unit tests.
- `scripts/build-app.sh` builds an ad-hoc signed `Unpair.app` and zip with only the Command Line Tools.
- Homebrew formula that builds from source, CI and release workflows.

[Unreleased]: https://github.com/vahid-almasi/unpair/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/vahid-almasi/unpair/releases/tag/v0.1.0
