# Audiolyzer

A system-wide equalizer for macOS. It adjusts everything your Mac plays, with no audio driver to install.

- Ten sliders for quick changes, or parametric bands on a draggable curve
- A remembered sound for each output, so headphones and speakers keep their own
- A preset for the Sony WH-1000XM5 included, and import of any [AutoEq](https://github.com/jaakkopasanen/AutoEq) file
- Automatic preamp and a limiter, so boosts don't distort
- Bypass at matching loudness, for fair comparisons
- Lives in the Dock, the menu bar or both

## Requirements

- macOS 26 or later
- Xcode 26 or later, to build it

## Install

```bash
./mac.sh install
```

This builds the app, signs it with your Apple Development certificate, puts it in Applications and opens it. Run it again to update; your presets and settings are kept.

Without a certificate the app still works, but macOS asks for the audio permission again after every install.

## Use

Turn the equalizer on and allow **System Audio Recording** when macOS asks. Sound is processed in memory and never saved or sent. macOS shows its recording indicator while the equalizer is active.

- **Other headphones:** on [autoeq.app](https://autoeq.app), pick your headphones, select **EqualizerAPO ParametricEq** as the equalizer app and download the file. Then choose Import AutoEq File in the preset menu, or drop the file on the window.
- **Calls:** Bluetooth headsets switch to a low-quality mode while their microphone is in use. Audiolyzer steps aside until the call ends.
- **Apps that should sound untouched:** add them in Settings > Apps.
- **Sony headphones:** turn off the EQ in Sony's phone app, or the two add up.

Presets are stored in `~/Library/Application Support/Audiolyzer/library.json`.

## Develop

```bash
swift test --package-path AudiolyzerKit
```

Draw every screen to images, without opening the app:

```bash
swift run --package-path AudiolyzerKit render-ui screens
```

Watch the app's log while it runs:

```bash
/usr/bin/log stream --level info --predicate 'subsystem == "com.digster.audiolyzer" AND process == "Audiolyzer"'
```

Open `Audiolyzer.xcodeproj` to work on the app. [ARCHITECTURE.md](ARCHITECTURE.md) explains how it fits together, and [LEARNINGS.md](LEARNINGS.md) lists Core Audio traps already found. The original [plan](docs/plan.html) has the reasoning behind the main decisions.

## Credits

The WH-1000XM5 preset comes from [AutoEq](https://github.com/jaakkopasanen/AutoEq), based on a measurement by oratory1990. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for its license.

## License

[MIT](LICENSE)
