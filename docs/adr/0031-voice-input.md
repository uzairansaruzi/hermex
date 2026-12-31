# 0031. Voice input and voice notes

Area: chat-composer

## Match dictation locales exactly before by language and region

`SFSpeechRecognizer.supportedLocales()` lists locales that a loose match confuses, such as `hi-IN` and `hi-IN-translit`. The locale resolver walks its `candidates` in order, calls `recognizer` only for candidates listed in `supportedLocales` and with the supported locale itself, and returns the first non-nil result; `recognizer` returns nil when that locale has no on-device model. An exact identifier match wins over a language plus region match, so `hi-IN` never resolves to `hi-IN-translit`. The fallback key is language plus region, lowercased: `en_US`, `en-US`, and `en_US@rg=pkzzzz` all normalize to `en-us`, and `zh-Hans-CN` to `zh-cn`, because `supportedLocales()` lists Chinese without a script. An identifier without a region (`en`) keeps its exact form.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`

## Treat only a Hermes host's empty transcript as silence

A Hermes host answers a quiet recording with `{ok: true, transcript: ""}` (#1071). `ComposerVoiceInputController` treats an empty transcript that the transcriber reports as a success (`ok == true`, no `error`) as silence: nothing to insert, nothing failed. webui's transcriber drops `ok` from an empty reply, so an empty webui answer stays the failure it was before #1071 and goes through `fallbackFromServerFailure`.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`, `HermesMobile/Networking/Hermes/HermesTranscription.swift`, `HermesMobileTests/ComposerVoiceInputServerRecordingTests.swift`

## Stream Server first dictation beside the recording, never instead of it

Hermes Desktop recognizes dictation while the user talks over `WS /api/audio/transcribe-stream` (`hermes_cli/web_routers/audio.py` at the `2e0157dd` pin): `{"sample_rate": N}`, binary s16le mono PCM, `{"eos": true}`, then one `final` or `error` frame; a disconnect cancels the session (#1938). Desktop decides whether to open it from `/api/audio/voice-config`, which can return provider keys, so Hermex opens the socket on every Hermes Server first take and lets a refused upgrade (older hosts) or an `error` frame send it back to the upload, after one try at the preview below when the host has no live STT. Mid-take failures stop the PCM capture at once.

`AVAudioRecorder` keeps writing the same AAC file as before, and a separate `AVAudioEngine` tap converts the microphone to 24 kHz mono PCM for the socket, so the upload stays byte-for-byte the fallback it was. `HermesDictationStream` buffers audio until the socket opens; a backlog past `backlogChunks`, a conversion gap or an engine configuration change (a new microphone route stops the engine while the recorder keeps going) abandons the stream rather than sending a transcript with missing words. Only the Server first preference streams: On-device first reaches the server only as a fallback, and its audio leaves the phone only when the take ends, as before. After the user stops, the host's final text wins if it arrives within `resultDeadline` and is not empty; otherwise the recording uploads once, as Desktop does. Cancelling, leaving the composer or an interruption while recording cancels the stream, so its text can never land after an upload or an edit the user made. Retiring the chat's `HermesConnection` (removing its sign-in from Settings, which on iPad leaves the chat open) ends the stream too, so no more audio reaches that host and its late text is dropped.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`, `HermesMobile/Networking/Hermes/HermesTranscription.swift`, `HermesMobileTests/ComposerVoiceInputServerRecordingTests.swift`, `HermesMobileTests/HermesTranscribeTests.swift`

## Fall back once to the host's re-transcribe preview

A host whose provider has no live wire (local faster-whisper, or `stt.streaming` unset) refuses the ordinary socket with `no live STT for the configured provider`. Newer hosts serve that case on the same route with `?mode=preview` (`speech/transcription/preview.py` at hermes-agent `4f198968`): they re-transcribe the take so far and send `partial` frames, never a usable `final`. Desktop picks the mode from `/api/audio/voice-config`, which Hermex does not read because it can return provider keys. Hermex instead asks for the preview after exactly that refusal, once per take, with a fresh ticket on the same `HermesConnection` and Profile. Any other error, a dropped socket, a refusal after partial text, or a refusal after Stop goes straight to the upload, so a provider that streams never gets the audio twice. As on Desktop, the preview costs only host CPU with a local provider, but a host that explicitly opted a cloud provider without a live wire into streaming may be billed for each repeat transcription. The pinned host ignores `mode` and refuses again, which costs one more socket and then uploads as before.

`HermesDictationStream` keeps the first `previewSeconds` of sent PCM until partial text arrives or the limit passes, and replays it so the preview starts at the first word. The host drops its audio past 30 seconds, so Hermex stops sending and stops the `AVAudioEngine` tap there. The socket stays open for a partial already under way, the last words stay on screen, and `AVAudioRecorder` keeps recording. `finish()` closes the preview at once and returns empty text, which makes the controller upload the recording for the final transcript.

The host closes the socket right after the refusal, so `URLSessionWebSocketTask` can fail a `send` before `receive` has delivered the frame. A failed send therefore waits for the reader to report why, up to `closeGrace`, instead of ending the stream itself.

Lives in: `HermesMobile/Networking/Hermes/HermesTranscription.swift`, `HermesMobileTests/HermesTranscribeTests.swift`, `HermesMobileTests/ComposerVoiceInputServerRecordingTests.swift`

## Preview the live stream's latest text without writing it

The host's `{"type": "partial", "text": ...}` frames carry the whole take so far, and a later frame can revise earlier words (`speech/transcription/streaming.py` at the `2e0157dd` pin), so each frame replaces `dictationPreview` instead of appending to it (#2150). The preview never goes through `ComposerVoiceDraftUpdateSession`: it lives in memory while the microphone records, and only the final text or a fallback writes the draft. Leaving `.serverListening` or losing the stream clears it, and a frame counts only while its own stream is the current one, so a late frame cannot fill another recording's preview.

`ComposerDictationPreview` sizes itself with a hidden two-line copy and pins the full text to the bottom, because `.truncationMode(.head)` keeps the first line and shortens only the last. VoiceOver gets the full text as a value, with no announcement and no `.updatesFrequently`, so revisions don't interrupt dictation.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`, `HermesMobile/Features/Chat/ChatComposerVoiceControls.swift`, `HermesMobile/Networking/Hermes/HermesTranscription.swift`, `HermesMobileTests/ComposerVoiceInputServerRecordingTests.swift`

## Keep one failed take in the composer that recorded it

When the server and any on-device fallback both fail, `ComposerVoiceInputController` keeps the recording as `failedTake` and the composer offers Retry and Discard (#2163). Each recording carries the transcriber and provider preference it started with, so a settings change before Retry cannot send the audio anywhere new. Hermes dictation, live and recorded, uses the `HermesConnection` its chat already runs on: once that is retired (the sign-in was removed or changed), nothing goes out through a fresh one. A failed take already on screen stays until Retry finds the connection retired and deletes it, or until one of the usual exits below. webui keeps the Profile in a cookie shared by every chat and the sidebar, whose name each install can change, so `APIClient` counts the Profile switches it sends per server. A Retry uploads only if no switch, from anywhere in the app, has started or finished since the microphone was tapped. The first upload is not checked and goes to the Profile active when it is sent, because opening a webui chat can itself switch to that chat's Profile and would otherwise refuse a dictation started right away. Retry then runs only the on-device step the recording started with; if that is unavailable or fails, it shows an error and deletes the recording.

A retry leaves the controller `idle`, so the draft stays editable and sendable. The words go in once, at the caret when they arrive, and never replace a selection. Sending the draft (or retrying a failed steer, which sends it again) stops a retry in flight but keeps the recording, so late words cannot reach the next draft. A webui voice note is its own message and leaves the draft in place, so it does not stop a retry. The recording is deleted on success, on Discard, when a new capture actually starts (a refused microphone keeps it), and when the composer goes away or changes session. Failures a retry cannot fix, such as an empty successful reply, an unreadable recording, a retired connection, or a recording over the upload limit with no on-device step to run again, keep the plain error notice.

The strip shows why the server attempt failed, because the last error comes from the on-device fallback and says nothing about the connection. The composer cannot grow past the space above the keyboard, so the strip takes the fullest layout that fits there: labeled buttons, then a shortened status beside icon buttons. An iPhone in landscape has no room for another row, so there the shortened status sits in the toolbar. At accessibility text sizes it also leaves room for one notice above the composer, and the draft counts that room as taken when it decides whether to stop at two scrolling lines. Failing and retrying reserve the same space for the status and for Retry, so the layout never changes as a retry starts and a second tap on Retry cannot land on Discard and delete the recording. VoiceOver always reads the whole reason, and beside icon buttons a long press shows it in the large content viewer at accessibility text sizes.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`, `HermesMobile/Features/Chat/ChatComposerVoiceControls.swift`, `HermesMobile/Networking/Hermes/HermesTranscription.swift`, `HermesMobile/Networking/APIClient+Transcribe.swift`, `HermesMobileTests/ComposerVoiceInputServerRecordingTests.swift`, `HermesMobileTests/HermesTranscribeTests.swift`

## Schedule the voice note ticker in .common run loop mode

`ComposerVoiceNoteRecorder` schedules its ticker timer in the `.common` run loop mode so it keeps firing while the transcript scrolls. In the default mode the timer pauses during scroll tracking.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceNoteRecorder.swift`

## Leave the audio session alone while dictation captures

The inline audio player and composer dictation share one `AVAudioSession`. A flag tracks whether the composer is actively capturing microphone audio, and the inline player consults it before commandeering the session: switching it to `.playback` mid-capture would tear down the live recording engine and silently interrupt dictation. While dictation captures, the player leaves the session alone; `.playAndRecord` already supports playback, so the clip still plays through the active session.

Lives in: `HermesMobile/Features/Chat/InlineAudioPlayerView.swift`

## Send a voice note as the bare transcript

A server-transcribed voice note (`ChatViewModel.sendVoiceNote`) sends the transcript as the message text with no "[Attached files: …]" marker, so the model sees exactly the transcript and does not try to "inspect" (transcribe) the clip itself instead of answering it (#330). The clip still rides along as a display-only attachment so the inline player renders and persists; the server strips this attachment metadata before the model call, so it never reaches the agent. On reload the server often returns the clip attachment as a bare filename with no path while the optimistic bubble holds the full upload path, and `ChatViewModel.mergingLoadedMessages` must still match them so the optimistic message is not re-inserted as a duplicate user turn.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobileTests/ChatViewModelSendTests.swift`, `HermesMobileTests/ChatViewModelMergeDedupTests.swift`

## Never drop the first words of a dictation

A dictation write lands only while the draft text and the editor's publish generation (`ComposerSelection.publishGeneration`) still match what the session last saw, so a dictation never overwrites an edit, even one undone back to the same text. Applied to the first write, that check threw away a whole host transcript (#1638): host STT writes once, after the user has waited, and on affected phones the check failed on an empty draft nobody touched. `ComposerVoiceDraftUpdateSession` therefore lets the first write fall back to an insertion at the current caret, clamped to the draft, when the starting span no longer applies. An insertion removes no text, so there is nothing to protect yet; every later write still ends the dictation on any change.

Lives in: `HermesMobile/Features/Chat/ComposerVoiceInputController.swift`, `HermesMobileTests/ComposerVoiceDraftComposerTests.swift`
