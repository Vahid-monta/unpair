# Unpair

Unpair is a tiny macOS menu bar app that disconnects Bluetooth devices from your Mac when you are not using them, so the devices can power themselves off and keep their battery.

## Why this exists

My Sony WH-1000XM3 headphones kept dying overnight. The cause was not the headphones, it was the Mac: it never sleeps (AI agents and long running jobs keep it awake), so the headphones stay connected forever. The XM3 has no wear sensor, and it only turns itself off after a while *without a connection*. As long as the Mac holds on to them, they sit there connected and silent until the battery is empty.

The fix is simple: when the Mac has been idle and nothing has played audio for five minutes, drop the Bluetooth connection. The headphones notice they are alone and switch off on their own. Unpair also mutes the Mac before and right after disconnecting, so whatever plays next does not suddenly come out of the laptop speakers.

## Works for any Bluetooth device

Headphones are the hero case, but every paired device gets its own rule:

| Device | Default rule |
| --- | --- |
| Headphones, speakers, other audio | Mac idle **and** no audio for 5 minutes: disconnect and mute |
| Keyboard, mouse, trackpad, game controller | Lid closed **or** screen locked: disconnect, reconnect on unlock |
| Anything else | Mac idle for 15 minutes: disconnect |

Triggers can be combined freely (all or any of them):

- Mac idle for 5, 10, 15 or 30 minutes
- No audio playing for that long (audio devices only)
- Lid closed
- Screen locked
- Only within a time window, for example 22:00 to 07:00

Input devices never get the idle trigger, because you would have no way to wake the Mac once your keyboard and mouse are gone.

Actions: disconnect, mute the Mac output (audio devices), reconnect on unlock (lid and lock rules).

## Install

### Homebrew (recommended)

```sh
brew install vahid-almasi/tap/unpair
open $(brew --prefix)/opt/unpair/Unpair.app
```

The formula builds Unpair from source on your Mac. A locally built app carries no quarantine flag, so it opens without Gatekeeper warnings even though it is not notarized. To see it in Spotlight and Launchpad:

```sh
ln -sf $(brew --prefix)/opt/unpair/Unpair.app /Applications/Unpair.app
```

### Manual download

1. Download `Unpair-x.y.z.zip` from [Releases](https://github.com/vahid-almasi/unpair/releases) and unzip it.
2. Move `Unpair.app` to `/Applications`.
3. The app is ad-hoc signed, not notarized (no paid Apple developer account). Remove the quarantine flag once:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Unpair.app
   ```
   or right click the app, choose Open, then confirm.

### Build from source

Only the Xcode Command Line Tools are needed (Swift 6), no Xcode:

```sh
git clone https://github.com/vahid-almasi/unpair.git
cd unpair
swift test                 # rule engine tests
scripts/build-app.sh       # build/Unpair.app and build/Unpair-x.y.z.zip
open build/Unpair.app
```

## Using it

Click the headphones icon in the menu bar. Every paired device is listed with its connection state. Open a device's submenu to manage it, disconnect it right now, or edit its rule. **Settings** has the rule editor, launch at login, pause for one hour, and a log of the last 50 things Unpair did.

`Unpair.app/Contents/MacOS/Unpair --status` (or `unpair --status` with Homebrew) prints what the app sees: idle time, audio, lid, lock and every paired device.

## How it works

Every 30 seconds (and immediately when the screen locks or unlocks) Unpair reads a few cheap system values:

- **Idle time**: `HIDIdleTime` from `IOHIDSystem` in the I/O Registry, the same number `ioreg` shows.
- **Audio playing**: whether the default output device is running (`kAudioDevicePropertyDeviceIsRunningSomewhere`), or `coreaudiod` holds a power assertion with the `audio-out` resource (what `pmset -g assertions` shows). Silence is counted from the later of the last audio and the moment the device connected, so a device you just turned on gets a fresh grace period.
- **Lid**: `AppleClamshellState` on `IOPMrootDomain`.
- **Screen lock**: the login session's `CGSSessionScreenIsLocked` flag plus the `com.apple.screenIsLocked` notifications.
- **Devices**: `IOBluetoothDevice.pairedDevices()`, classified by their Bluetooth Class of Device.

The rule engine (`Sources/UnpairCore`) is plain Swift with no system calls; the app injects these values into it and carries out the actions it returns. Disconnecting uses `IOBluetoothDevice.closeConnection()`, the same call as `blueutil --disconnect`. After an action Unpair waits two minutes before retrying the same device, and a device that reconnects starts a fresh rule cycle.

## Privacy and permissions

- **No network access.** Unpair never opens a connection, has no analytics, no update checks.
- **Bluetooth**: macOS asks once for Bluetooth access, needed to list and disconnect devices.
- **Nothing else**: no Accessibility, no Screen Recording, no microphone. Idle time and audio state come from system counters, not from watching your input or audio.
- Settings (`config.json`) and the activity log (`activity.json`) live in `~/Library/Application Support/Unpair/`. Delete that folder to reset.

## Limitations

- Disconnecting is a request; a device may reconnect by itself (some headphones retry). Unpair will disconnect it again once the rule holds for the full period.
- Launch at login uses `SMAppService`, which works best when the app lives in `/Applications`.
- Not notarized. Builds from source (Homebrew) avoid the Gatekeeper prompt.

## Development

```sh
swift build
swift test
swift scripts/make-icon.swift   # regenerate Resources/AppIcon.icns
```

Layout: `Sources/UnpairCore` (models, rule engine, persistence, fully unit tested), `Sources/Unpair` (AppKit and SwiftUI app plus the IOKit, CoreAudio and IOBluetooth adapters), `Tests/UnpairCoreTests` (swift-testing), `packaging/homebrew/unpair.rb` (tap formula).

## License

MIT, see [LICENSE](LICENSE).
