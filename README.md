<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="VideoPrompt icon">
</p>

<h1 align="center">VideoPrompt</h1>

<p align="center">
  Talk through a video or image, point at what you mean, and hand a coding agent one JSON file.
</p>

---

VideoPrompt is a macOS app for giving feedback on screen recordings, animations, and UI
captures, and still images. Open a video or PNG/JPEG, start recording, and speak and point.
Scrub through videos as needed.
Click to mark a spot, or drag to outline an area. When you finish, VideoPrompt
transcribes what you said and saves a single JSON file. The file ties every sentence and
every mark to the exact frames you were looking at.

The point is to give an agent the same context a person sitting beside you would have:
"this button" and "from here to here" become frame numbers and coordinates, not guesses.

## Features

- **Any video AVFoundation can play.** MOV, MP4, and more. Open them with File › Open… or
  drop them on the Dock icon. Source videos are read-only.
- **Still images.** PNG, JPG, and JPEG open in the same window without playback controls.
  Record and annotate the image exactly as you would a paused video.
- **Typed notes on images.** When you can't talk, click a spot and type. Notes work with or
  without a recording, on single images and batches.
- **Image batches.** Review many PNG and JPEG files in one window. Keep talking while
  you move between images, approve with A, exclude with X, and resume an autosaved review later.
- **Frame-accurate playback.** Play, pause, scrub, and step frame by frame. Frame numbers
  and counts come from the media's own timestamps, so variable-frame-rate clips stay
  accurate.
- **Point while you talk.** While recording, click for a point or drag for a rectangle.
  There are no tools to pick or keys to press. Each mark sticks to the frame on screen
  when the gesture began. Marks fade after a few seconds, or as soon as you move to
  another frame, and reappear when you come back to their frame.
- **Speech aligned to the video.** VideoPrompt keeps a timeline of where you were in the
  video while you spoke. Speech while paused points at that frame. If you scrub backward
  mid-sentence, that sentence keeps both locations, in the order you visited them.
- **On-device transcription, or ElevenLabs.** Apple's `SpeechAnalyzer` runs on your Mac,
  so your voice never leaves it. For better accuracy, you can switch to ElevenLabs Scribe
  with your own API key.
- **Every word timed.** Each word carries its time and the engine's confidence, so an agent
  can tell which word you were saying when you clicked, and which words may be misheard.
- **Your own vocabulary.** Teach it names and terms it mishears, such as a tool called
  "Jev" that it writes as "Jeff".
- **One file per standalone recording.** A pretty-printed, deterministic JSON file, saved next to the
  source file automatically.

## Requirements

- macOS 27.2 or later on Apple silicon
- Xcode 27 or later to build
- A microphone
- Optional: an ElevenLabs API key, to transcribe with ElevenLabs
- For on-device transcription, the speech model for your language. macOS downloads it the
  first time it's needed.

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

1. **Open a video or image.** Use File › Open… (⌘O), or drop a supported file on the Dock icon.
2. **Start recording.** Click the red record button in the toolbar, or press ⇧⌘R. The
   first time, macOS asks for microphone access.
3. **Talk and point.** Play, pause, scrub, and step frames as usual while you speak:
   - **Click the source image** to place a point.
   - **Drag on the source image** to outline an area with a rectangle.

   A small waveform next to the microphone icon moves while the microphone hears you.
4. **Pause and resume.** Press the pause button or ⇧⌘R to take a break, and again to
   continue. Each pause transcribes what you just said in the background. You can resume
   right away.
5. **Finish the review.** Click **Finish Review** or press ⇧⌘E, while recording or paused.
   VideoPrompt combines everything into one file and saves it next to the source as `<source name> Feedback.json`. If that file already
   exists, it asks whether to **Replace** it or **Keep Both**. Keep Both saves the new one
   as `<source name> Feedback 2.json`, then `3`, and so on.
6. **Give the JSON to your agent**, together with the video or image if the agent can read it.

Closing a video's window before you finish deletes the recording. Images autosave.

If transcription or saving fails, or you cancel the Replace question, the recording isn't
lost. A banner lets you retry, save, or discard it.

### Type notes on an image

Images and image batches have a **Notes** sidebar on the right. Show or hide it with the toolbar
button or **⌃⌘I**.

- Type in the first field for a note about the whole image.
- While you aren't recording, **click a spot** or **drag around an area** on the image. The mark gets
  a number, and the cursor moves to its note. A mark you leave blank goes away.
- While recording, clicks and drags mark what you're talking about, as usual. They appear in the
  sidebar with a microphone, and you can add a typed note to them too.
- Below the marks, the sidebar shows what you said about the image once it's transcribed.
- Press **Esc** to leave a note. Letters and arrow keys work as shortcuts again after that.

You can finish a review with typed notes alone. A single image autosaves from its first note, mark
or recording: close the window and open the same image again to continue. The saved feedback is matched
to the image's location, so finish before you move or rename the file. **Feedback › Discard Feedback…**
deletes it.

### Zoom an image

Pinch on the trackpad or press **⌘+** and **⌘−** in a single image or a batch.
Zoom follows the pointer over the image and uses the center otherwise. Press **⌘0**
to fit the whole image again. Each new batch image starts at fit.

When the image is larger than the window, scroll with two fingers or the mouse wheel, or
drag the scroll bars, to move around. Dragging on the image itself draws a rectangle.

### Review an image batch

Drag two or more PNG or JPEG files together onto the VideoPrompt Dock icon, open
them together with VideoPrompt from Finder, or choose **File › Open Image Batch…**.
Single images and selections that include videos open as individual documents.

- Choose a thumbnail or press ↑ or ↓ to change images. Press **A** or click the toolbar
  checkmark to approve the selected image and advance. Approved images have a green
  checkmark. Press **X** or click the circled X to exclude an image from the library
  and advance. Excluded images have a red X. Each decision replaces the other.
  Repeat the same action to clear it without advancing. Source files stay intact.
- The Notes sidebar follows the selected image. A note symbol in the list marks images with typed notes.
- Press **⇧⌘R** to record, pause, or resume. Click and drag as usual while recording.
  You can keep talking as you change images. Each pause sends just the audio since
  you started or last resumed to the selected transcription engine. You can resume
  immediately while earlier takes process in order. If you never pause, the entire
  recording is one take. You can also approve images without starting the microphone.
- Close the window at any time. **File › Open Recent** restores the batch, selection,
  approvals, notes, marks, and transcripts. Any unfinished transcription resumes with the
  engine chosen in Settings. The microphone stays off until you resume.
- Click **Finish Review** (⇧⌘E) to end the current recording and export once transcription
  finishes. A new **Image Batch Feedback** folder appears next to the first image.
  Repeated exports get numbered folders. The review stays available for more edits.

**Review.json** contains recording metadata and an ordered `images` array. Each entry
also has its own numbered JSON file for handing off just that image. These files
use the still-image format below, plus `feedbackFile`, `approved` and `excluded`. The two decisions are
mutually exclusive and take precedence over earlier speech and marks. An approved image with typed notes
means "keep it, and make these changes". Keep the originals at their recorded paths.

Audio times run across all takes, excluding pauses. Each image's `navigation` lists
the times it was selected. Words go to the image selected at each word's midpoint.
If the engine returns a sentence without word timings and it spans images, the sentence
goes to the image at its midpoint with a note to verify the assignment.

### Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Open a video or image | ⌘O |
| Play / pause | Space |
| Previous / next frame | ← / → |
| Go to beginning | ⌘← |
| Start / pause / resume recording | ⇧⌘R |
| Finish review, or save unsaved feedback | ⇧⌘E |
| Show / hide notes on an image | ⌃⌘I |
| Gesture guide | ⌘? |

The Playback and Feedback menus follow the front window. In a batch, Feedback lists
the review shortcuts instead.

## Microphone

**VideoPrompt › Settings… › Microphone** starts on **System Default** and shows
the current macOS input. Changing the Mac’s input switches the microphone during a
recording too. Choose a specific microphone to keep using it across reviews. If it
disconnects, recording pauses until you reconnect it or choose another input and
resume. Video playback always uses the system output.

## Transcription and vocabulary

Choose the engine in **VideoPrompt › Settings…** (⌘,):

- **Apple Speech** (the default) transcribes on your Mac with `SpeechAnalyzer` and
  `SpeechTranscriber`. Nothing is uploaded.
- **ElevenLabs Scribe** uploads only the voice recording to ElevenLabs and transcribes it
  with `scribe_v3`. It's usually more accurate with fast speech, jargon and words like
  "shouldn't". Paste your API key in Settings; it's stored in your Keychain. The video
  never leaves your Mac.

Both engines time every word and report how confident they are, and VideoPrompt saves
both in the feedback file. Sentence times line each sentence up with the video, and word
times let an agent see exactly which word you were saying when you clicked.

Speech recognition doesn't know made-up names, product names, or jargon. Add them to the
vocabulary in Settings:

| Replace | With |
| --- | --- |
| Jeff | Jev |
| Quillo, quill oh | Quillow |

After transcribing, VideoPrompt replaces every word in the Replace column with your word. Matching
ignores case and only matches whole words, so "Jeff's" becomes "Jev's" but "Jefferson" is
left alone. Separate several forms with commas. Keep in mind that a replacement applies
everywhere: with the row above, a real "Jeff" also becomes "Jev".

With ElevenLabs, every word in the With column is also sent as a keyterm, so Scribe knows
how to spell it, and the Replace column is optional. Apple's speech framework can take a
list of hint words too, but in testing, `SpeechTranscriber` ignored them, so with Apple
Speech the replacements do the work.

## The feedback file

Every standalone review produces one JSON file. Keys are sorted, so the same capture always
produces the same bytes. Here is a shortened example:

```json
{
  "exportedAt" : "2026-12-07T23:32:43Z",
  "generator" : "VideoPrompt 1.0",
  "marks" : [
    {
      "audioTimeSeconds" : 6.412,
      "index" : 0,
      "kind" : "rectangle",
      "rectangle" : { "height" : 0.2015, "width" : 0.4991, "x" : 0.3012, "y" : 0.4021 },
      "source" : { "frame" : 1041, "seconds" : 17.336755, "timestamp" : "00:00:17.337" }
    }
  ],
  "navigation" : [
    {
      "audioEndSeconds" : 4.9,
      "audioStartSeconds" : 0,
      "end" : { "frame" : 1235, "seconds" : 20.5707, "timestamp" : "00:00:20.571" },
      "start" : { "frame" : 1180, "seconds" : 19.6541, "timestamp" : "00:00:19.654" }
    }
  ],
  "notes" : [ "…short explanations of the fields, for the agent…" ],
  "recording" : {
    "durationSeconds" : 61.74,
    "locale" : "en-US",
    "startedAt" : "2026-12-07T23:31:41Z",
    "transcriber" : "Apple Speech"
  },
  "schemaVersion" : 4,
  "source" : {
    "mediaType" : "video",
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
      "text" : "I want this to move from here to here.",
      "words" : [
        { "audioEndSeconds" : 5.12, "audioStartSeconds" : 4.9, "confidence" : 0.98, "text" : "I" },
        { "audioEndSeconds" : 5.4, "audioStartSeconds" : 5.12, "confidence" : 0.97, "text" : "want" },
        "…"
      ]
    }
  ]
}
```

How to read it:

- **Still images.** `source.mediaType` is `image`, duration is zero, and every mark, transcript
  span and navigation span refers to frame 1 at time zero. The recording clock still tracks
  speech and marks independently. The source file remains unchanged.

- **Typed notes** (images only). `writtenNote` is the note about the whole image, and a mark's `note` is
  the text typed for it. Each has `text` and `audioTimeSeconds`, the amount recorded when it was last
  edited, which shows whether it came before or after something you said. A mark's `number` is the one
  shown in the app. Marks made while you weren't recording have no `audioTimeSeconds`. The `notes` array is
  unrelated: it explains the format to your agent.

- **Two clocks.** `audio*Seconds` fields count time into the feedback recording, excluding
  pauses. `source`
  positions are times in the video. Every source position includes seconds, an
  `HH:MM:SS.mmm` timestamp, and a one-based `frame` number.
- **`sourceSpans`** list every part of the video that was on screen while a sentence was
  spoken, in the order you visited them. A span whose start and end are equal means
  playback was paused on that frame. In the example, the speaker paused on frame 1235, then
  scrubbed back to frame 1041 mid-sentence.
- **`words`** time each word of a sentence in recording time. `confidence` runs from 0 to 1
  when the engine reports it; low values mark words that may be misheard.
- **`navigation`** lists the same kind of spans for the whole recording, including the
  silences between sentences, so it shows what you stepped or scrubbed through before you
  started talking.
- **Marks** record when they were made (`audioTimeSeconds`) and which frame they're
  anchored to (`source`). Coordinates are normalized to the visible video image: `x` and
  `y` run from 0 to 1, with the origin at the top left. Letterboxing isn't included. A
  `point` mark has `x` and `y`; a `rectangle` mark has its top-left `x` and `y` plus
  `width` and `height`.

## Privacy

- With Apple Speech, audio is transcribed on your Mac and never uploaded. With ElevenLabs,
  only the voice recording is uploaded to ElevenLabs, along with your vocabulary words.
  The video is never uploaded.
- The ElevenLabs API key is stored in your Keychain.
- Logs never include audio, transcripts, vocabulary, or file paths.
- For a video, audio is stored in a temporary folder and deleted after you save or discard
  the feedback.
- Unfinished feedback on single images autosaves locally in
  `~/Library/Application Support/VideoPrompt/Image Reviews/` and is deleted once you save or discard it.
- Image batches autosave locally in `~/Library/Application Support/VideoPrompt/Image Batches/`.
  Each review directory holds its list of source paths, progress, and transcripts.
  Each audio take stays there until its transcript is saved. Exported feedback is separate.
- VideoPrompt doesn't run in the App Sandbox, so it can save feedback next to any video
  you open without asking for the folder. Source files stay read-only.
- The feedback file includes the video's full path (`source.path`), so your agent can find
  the video. Remove it before sharing the file if that matters to you.

## Development

The code is grouped by feature under `VideoPrompt/`:

| Folder | What's there |
| --- | --- |
| `App` | App entry point, window model, menus, gesture guide |
| `Document` | Opening and validating videos and images |
| `ImageBatch` | Batch documents, progress, recording, and per-image export |
| `Playback` | `AVPlayer` control, frame index, transport controls |
| `Annotation` | Mark types, the drawing overlay, coordinate mapping |
| `Timeline` | Mapping recording time to video time |
| `Capture` | Microphone recording and the recording lifecycle |
| `Transcription` | Apple Speech and ElevenLabs transcription, and vocabulary correction |
| `Export` | The JSON schema, builder, and file writer |
| `Settings` | The microphone, speech engine, the ElevenLabs key, and the vocabulary list |

The app is written in Swift 6 with strict concurrency. It uses SwiftUI, AVFoundation, and
the Speech framework. [`AGENTS.md`](AGENTS.md) describes the project's conventions for
coding agents.

### Tests

```sh
xcodebuild test -project VideoPrompt.xcodeproj -scheme VideoPrompt \
  -destination 'platform=macOS,arch=arm64'
```

- **Unit tests** use Swift Testing. They generate their own constant- and variable-frame-rate
  clips, so no fixture videos are checked in. The speech engine and ElevenLabs' server are
  replaced with test fakes, so no test uploads anything.
- **UI tests** use XCTest. They launch the app with a stand-in microphone and transcriber,
  then open a video, place points and rectangles, save two recordings with Keep Both, and
  replace an existing file. They also
  add and remove vocabulary rows and choose ElevenLabs in Settings, using a separate store
  and Keychain item from your real ones.
- **Microphone tests.** Set `TEST_RUNNER_VIDEOPROMPT_RENDER_SETTINGS=1` to check
  the rendered picker offscreen. With microphone access already granted and an external
  mic set as the system input, `TEST_RUNNER_VIDEOPROMPT_LIVE_MIC=1` briefly records
  from that mic and the built-in mic, then deletes the test recording.
- **Live speech test.** One test runs the real on-device recognizer on synthesized speech.
  It runs only when the speech model is installed, or when
  `TEST_RUNNER_VIDEOPROMPT_LIVE_SPEECH=1` is set.

## Status

VideoPrompt is an early prototype. The feedback format (`schemaVersion` 4) may still
change.
