# Architecture

## The big picture

```
Other apps ──> process tap ──> private aggregate device ──> real output (e.g. XM5)
               (mutes them)            │
                              RKKernelIOProc (C, real-time thread)
                              preamp → bands → limiter → start/stop fade
```

1. A Core Audio **process tap** captures what other apps play and can mute the original.
2. A private **aggregate device** combines the tap with the real output device, so one callback receives captured audio and fills the output buffer on the output's own clock.
3. The **render kernel** runs in that callback.

No driver is involved. The tap and the aggregate belong to the app's process, so if it dies, macOS removes them and unmutes everything.

## Parts

| Path | Role |
|---|---|
| `App/` | Entry point, main window, Dock and menu bar icons |
| `AudiolyzerKit/Sources/AudiolyzerUI/` | Views, `EqualizerModel` (state behind them), `AppIconSettings` |
| `AudiolyzerKit/Sources/AudioEngine/` | `EqualizerEngine` (state machine), `AudioHardware` (protocol) and its Core Audio implementation |
| `AudiolyzerKit/Sources/EQCore/` | Bands, response curve, presets, device profiles, AutoEq text format. No audio or interface code |
| `AudiolyzerKit/Sources/RenderKernel/` | C code for the audio thread |
| `AudiolyzerKit/Sources/render-ui/` | Developer tool: draws screens and the app icon |
| `Config/` | Build settings and `Info.plist` |
| `mac.sh` | Build, sign, install |

Dependencies point one way: `App` → `AudiolyzerUI` → `AudioEngine` → `EQCore` and `RenderKernel`.

## How a change reaches your ears

1. A view edits `EqualizerModel.settings`, which updates the device's profile in `PresetLibrary`.
2. The model saves the library half a second after the last change and tells the engine.
3. The engine asks for the current device's settings and turns them into filters with `FrequencyResponse`. The same type draws the curve and sets the automatic preamp, so display and sound cannot disagree.
4. `RKKernelSetEqualizer` hands them to the audio thread through a triple buffer, which crossfades to them over 20 ms.

## Engine states

```
off ──> listening ──(real sound heard)──> playing
           ^  │                             │  │
           │  └──(nothing plays, 20 s)──> idle <┘
           └── switching <──(output, rate, sleep or service changed; failed start)
                   │
                   ├──(rate below 32 kHz)──> callMode
                   └──(six failed starts)──> failed
```

- **Nothing is muted until real sound has come through the tap.** Without the recording permission a tap delivers exact zeros and no error. Muting first would silence the Mac.
- **Silence for 10 s while an app has sound open** closes the session and goes back to listening. If the tap broke, normal sound is back; if the app was paused, playback resumes from there.
- **Idle closes everything**, so the headset and the Mac can sleep.
- **On any device change the session closes at once** and reopens 250 ms after the last event.
- **Call mode:** Bluetooth headsets drop to 16 kHz while their microphone is in use. The engine lets go and resumes when the rate returns.

## Conventions

- **Audio thread rules.** Everything the callback touches lives in `RenderKernel`. Functions there are marked `nonblocking`, and `-Wfunction-effects` is an error, so an allocation or lock fails the build. Core Audio calls the C function directly; no Swift runs on that thread.
- **Blocking calls stay off the main thread.** `EqualizerEngine` is an actor on its own dispatch queue, because starting a tap blocks while the permission prompt is open.
- **Time is a parameter.** Engine methods take `at:`, so tests run without waiting.
- **Bands are only sorted for display.** Their stored order stays as imported.
- **Included presets are ordinary presets.** They are added when the library is first created and never again, so a removed one stays removed.
- **Repeated drawing checks visibility first** (`EqualizerModel.isAnyWindowVisible`). Drawing costs far more than processing the audio.
- **The Dock icon follows its setting only.** `AppIconSettings` is the one place that changes it, and it never allows both icons to be off.
- **Privacy in logs.** Never log device UIDs (they contain the Bluetooth MAC address) or device names.

## Testing

- `EQCoreTests` compares the curve with AutoEq's published data for the XM5.
- `RenderKernelTests` feeds buffers straight to the C code.
- `AudioEngineTests` drives the state machine with `FakeAudioHardware`, and plays tones through the real kernel.
- `AudiolyzerUITests` covers the model, the icon rules and the spectrum.
- After touching threading, also run `swift test --sanitize=thread --scratch-path .build/tsan`.
- Interface changes: run `render-ui` and look at the images.
- Real devices need the installed app. While playing, it logs a health line every minute.

## Signing

macOS ties the audio permission to the bundle ID and signing certificate. `mac.sh` picks the first valid certificate, so no team ID is stored in the repository. It also checks that `NSAudioCaptureUsageDescription` reached the built app, because without it macOS denies capture without asking.
