# Dictation

A Swift menu bar app for dictating into the focused app on macOS. It uses one bundled multilingual Whisper model and keeps recordings in memory. macOS blocks network access for the process at startup.

## Use Dictation

1. Open `dist/Dictation.app` and look for the waveform in the menu bar.
2. Choose **Enable Automatic Paste…** in the menu. Allow Dictation under **System Settings → Privacy & Security → Accessibility**. This permits the app to send Command-V.
3. Focus a text field and press **Control-Shift-Space**. On the first use, allow microphone access and press the shortcut again to record.
4. Speak, then press **Control-Shift-Space** again to finish. The menu bar icon turns red while recording. Recordings stop automatically at 90 seconds.

The menu can also start and stop recording. Use **Copy Last Dictation** if the original field lost focus, the app could not paste automatically, or you prefer to paste manually. The last result is held in memory until the next successful dictation or until you quit. Paste uses the Mac's local clipboard and restores its previous contents if you haven't copied something else in the meantime. macOS may ask for clipboard access so Dictation can make that temporary backup.

## Build

Build with Xcode and CMake on macOS. The bundle targets macOS 14 or later and builds for the Mac's native architecture.

```sh
git submodule update --init --depth 1
./scripts/setup-model
./scripts/build
open dist/Dictation.app
```

The first two commands fetch the pinned engine source and roughly 190 MB of model weights. Keep those inputs to rebuild offline. The ad hoc signed local bundle already includes its model and can be copied to another compatible Mac without fetching anything on launch.

Run `./scripts/build --test` to check that macOS denies a connection, test real speech transcription and working silence detection, and check clipboard recovery on an isolated test clipboard.

The fork retains the original MIT license in `LICENSE`. The bundled engine and model have their own MIT license notices inside the app.
