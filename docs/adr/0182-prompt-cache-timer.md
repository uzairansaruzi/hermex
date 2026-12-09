# 0182. Prompt cache timer

Area: chat

## Read the cache end from every frame that carries one

Hermes sends the prompt cache's end (epoch seconds) in three places: `cache_warm_until` inside the nested `usage` of `session.usage` and `message.complete`, `prompt_cache_warm_until` at the top level of `session.usage`, and `cache_warm_until` in `session.info`'s `usage` when a chat opens or resumes. The cold frame a compaction, model switch or reset publishes is top-level only (`{"prompt_cache_warm_until": 0.0}`), so reading only the nested view misses it. A complete `usage` (it always carries `calls`) without the field means the window is unknown and clears it; a partial frame keeps the last value. `HermesChatTurnCoordinator.promptCache` applies these rules, matching `mergeUsage` in hermes-agent's `apps/shared/src/usage-tick.ts`. The first turn on an OpenAI-spec route often reports no window, because the host records one only once a request reads the cache.

Checked at the `HERMES_AGENT_TESTED_SHA` pin (2e0157dd) in `gateway/session_usage.py` and `agent/prompt_cache_clock.py`.

## Tick with a task, not a TimelineView

The badge changes once a minute and turns cold at the deadline. A `TimelineView` with an explicit schedule drew the minute steps but never drew its last entry on iOS 27.2, so the composer stayed on `<1m` after the cache had gone cold. `PromptCacheTimeline` instead sleeps in a `.task(id:)` until `PromptCacheClock.nextChange`, which lands half a second after each boundary so a slightly early wake still reads the new state. The task restarts when the deadline changes and is cancelled with the view; when cold, it stops.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/ContextWindowIndicatorView.swift`, `HermesMobile/Features/Chat/ChatComposerSelectorControls.swift`, `HermesMobile/Features/Chat/ChatComposerSelectorSheets.swift`
