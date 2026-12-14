# Flow

Flow is a free, open-source dictation and meeting recorder for macOS. Dictate into the app you’re already using, record meetings with speaker labels, and find previous transcripts in Flow’s library. Flow processes and stores audio and transcripts on your Mac.

## Install

You’ll need macOS 14 or later, Xcode, and CMake. Meeting recording requires macOS 14.2 or later.

```sh
git clone --recurse-submodules https://github.com/henry-lang/Flow.git
cd Flow
./install.sh
open ~/Applications/Flow.app
```

On first launch, Flow walks you through Microphone, Accessibility, and Input Monitoring. macOS asks for system audio access when you start your first meeting recording.

![Flow’s first-launch checklist for Microphone, Accessibility, and Input Monitoring](docs/screenshots/setup.png)

## Use Flow

- **Dictate.** Focus a text field and hold **Fn** or **Control** while you speak. Release to type. For hands-free dictation, press **Control** once to start and again to finish.
- **Record a meeting.** Open **Meetings** and click **Record Meeting**. Flow captures your mic and system audio, then creates a timestamped transcript with speaker labels.
- **Find your work.** Click the Flow menu bar icon to open transcripts, meetings, usage stats, and settings.

![Flow’s in-app tour highlighting Meetings in the sidebar](docs/screenshots/tour.png)

## Speech models

Whisper Small ships with Flow and works offline from the first launch. Under **Settings → Speech Models**, download an alternative and click **Use Model** to switch. The same model handles dictation and meeting transcription.

| Model | Size | When to use it |
| --- | ---: | --- |
| Whisper Base | 60 MB | Faster transcription with a smaller download |
| Whisper Small | 190 MB | Good balance of speed and accuracy, included with Flow |
| Whisper Large V3 Turbo | 574 MB | Higher accuracy when you have more memory available |

![Flow’s settings showing the three speech models and download controls](docs/screenshots/models.png)

Flow uses a separate downloader to fetch and verify optional [Whisper model files](https://huggingface.co/ggerganov/whisper.cpp). English dictation cleanup uses SmolLM2-135M-Instruct. Meeting speaker labels use pyannote Segmentation 3.0 and 3D-Speaker CAM++.
