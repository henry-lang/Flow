# Dictation

A Swift menu bar app for dictating into the focused text field on macOS. It uses one bundled multilingual Whisper model and keeps recordings in memory. macOS blocks network access for the process at startup.

## Use Dictation

1. Open `dist/Dictation.app` and look for the waveform in the menu bar.
2. Use **Enable Accessibility…** and **Enable Microphone…** in the menu. If the menu also shows **Enable Input Monitoring…**, macOS requires that permission for the keyboard listener.
3. Click an editable text field. Hold **Fn** or either **Control** key until a black pill with a white waveform appears near the bottom of the screen.
4. Speak, then release the key. Dictation inserts the result at the cursor or replaces the selection. The clipboard stays untouched.

For hands-free dictation, tap **Control** once. A lock appears next to the waveform and recording continues until you tap **Control** again. **Fn** stays hold-only.

Using the held key in another shortcut cancels dictation and lets that shortcut work normally. Text is only sent to the original field if it is still focused. Hold-to-dictate recordings have a 90-second limit. Locked recordings end on the next Control tap.

If pressing Fn also opens a macOS feature such as the Emoji picker, choose **Do Nothing** for the Fn/Globe action in **System Settings → Keyboard**.

## Build

Build with Xcode and CMake on macOS. The bundle targets macOS 14 or later and builds for the Mac's native architecture.

```sh
git submodule update --init --depth 1
./scripts/setup-model
./scripts/build
open dist/Dictation.app
```

The first two commands fetch the pinned engine source and roughly 190 MB of model weights. Keep those inputs to rebuild offline. The local bundle already includes its model. Launching it requires no downloads.

Set `DICTATION_SIGNING_IDENTITY` or put an Apple Development signing identity in `.local/signing-identity` to keep a consistent signing identity across rebuilds. Without one, builds are ad hoc signed and macOS may require you to remove the previous Dictation entry in **System Settings → Privacy & Security → Accessibility** and authorize the new build.

Run `./scripts/build --test` to check network denial, on-device speech transcription, hold and release behavior, and direct Unicode entry into a test text view.

The fork retains the original MIT license in `LICENSE`. The bundled engine and model have their own MIT license notices inside the app.
