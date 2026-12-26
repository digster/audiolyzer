# Learnings

Measured on macOS 27.3 with a Sony WH-1000XM5, unless noted.

- **Take the sample rate from the aggregate device, not the tap.** A tap of all apps reports 48 kHz even when the headset runs at 44.1 kHz. macOS converts the audio, so the pitch is right, but filters built from the tap's rate would be mistuned.
- **A tap bound to one device uses that device's rate**, which avoids the extra conversion.
- **A missing permission looks like silence.** Every call succeeds and every sample is exactly zero.
- **`AudioDeviceStart` blocks while the permission prompt is open.** Never call it on the main thread.
- **Muting restarts the audio path.** Switching a live tap to `mutedWhenTapped` skips 35 to 46 ms once. It is not a dropout, but expect one skip per start.
- **Leave out the output device's microphone** (`kAudioSubDeviceInputChannelsKey: 0`). Otherwise the app asks for microphone access and pushes a Bluetooth headset into call mode.
- **`NSAudioCaptureUsageDescription` needs a real `Info.plist`.** Set as an `INFOPLIST_KEY_` build setting, Xcode drops it. (Reported by others, not reproduced here.)
- **The hardened runtime needs no entitlement for tap capture.**
- **`onAppear` also fires for windows nobody can see** (hidden, minimized, covered). Check `NSWindow.occlusionState` before doing repeated work.
- **Redrawing costs more than the audio.** Updating a small panel twice a second used about 8% CPU, against 0.1% for the audio thread.
- **Opening an app right after its old copy quits can fail with error -600.** Retry after a moment.
- **In zsh, `log` is a builtin.** Use `/usr/bin/log` to read the system log.
- **Counting zero crossings is a bad pitch test** when anything else is playing. Measure a narrow band around an unusual frequency instead.
