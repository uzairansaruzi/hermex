# 0082. Hermes chat files and voice

Area: networking-hermes

## Fetch remote MEDIA documents without server credentials

`ChatView.hermesFilePreviewData` is the capped preview download behind `hermesFilePreviewItem`. A sent chip and a MEDIA document's host path download from this chat's attach, as the card's export does, so a result that lands after a reattach is dropped (#1030). A remote MEDIA document is a public, cookie-less fetch with neither server's credentials. The whole file, past the cap included, exports from the card's own download button.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`

## Confirm Hermes file chips with `complete.path` per candidate

`ChatViewModel.listedFileReferences` reports which wanted files the source lists in a directory and which it answered for at all. A webui folder is listed once, through the cache the `@` panel fills, so it answers all of them or throws. A Hermes chat asks `complete.path` for each candidate's own path: the host lists the folder's entries that start with the name, so a folder past its 30-row cap still confirms one. One candidate's failed lookup leaves only that candidate unanswered; its siblings keep their answers.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Keep speech on the chat's connection and Profile

The Profile selects the voice. A gateway ticket for a Webapp cannot open the speech socket. `HermesConnection.speakStreamUpgrade` mints a separate `speak-stream` ticket there and uses a dashboard ticket or the page token elsewhere. The speech socket can finish after the gateway suspends, so retiring a connection also stops its speech independently of the gateway ([#1740](https://github.com/uzairansaruzi/hermex/issues/1740)).

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesREST.swift`, `HermesMobile/Networking/Bots/BotClient.swift`

## Flush live speech before each tool and drain it in order

Hermes splits sentences and strips Markdown from the live text. A tool can take longer than a tunnel keeps a quiet socket open. `HermesChatTurnCoordinator` sends only live reply deltas and ends a stretch at a tool, completion or backgrounding. `HermesReplySpeech` starts the next socket as text arrives and waits for the previous player's last sample to play. If the socket fails after audio starts, resending any part of the text could repeat words because the host sends no text offsets. A failed open or an explicit fallback before audio can safely use the device voice.

Automatic playback uses `.soloAmbient` so the Ring/Silent switch can silence it. Stop and interruptions discard the queue and silence the rest of that reply, including later stretches.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/HermesReplySpeech.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Assemble a complete WAV before playing a tapped Listen

The single-clip endpoint could lose everything after the first provider chunk when the host lacked ffmpeg ([#1072](https://github.com/uzairansaruzi/hermex/issues/1072)). The streaming endpoint supplies mono 16-bit PCM at the rate in its start frame. Frame boundaries can split a sample. `HermesSpeechStream` carries the odd byte forward and requires a clean end before handing a WAV to the seekable Listen player. No part has played yet, so an incomplete clip can fall back to the full text on device.

Lives in: `HermesMobile/Networking/Hermes/HermesSpeechStream.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
