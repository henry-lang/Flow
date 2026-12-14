# Flow

A native Swift app for macOS dictation and meeting recording. macOS blocks network access for the process at startup. The transcription, speaker, and cleanup models ship inside the app.

## Install

Requires macOS 14 or later, Xcode, and CMake.

```sh
git clone https://github.com/henry-lang/Flow.git
cd Flow
./install.sh
```

The installer downloads the build inputs and installs Flow in `~/Applications`. Open `Flow.app` from that folder once it finishes.

## Use Flow

1. Open `Flow.app`. Click Flow’s Dock icon or its waveform icon in the menu bar to open the library. The Dock icon stays visible while Flow is running.
2. Use **Accessibility** and **Microphone** in Settings. If the app asks for **Input Monitoring**, enable it to use the keyboard listener.
3. Click an editable text field. Hold **Fn** or either **Control** key until a black pill with a white waveform appears near the bottom of the screen.
4. Speak, then release the key. Flow inserts the result at the cursor or replaces the selection. The clipboard stays untouched.

For hands-free dictation, tap **Control** once. A lock appears next to the waveform and recording continues until you tap **Control** again. **Fn** stays hold-only.

Using the held key in another shortcut cancels dictation and lets that shortcut work normally. Text is only sent to the original field if it is still focused. Hold-to-dictate recordings have a 90-second limit. Locked recordings end on the next Control tap.

If pressing Fn also opens a macOS feature such as the Emoji picker, choose **Do Nothing** for the Fn/Globe action in **System Settings → Keyboard**.

The waveform contracts into a circular spinner while the app transcribes. It fades away before text entry. The **Transcripts** tab keeps a dated local history. Hover over a transcript row and click its copy icon to copy that entry to the local clipboard. Turn off **Save dictated transcripts** in Settings to stop adding future dictations to the library.

**Settings → Language** defaults to **English** for both dictation and meetings. Choose **Auto Detect** for other languages or mixed-language recordings.

**Clean up English dictation** removes fillers, accidental repeats, and obvious punctuation errors before insertion. Flow bundles the 135-million-parameter SmolLM2-135M-Instruct model in a 92 MB Q4_0 file and runs it locally with llama.cpp. The model only chooses which preselected spans to delete. Flow keeps the remaining words and their order, and leaves meeting transcripts verbatim. The helper starts when a transcript needs a model decision. Clear cases use local rules immediately, and those rules also handle cleanup if the helper is unavailable.

In 28 targeted English cleanup cases, the bundled 135M model matched the expected edit in 27. The 360M and 500M candidates matched 26 and 27 respectively using the same guarded pipeline. The selected model kept every deliberately untouched example and missed one edit in a sentence with two problems. Warm requests took a median of 0.12 seconds on the development Mac.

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
./scripts/setup-cleanup
./scripts/build
open dist/Flow.app
```

The setup commands fetch the pinned engines and model files. Keep those inputs to rebuild offline. The local bundle already includes its model. Launching it requires no downloads.

Set `DICTATION_SIGNING_IDENTITY` or put an Apple Development signing identity in `.local/signing-identity` to keep a consistent signing identity across rebuilds. Without one, builds are ad hoc signed and macOS may require you to remove the previous app entry in **System Settings → Privacy & Security → Accessibility** and authorize the new build.

Run `./scripts/setup-meetings --test` once to fetch the two-speaker fixture, then `./scripts/build --test` for offline transcription, speaker labeling, audio mixing, library persistence, and dictation controls.

Flow began as a fork of [OpenWhispr](https://github.com/OpenWhispr/openwhispr) and retains the original MIT license in `LICENSE`. The app bundle includes license notices for Whisper, sherpa-onnx, ONNX Runtime, Pyannote, 3D-Speaker, llama.cpp, and SmolLM2.
