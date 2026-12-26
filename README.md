# Audiolyzer

A system-wide equalizer for macOS. It adjusts everything your Mac plays, with no audio driver to install.

**Status: early.** Sound passes through the app unchanged. The equalizer itself is next. See the [plan](docs/plan.html).

## Requirements

- macOS 26 or later
- Xcode 26 or later, to build it

## Install

```bash
./mac.sh install
```

This builds the app, signs it with your Apple Development certificate, puts it in Applications and opens it. Run it again to update; your settings are kept.

Without a certificate the app still works, but macOS asks for the audio permission again after every install.

## Use

1. Open Audiolyzer from Applications or the menu bar.
2. Turn on **Pass sound through Audiolyzer** and play something.
3. Allow **System Audio Recording** when macOS asks. Audio is processed in memory and never saved or sent.

macOS shows its recording indicator while this is on. Turn the switch off, or quit, to go back to normal sound.

The panel also shows measurements for testing. One skip per start is normal: it is the moment Audiolyzer takes over.

## Develop

```bash
swift test --package-path AudiolyzerKit
```

Open `Audiolyzer.xcodeproj` to work on the app. [ARCHITECTURE.md](ARCHITECTURE.md) explains how it fits together, and [LEARNINGS.md](LEARNINGS.md) lists Core Audio traps already found.

Watch the app's log while it runs:

```bash
/usr/bin/log stream --level info --predicate 'subsystem == "com.digster.audiolyzer" AND process == "Audiolyzer"'
```

## License

[MIT](LICENSE)
