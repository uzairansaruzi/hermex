# 0050. Listen playback

Area: chat-transcript

## Toggle Listen off by listeningMessageID to debounce double taps

Tapping the message that is already listening, whether fetching server audio or playing on either engine, toggles it off. `ChatViewModel` matches on `listeningMessageID` alone, not `isSpeaking`, which also debounces rapid double taps: the second tap stops cleanly instead of firing a second speech request into webui's ~2 s `/api/tts` rate limit or stacking audio (#15).

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Activate the Listen audio session only once audio is in hand

Server speech can be slow or unreachable, and activating the non-mixable playback session before the fetch would silence other audio while Hermex has nothing to play (review on #35 and #332). `ChatViewModel` does not activate it when Listen starts; `startListenAudioPlayback` activates it once decodable audio is in hand, immediately before playback, so neither the network wait nor the on-device render holds it. The session routes speech to the speaker, not the earpiece (#252). If `play()` fails, it is released again so other audio resumes while the on-device voice renders, and the loading bar is left untouched. A failed server attempt also hands the session back before the on-device render runs, so other audio isn't held silent and the loading bar never shows the failed audio's length.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobileTests/ChatViewModelSendTests.swift`

## Resend Now Playing after a Listen speed change settles

iOS reads Now Playing's state from the audio itself, and a rate change mid-play makes it report Stopped about 60 ms later while speech carries on, so the Lock Screen would show a paused reply whose play button does nothing. `ChatViewModel` sends Now Playing again (`updateListenNowPlaying`) once that settles, after `listenSpeedChangeSettleDelay`, which puts it back to Playing.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Commit a Hermes Listen seek when the slider settles

On the iOS 27.2 simulator a drag on a long WAV delivered `onEditingChanged(true)` and updated the thumb, but the matching `false` arrived only after another tap. The player kept playing from its original position while the bar showed a frozen preview. Commit on release as usual and also when the last preview has been stable for 200 ms. Tying the task to the preview cancels it on the next value, a normal release, or dismissal of the bar.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Tick Listen progress in the playback bar, only while the app is open

`ListenPlaybackBar` reads the playback position itself and samples the player five times a second from its own task, which runs only while a reply plays and the app is not in the background. The chat screen builds the transcript and the composer in the closure that places the bar, so a position read there re-ran both on every tick. Audio keeps the app running behind the Lock Screen, where a timer in `ChatViewModel` kept firing with nothing on screen, and every path that starts playback, the Lock Screen's play button included, would have had to know not to start it. Now Playing therefore can't rely on the tick: `updateListenNowPlaying` samples the player before it reports the position.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## End Listen on an AVAudioPlayer decode error

A mid-playback decode error fires `audioPlayerDecodeErrorDidOccur` instead of, or as well as, the finish callback; without handling it the Listen state stays stuck "listening" forever. `ListenAudioPlayer` routes it to `onFinish` too. A double fire is harmless because the completion handler drops callbacks from a player that is no longer active.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## End the on-device render on didFinish, not on an empty buffer

`AVSpeechSynthesizer.write` delivers a zero-length buffer at each internal chunk boundary of a long utterance and keeps delivering audio afterwards; only `speechSynthesizer(_:didFinish:)` marks the end. A 4,210-character Spanish reply produced 21 empty buffers and 307.9 s of audio on macOS with `didFinish` right after the last buffer, and a 40-sentence English reply on iOS 27.2 Simulator was cut to 13.1 s on the first empty buffer before the fix. `OnDeviceSpeechRender` ignores empty buffers and completes on `didFinish`.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`
