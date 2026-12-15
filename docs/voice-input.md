# Voice input: on-device speech, push-to-talk and a clean-up pass (design, 15 Dec 2026)

**The direction (15 Dec 2026):** voice input as good as the Claude and ChatGPT apps' dictation, or Wispr Flow's, with
every model on the device:
- whisper.cpp ships in the app on every platform, and its model downloads the first time the mic is used, after asking;
- push-to-talk;
- a clean-up pass over what was heard.

It replaces today's dictation in the next version (0.86).

## Today

- **iPhone, iPad and Mac:** the composer's mic (AgentUI's `Dictation`, Visor's `VisorDictationService`) runs Apple's
  older recognizer, `SFSpeechRecognizer` (`NativeVisorDictationService`). Words stream into the draft as they're heard,
  and a tap stops it.
- **Android and the web:** no dictation and no mic button. The FFI bridge (`visor_services_ffi`, `DictationBridge`)
  exists, but nothing is injected.

## What the person sees

1. **The first tap on the mic** (any platform) shows an alert: "Voice input needs a speech model, downloaded once to
   this device." It offers two sizes, with Cancel:
   - **Accurate:** about 550 MB, the default;
   - **Fast:** about 190 MB.

   It says when the download would be over cellular, and when there's no room.
   - **Cancel:** nothing is downloaded, and the alert comes back at the next tap.
   - **Download:** progress shows in the composer where the mic was. On iPhone it continues in the background and
     resumes after a dropped connection. When it's done, the mic is ready.
2. **Push-to-talk:**
   - **Hold** the mic and speak, then release: the words are transcribed and put into the draft.
   - **Tap** to start hands-free, and tap again to stop.
   - **Slide away** while holding to cancel: nothing goes into the draft.

   While listening, the mic shows a level meter and the time. After release, "Transcribing…", then the text, in a
   second or two for a short message.
3. **The clean-up pass**, where the device has it:
   - removes fillers ("um", "you know");
   - applies spoken corrections ("no wait, the admin container");
   - punctuates;
   - formats lists, and code names as written (`agent-proxy`, `swift_sql`).

   The draft shows the cleaned text, with **Original** to swap back to what was heard. Nothing is sent without the
   person pressing Send. On a device without the clean-up model, the transcript goes into the draft as heard.
4. **On the Mac, push-to-talk from anywhere:** hold a shortcut (Settings › Voice; Right Option by default) to dictate
   into the focused session, even with Visor's window behind another app's. Release to transcribe. This comes last
   (Order, step 6).
5. **Settings › Voice** (a Settings pane on the Mac):
   - the model and its size: Delete, Download again, or switch between Accurate and Fast;
   - the clean-up pass on or off;
   - the Mac's shortcut.

## How it works

### Speech: whisper.cpp, on the device

- **The code:** [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and ggml (MIT), pinned to a release and built by
  Bazel as a `cc_library` from an `http_archive` with our own BUILD file (`third_party/whisper_cpp`). It's built for:
  - macOS and iOS: Metal for the GPU, Accelerate on the CPU;
  - Android arm64 and Linux: the CPU, with NEON.

  It adds a few MB to the app. A small Swift module, `VisorSpeech`, wraps it: 16 kHz mono PCM in, text out. It's shared
  code, so there's no `#if` outside the BUILD's platform selects.
- **Transcribed after release, not streamed.** Whisper reads in chunks, so a live transcript would mean re-running on a
  sliding window. Like Wispr Flow and ChatGPT's dictation, Visor transcribes the whole clip when the person lets go: one
  pass, best accuracy, and no half-sentences jumping in the draft.
  - Clips longer than 30 seconds are transcribed in 30-second windows, carried over with the previous window's text.
  - Hands-free mode (tap, then tap) works the same way.
- **Vocabulary:** whisper's initial prompt carries the session's own words, so code talk comes out spelled right:
  - the repository's name;
  - the session's title;
  - names from its recent transcript (files, branches, identifiers).
- **Language:** the model is multilingual. It detects the language, or Settings › Voice pins one.

### The models: downloaded on demand, pinned and checked

- **Hosting:** the ggml model files are hosted by us, as assets of a release of their own in this repository (for
  example `speech-models-1`). The weights' MIT licence allows redistributing them, and a file that moves or changes
  upstream can't break Visor. They're public, so the download needs no sign-in.
- **The two models:**
  - **Accurate:** `large-v3-turbo`, quantized to q5_0;
  - **Fast:** `small`, quantized to q5_1.

  Each is named in code with its URL, size and SHA-256. A download is checked against the hash before it's used, and a
  mismatch is deleted and said.
- **Apple chips:** a Core ML encoder for the Neural Engine is offered with the model as a second, smaller download,
  where whisper.cpp's Core ML path is built. It's an optimization, so it's left out if the measurements in step 2 of
  the Order don't justify it.
- **Where models live:**
  - **iPhone and iPad:** Application Support, excluded from iCloud and device backups;
  - **Mac:** the app's own Application Support. Not the Visor volume, since the model belongs to the client, not the
    server;
  - **Android:** the app's files directory.

  Visor checks for free space before it downloads.
- **App Store:** a model is data, not code. The code that reads it, whisper.cpp, ships in the app.

### Audio capture

- **The microphone** is behind a small `VisorMicrophone` protocol, which delivers 16 kHz mono PCM:
  - **iPhone, iPad and Mac:** AVAudioEngine;
  - **Android:** AudioRecord, through the FFI bridge (a `MicrophoneBridge` beside today's `DictationBridge`) until
    Isomer has a microphone API. Visor asks the Isomer session for one rather than keeping a platform path.
- **Permissions:** only the microphone. Speech-recognition permission is no longer asked for, so
  `NSSpeechRecognitionUsageDescription` leaves the Info.plists.

### The clean-up pass: Apple's on-device model

- **Where it runs:** Apple's Foundation Models framework, on-device, on iOS and macOS 26 with Apple Intelligence on. It
  sits behind a `VisorTextCleanup` protocol.
- **The instruction:**
  - keep the person's words and meaning;
  - drop fillers and apply spoken corrections;
  - punctuate;
  - write code names as given in the session's vocabulary;
  - never add content or answer the message.

  The output is checked: an empty result, or one much longer than the input, keeps the original.
- **Elsewhere:** Android has no clean-up model, so the transcript is used as heard. If whisper's raw text turns out
  noisy there, a simple filler filter is a possible later step. A small on-device model for Android (llama.cpp, the same
  ggml) is a possible later step, as its own decision.
- **Optional:** it can be turned off in Settings › Voice.

### In the code

- **AgentUI** (its own release, before Visor's):
  - the composer's mic gains hold-to-talk, tap-to-toggle and slide-to-cancel;
  - the `Dictation` protocol changes to hand back one finished result (`start()`, `finish() async -> DictationResult`
    with the transcript and the cleaned text, `cancel()`) rather than a running transcript;
  - it adds a state for the first-use download (`needsModel`, progress), so the alert and progress are AgentUI's views.
- **Visor:**
  - `VisorDictationService` changes to match;
  - `WhisperDictationService` replaces `NativeVisorDictationService`, built from `VisorSpeech`, `VisorMicrophone`, the
    model store and `VisorTextCleanup`;
  - the Settings pane (Voice);
  - on Android, the microphone bridge, injected through `visor_services_ffi` like today's;
  - on the Mac, the shortcut.
- **The web:** no voice input for now. whisper.cpp runs in WebAssembly, but a 550 MB model in a browser tab isn't worth
  it yet.

## Testing

- **On Linux:** `VisorSpeech` is tested with whisper's `tiny` model, about 75 MB, fetched by its pinned hash, on a
  recorded fixture: a short spoken sentence with a code name in it. The model store is tested against a local stand-in
  server: download, resume, hash mismatch, no room, cancel.
- **The clean-up pass:** tested through a stand-in `VisorTextCleanup` in the shared code. The Foundation Models
  instruction is checked by hand on a Mac VM with a set of recorded examples, kept in the repository as text.
- **AgentUI's composer:** its push-to-talk states (holding, cancelled, transcribing, needs model, downloading) are
  tested as Isomer tests, headless.
- **By hand, before the release:**
  - iPhone simulator and Mac VM: the first-tap alert, a download, hold-to-talk, and the clean-up;
  - Android (Waydroid): the same, without the clean-up;
  - the timings for a 10-second clip on each, in the release's notes.

## Order (all in 0.86)

1. This design.
2. whisper.cpp and ggml under Bazel for macOS, iOS, Android and Linux; `VisorSpeech` with its Linux test. Measure a
   10-second clip with each model on a Mac VM, the iOS simulator and Waydroid.
3. The model store and Settings › Voice: the download, the hash, Delete.
4. AgentUI's push-to-talk composer (an agent_ui release), then Visor's `WhisperDictationService` replacing
   `NativeVisorDictationService` on iPhone, iPad and Mac, and the microphone bridge on Android.
5. The clean-up pass on Foundation Models.
6. The Mac's push-to-talk shortcut.

## Open

- **The defaults:** Accurate (`large-v3-turbo` q5_0) or Fast (`small` q5_1) as the default model. Step 2's measurements
  decide; Accurate unless it's too slow on a phone.
- **The Mac shortcut:** Right Option, or another key. Fn can't be registered as a shortcut.
- **Clips over 30 seconds:** whether hands-free mode should also show a rough live transcript. Not planned; the
  transcript comes after release.
