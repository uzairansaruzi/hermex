# 0082. Hermes chat files and voice

Area: networking-hermes

## Fetch remote MEDIA documents without server credentials

`ChatView.hermesFilePreviewData` is the capped preview download behind `hermesFilePreviewItem`. A sent chip and a MEDIA document's host path download from this chat's attach, as the card's export does, so a result that lands after a reattach is dropped (#1030). A remote MEDIA document is a public, cookie-less fetch with neither server's credentials. The whole file, past the cap included, exports from the card's own download button.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`

## Confirm Hermes file chips with `complete.path` per candidate

`ChatViewModel.listedFileReferences` reports which wanted files the source lists in a directory and which it answered for at all. A webui folder is listed once, through the cache the `@` panel fills, so it answers all of them or throws. A Hermes chat asks `complete.path` for each candidate's own path: the host lists the folder's entries that start with the name, so a folder past its 30-row cap still confirms one. One candidate's failed lookup leaves only that candidate unanswered; its siblings keep their answers.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Keep speech on the chat's connection and Profile

The Profile selects the voice. A gateway ticket for a Webapp cannot open the speech socket. `HermesConnection.audioStreamUpgrade` mints a separate `speak-stream` (or `transcribe-stream`) ticket there and uses a dashboard ticket or the page token elsewhere. The speech socket can finish after the gateway suspends, so retiring a connection also stops its speech independently of the gateway ([#1740](https://github.com/uzairansaruzi/hermex/issues/1740)).

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesREST.swift`, `HermesMobile/Networking/Bots/BotClient.swift`

## Flush live speech before each tool and drain it in order

Hermes splits sentences and strips Markdown from the live text. A tool can take longer than a tunnel keeps a quiet socket open. `HermesChatTurnCoordinator` sends only live reply deltas and ends a stretch at a tool, completion or backgrounding. `HermesReplySpeech` queues later stretches as text until the previous player's last sample plays. The player schedules at most one second of audio and requests more frames as it drains. This bounds memory even when synthesis runs far ahead of playback. If the socket fails after audio starts, playback stops for the rest of the reply. The host sends no text offsets, so resending any part could repeat words. A failed open or an explicit fallback before audio can safely use the device voice.

Automatic playback uses `.soloAmbient` so the Ring/Silent switch can silence it. A tapped attachment or recording takes priority. Once a live delta starts speech, Stop Listening stays available through quiet tool gaps until both the turn and playback finish. Headphone removal, interruptions and Stop give up playback even during preparation or a gap, so the rest of the reply stays silent. When history replaces a live row, the saved answer inherits Stop Listening only under the matching prompt. Without a complete receipt, the turn start must identify one settled prompt.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/HermesReplySpeech.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Release reply speech without an isolated deinit

On iOS 18, an `isolated deinit` closes the app with "pointer being freed was not allocated" when the object goes away outside a task while a task-local value is set. The bug is in the Swift runtime that comes with iOS ([report](https://forums.swift.org/t/pointer-being-freed-was-not-allocated-unless-i-have-an-empty-deinit/84034), [fix](https://github.com/swiftlang/swift/commit/29245e4ef29d7cd039c31918993f7d25aae8382b)), so building with a newer Xcode doesn't help. `HermesReplySpeech` therefore has a plain `deinit` that hands its streams and its player to a main-actor task to stop them.

Lives in: `HermesMobile/Features/Chat/HermesReplySpeech.swift`

## Assemble a seekable WAV before playing a tapped Listen

The single-clip endpoint could lose everything after the first provider chunk when the host lacked ffmpeg ([#1072](https://github.com/uzairansaruzi/hermex/issues/1072)). The streaming endpoint supplies mono 16-bit PCM at the rate in its start frame. Frame boundaries can split a sample. `HermesSpeechStream` carries the odd byte forward and requires audio followed by `end` on a sample boundary. If the transport fails or the audio is malformed, Listen can render the full text on device before anything plays.

At the `2e0157dd` pin, `hermes_cli/web_routers/audio.py` catches provider errors and sends `fallback` only if no audio was produced. After any PCM it sends the same `end` as on success (lines 737–747 and 776–783). The client cannot tell a shorter valid clip from a truncated one until the host distinguishes those outcomes.

`HermesSpeechClip` writes one frame at a time to a temporary file. Protection until first authentication lets the player reopen it for Lock Screen playback if the phone locks during preparation. The player retains the file for seeking, and releasing the clip removes it on failure, cancellation or playback completion.

Lives in: `HermesMobile/Networking/Hermes/HermesSpeechStream.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
