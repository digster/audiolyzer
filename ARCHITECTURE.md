# Architecture

## The big picture

```
Other apps ──> process tap ──> private aggregate device ──> real output (e.g. XM5)
               (mutes them)            │
                              RKKernelIOProc (C, real-time thread)
```

1. A Core Audio **process tap** captures what other apps play and can mute the original.
2. A private **aggregate device** combines the tap with the real output device, so one callback receives captured audio and fills the output buffer on the output's own clock.
3. The **render kernel** runs in that callback.

No driver is involved. The tap and the aggregate belong to the app's process, so if it dies, macOS removes them and unmutes everything.

## Parts

| Path | Role |
|---|---|
| `App/` | SwiftUI app: `EngineModel` mirrors engine state and stores settings, `EngineStatusView` draws plain values |
| `AudiolyzerKit/Sources/AudioEngine/` | `PassthroughEngine` (state machine), `AudioHardware` (protocol) and its Core Audio implementation |
| `AudiolyzerKit/Sources/RenderKernel/` | C code for the audio thread |
| `Config/` | Build settings and `Info.plist` |
| `mac.sh` | Build, sign, install |

Dependencies point one way: `App` → `AudioEngine` → `RenderKernel`.

## Engine states

```
off ──> listening ──(real sound heard)──> playing
           ^                                │
           └── switching <──(output or rate changed)
                   │
                   └──(rate below 32 kHz)──> callMode
```

- **Nothing is muted until real sound has come through the tap.** Without the recording permission a tap delivers exact zeros and no error. Muting first would silence the Mac.
- **On any device change the session closes at once** and reopens 250 ms after the last event.
- **Call mode:** Bluetooth headsets drop to 16 kHz while their microphone is in use. The engine lets go and resumes when the rate returns.

## Conventions

- **Audio thread rules.** Everything the callback touches lives in `RenderKernel.c`. Functions there are marked `nonblocking`, and `-Wfunction-effects` is an error, so an allocation or lock fails the build. Core Audio calls the C function directly; no Swift runs on that thread.
- **Sharing with the audio thread.** Single-writer relaxed atomics. The control side writes `mode`, the audio thread writes the meters.
- **Blocking calls stay off the main thread.** `PassthroughEngine` is an actor on its own dispatch queue, because starting a tap blocks while the permission prompt is open.
- **Measurements only update while a panel is visible**, at most once a second (`EngineModel.receive`). State changes always get through.
- **Time is a parameter.** Engine methods take `at:`, so tests run without waiting.
- **Privacy in logs.** Never log device UIDs (they contain the Bluetooth MAC address) or device names.

## Testing

- `RenderKernelTests` feeds buffers straight to the C code.
- `PassthroughEngineTests` drives the state machine with `FakeAudioHardware`.
- Real devices need the installed app. While playing, it logs a health line every 10 seconds: skips, gaps, overloads, delay and render time.

## Signing

macOS ties the audio permission to the bundle ID and signing certificate. `mac.sh` picks the first valid certificate, so no team ID is stored in the repository. It also checks that `NSAudioCaptureUsageDescription` reached the built app, because without it macOS denies capture without asking.
