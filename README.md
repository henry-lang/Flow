# Dictation

A native Swift app for macOS dictation and meeting recording. macOS blocks network access for the process at startup. The transcription and speaker models ship inside the app.

## Use Dictation

1. Open `dist/Dictation.app` and click the waveform icon in the menu bar to open the library.
2. Use **Accessibility** and **Microphone** in Settings. If the app asks for **Input Monitoring**, enable it to use the keyboard listener.
3. Click an editable text field. Hold **Fn** or either **Control** key until a black pill with a white waveform appears near the bottom of the screen.
4. Speak, then release the key. Dictation inserts the result at the cursor or replaces the selection. The clipboard stays untouched.

For hands-free dictation, tap **Control** once. A lock appears next to the waveform and recording continues until you tap **Control** again. **Fn** stays hold-only.

Using the held key in another shortcut cancels dictation and lets that shortcut work normally. Text is only sent to the original field if it is still focused. Hold-to-dictate recordings have a 90-second limit. Locked recordings end on the next Control tap.

If pressing Fn also opens a macOS feature such as the Emoji picker, choose **Do Nothing** for the Fn/Globe action in **System Settings → Keyboard**.

The waveform contracts into a circular spinner while the app transcribes. It fades away before text entry. The **Transcripts** tab keeps a dated local history. Hover over a transcript row and click its copy icon to copy that entry to the local clipboard. Turn off **Save dictated transcripts** in Settings to stop adding future dictations to the library.

**Settings → Language** defaults to **English** for both dictation and meetings. Choose **Auto Detect** for other languages or mixed-language recordings.

## Meetings

1. Open **Meetings** and choose **Record Meeting**. On first use, allow microphone and system audio recording when macOS asks. System audio capture requires macOS 14.2 or later.
2. Choose **Stop Recording** to save and analyze the meeting.
3. Use **Play Recording** to listen, or click a transcript timestamp to jump to it.

The recorder mixes the default microphone and system output into a local audio file. Diarization assigns anonymous labels such as **Speaker 1** within each meeting. The most prominent speaker is shown on each transcript line, so lines with overlapping speech can be inaccurate. **Show Library in Finder** in Settings opens the local audio and transcript files.

## Build

Build with Xcode and CMake on macOS. The bundle targets macOS 14 or later and builds for the Mac's native architecture.

```sh
git submodule update --init --depth 1
./scripts/setup-model
./scripts/setup-meetings
./scripts/build
open dist/Dictation.app
```

The setup commands fetch the pinned engines and model files. Keep those inputs to rebuild offline. The local bundle already includes its model. Launching it requires no downloads.

Set `DICTATION_SIGNING_IDENTITY` or put an Apple Development signing identity in `.local/signing-identity` to keep a consistent signing identity across rebuilds. Without one, builds are ad hoc signed and macOS may require you to remove the previous Dictation entry in **System Settings → Privacy & Security → Accessibility** and authorize the new build.

Run `./scripts/setup-meetings --test` once to fetch the two-speaker fixture, then `./scripts/build --test` for offline transcription, speaker labeling, audio mixing, library persistence, and dictation controls.

The fork retains the original MIT license in `LICENSE`. The app bundle includes license notices for Whisper, sherpa-onnx, ONNX Runtime, Pyannote, and 3D-Speaker.
