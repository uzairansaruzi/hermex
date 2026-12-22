# 0184. Response speed on Hermes chats

Area: chat

## Show the host's rolling rate

Hermes reports `avg_tps` inside the nested `usage` of `session.usage` and `message.complete`. It is output tokens over latency across the last ten model calls, so on a short turn it includes calls from earlier replies. It is not a rate for one reply. Hermex shows it as Response Speed because Hermes Desktop and the TUI show the same number, and Hermes sends nothing narrower. Timing the deltas on the phone would count tool runs and network stalls. The host leaves the field out when a provider reports no latency, and Hermex then shows no speed.

Checked at the `HERMES_AGENT_TESTED_SHA` pin (2e0157dd) in `tui_gateway/server.py` (`_get_usage`) and `gateway/session_usage.py`.

## Keep the rate through history refreshes

Saved session rows carry no rate, and a finished turn is replaced by its saved rows moments later. Hermex keeps each rate under the saved reply's row ID, which `persisted_turn.final_assistant_row_id` names in `message.complete`, and puts it back on every history read, older page and cache write. The first history read of an open chat also takes every rate the cache holds, because an older page would otherwise overwrite its cached rows without them. A queued follow-up can start before the finished turn's rows are read, so the rate can't depend on pairing the live row with the saved one.

The host replays at most 512 events, so a long reply that finishes in the background often arrives without its `message.complete`. The rate then comes from the attach snapshot's `info.usage` and goes to the newest saved reply. It is a session-wide rolling rate, so it belongs to the newest reply whichever turn Hermex was following. Replies Hermex never followed have no rate.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
