<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="VideoPrompt icon">
</p>

<h1 align="center">VideoPrompt</h1>

<p align="center">
  Talk through a video, point at what you mean, and hand a coding agent one JSON file.
</p>

---

VideoPrompt is a macOS app for giving feedback on screen recordings, animations, and UI
captures. Open a video, start recording, and scrub through it while you speak and point.
Click to mark a spot, or drag a rectangle or an arrow. When you stop, VideoPrompt
transcribes what you said and saves a single JSON file. The file ties every sentence and
every mark to the exact frames you were looking at.

The point is to give an agent the same context a person sitting beside you would have:
"this button" and "from here to here" become frame numbers and coordinates, not guesses.

## Features

- **Any video AVFoundation can play.** MOV, MP4, and more. Open them with File › Open… or
  drop them on the Dock icon. Source videos are read-only.
- **Frame-accurate playback.** Play, pause, scrub, and step frame by frame. Frame numbers
  and counts come from the media's own timestamps, so variable-frame-rate clips stay
  accurate.
- **Point while you talk.** While recording, click for a point, or drag a rectangle (press
  **S**) or an arrow (press **A**). Each mark sticks to the frame on screen when the
  gesture began. Marks fade after a few seconds, or as soon as you move to another frame,
  and reappear when you come back to their frame.
- **Speech aligned to the video.** VideoPrompt keeps a timeline of where you were in the
  video while you spoke. Speech while paused points at that frame. If you scrub backward
  mid-sentence, that sentence keeps both locations, in the order you visited them.
- **On-device transcription by default.** Apple's `SpeechAnalyzer` runs locally. You can
  optionally switch to OpenAI's `gpt-transcribe`. Your API key is stored in the Keychain.
- **One file per recording.** A pretty-printed, deterministic JSON file, saved next to the
  video by default.

## Requirements

- macOS 27.2 or later on Apple silicon
- Xcode 27 or later to build
- A microphone
- For on-device transcription, the speech model for your language. macOS downloads it the
  first time it's needed.
- Optional: an OpenAI API key, to use OpenAI transcription

## Build and run

```sh
git clone https://github.com/edwardsanchez/VideoPrompt.git
cd VideoPrompt
open VideoPrompt.xcodeproj
```

Choose the **VideoPrompt** scheme and press ⌘R.

The project is signed with the original author's development team. To build it yourself,
select the **VideoPrompt** target and pick your own team under **Signing & Capabilities**,
or set **Sign to Run Locally**. If the bundle identifier clashes with one you already use,
change it there too.

To build a release copy and install it in /Applications from the command line:

```sh
xcodebuild build -project VideoPrompt.xcodeproj -scheme VideoPrompt \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData
ditto build/DerivedData/Build/Products/Release/VideoPrompt.app /Applications/VideoPrompt.app
```

## How to use it

1. **Open a video.** Use File › Open… (⌘O), or drop a video on the Dock icon.
2. **Start recording.** Click the red record button in the toolbar, or press ⇧⌘R. The
   first time, macOS asks for microphone access.
3. **Talk and point.** Play, pause, scrub, and step frames as usual while you speak:
   - **Click the video** to place a point. This works with any tool selected.
   - **Press S, then drag** to outline an area with a rectangle.
   - **Press A, then drag** to draw an arrow from where you start to where you let go.
4. **Stop recording.** Press the stop button or ⇧⌘R. VideoPrompt finalizes the transcript,
   then opens a Save dialog in the video's folder.
5. **Give the JSON to your agent**, together with the video if the agent can read it.

If transcription fails, or you cancel the Save dialog, the recording isn't lost. A banner
lets you retry, save, or discard it. Each new recording is saved to its own file.

### Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Open a video | ⌘O |
| Play / pause | Space |
| Previous / next frame | ← / → |
| Go to beginning | ⌘← |
| Start / stop recording | ⇧⌘R |
| Rectangle tool (while recording) | S |
| Arrow tool (while recording) | A |
| Save feedback | ⇧⌘E |
| Gesture guide | ⌘? |

The Playback and Feedback menus list the same commands. They act on the front video
window.

## Transcription providers

Choose a provider in **VideoPrompt › Settings…**.

| | Apple Speech (default) | OpenAI |
| --- | --- | --- |
| Where it runs | On your Mac | OpenAI's API |
| What's sent | Nothing | Only the recorded microphone audio |
| Model | `SpeechTranscriber` | `gpt-transcribe` |
| Timing | Segments timed by the speech engine (`provider-segment`) | Speech split at pauses and timed by the app (`app-chunk`) |
| Setup | The language model downloads automatically | Paste an API key. It's stored in your Keychain. |

`gpt-transcribe` returns text without timestamps. With OpenAI selected, VideoPrompt splits
the recording at pauses, sends each chunk separately, and times each chunk itself. Chunks
are at most 30 seconds long.

## The feedback file

Every recording produces one JSON file. Keys are sorted, so the same capture always
produces the same bytes. Here is a shortened example:

```json
{
  "exportedAt" : "2026-12-07T23:32:43Z",
  "generator" : "VideoPrompt 1.0",
  "marks" : [
    {
      "arrow" : {
        "destination" : { "x" : 0.3012, "y" : 0.4021 },
        "origin" : { "x" : 0.8003, "y" : 0.7998 }
      },
      "audioTimeSeconds" : 6.412,
      "index" : 0,
      "kind" : "arrow",
      "source" : { "frame" : 1041, "seconds" : 17.336755, "timestamp" : "00:00:17.337" }
    }
  ],
  "notes" : [ "…short explanations of the fields, for the agent…" ],
  "recording" : {
    "alignment" : "provider-segment",
    "durationSeconds" : 61.74,
    "locale" : "en-US",
    "startedAt" : "2026-12-07T23:31:41Z",
    "transcriptionProvider" : "apple-speech"
  },
  "schemaVersion" : 1,
  "source" : {
    "duration" : "00:01:12.000",
    "durationSeconds" : 72,
    "fileName" : "email-sign-up.mov",
    "frameCount" : 4320,
    "height" : 1080,
    "path" : "/Users/you/Movies/email-sign-up.mov",
    "width" : 1920
  },
  "transcript" : [
    {
      "alignment" : "provider-segment",
      "audioEndSeconds" : 8.1,
      "audioStartSeconds" : 4.9,
      "index" : 0,
      "sourceSpans" : [
        {
          "audioEndSeconds" : 6.0,
          "audioStartSeconds" : 4.9,
          "end" : { "frame" : 1235, "seconds" : 20.5707, "timestamp" : "00:00:20.571" },
          "start" : { "frame" : 1235, "seconds" : 20.5707, "timestamp" : "00:00:20.571" }
        },
        {
          "audioEndSeconds" : 8.1,
          "audioStartSeconds" : 6.0,
          "end" : { "frame" : 1041, "seconds" : 17.336755, "timestamp" : "00:00:17.337" },
          "start" : { "frame" : 1041, "seconds" : 17.336755, "timestamp" : "00:00:17.337" }
        }
      ],
      "text" : "I want this to move from here to here."
    }
  ]
}
```

How to read it:

- **Two clocks.** `audio*Seconds` fields count time into the feedback recording. `source`
  positions are times in the video. Every source position includes seconds, an
  `HH:MM:SS.mmm` timestamp, and a one-based `frame` number.
- **`sourceSpans`** list every part of the video that was on screen while a sentence was
  spoken, in the order you visited them. A span whose start and end are equal means
  playback was paused on that frame. In the example, the speaker paused on frame 1235, then
  scrubbed back to frame 1041 mid-sentence.
- **Marks** record when they were made (`audioTimeSeconds`) and which frame they're
  anchored to (`source`). Coordinates are normalized to the visible video image: `x` and
  `y` run from 0 to 1, with the origin at the top left. Letterboxing isn't included. Arrows
  go from `origin` to `destination`.
- **`alignment`** is `provider-segment` when the speech engine timed each segment, and
  `app-chunk` when the app timed chunks of speech itself (OpenAI).

## Privacy

- With Apple Speech, audio never leaves your Mac.
- With OpenAI, only the recorded microphone audio is uploaded. Video frames are never sent.
- The API key is stored in your Keychain, never in files or logs. Logs never include audio,
  transcripts, or file paths.
- Recorded audio is stored in a temporary folder and deleted after you save or discard the
  feedback.
- The feedback file includes the video's full path (`source.path`), so your agent can find
  the video. Remove it before sharing the file if that matters to you.

## Development

The code is grouped by feature under `VideoPrompt/`:

| Folder | What's there |
| --- | --- |
| `App` | App entry point, window model, menus, gesture guide |
| `Document` | Opening and validating videos |
| `Playback` | `AVPlayer` control, frame index, transport controls |
| `Annotation` | Mark types, the drawing overlay, coordinate mapping |
| `Timeline` | Mapping recording time to video time |
| `Capture` | Microphone recording and the recording lifecycle |
| `Transcription` | Apple Speech and OpenAI providers, speech chunking |
| `Export` | The JSON schema, builder, and save document |
| `Settings` | Provider choice and Keychain storage |

The app is written in Swift 6 with strict concurrency. It uses SwiftUI, AVFoundation, and
the Speech framework. [`AGENTS.md`](AGENTS.md) describes the project's conventions for
coding agents.

### Tests

```sh
xcodebuild test -project VideoPrompt.xcodeproj -scheme VideoPrompt \
  -destination 'platform=macOS,arch=arm64'
```

- **Unit tests** use Swift Testing. They generate their own constant- and variable-frame-rate
  clips, so no fixture videos are checked in. External providers are replaced with test
  fakes.
- **UI tests** use XCTest. They launch the app with a stand-in microphone and transcriber,
  then open a video, draw all three mark types, and save two recordings.
- **Live speech test.** One test runs the real on-device recognizer on synthesized speech.
  It runs only when the speech model is installed, or when
  `TEST_RUNNER_VIDEOPROMPT_LIVE_SPEECH=1` is set.

## Status

VideoPrompt is an early prototype. The feedback format (`schemaVersion` 1) may still
change.
