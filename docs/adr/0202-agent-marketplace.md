# 0202. Agent marketplace

Area: bots, networking-hermes

The marketplace routes, `/api/profiles/catalog` and `/api/profiles/catalog/setup`, arrived in Hermes v1.1.3. A host without them answers with its missing-route 404 or a 405, which `HermesAgentsClient` turns into `hostTooOld`; a 404 for an unknown agent has a different body.

## Settle a lost Add from the host's receipts

Adding an agent copies files and installs skills, so the connection can drop after the host has finished. `AgentMarketModel.add` then reads the host's `installed` list and counts the agent as added only if that list has the same agent under the same Profile name. Until it does, the model remembers the name for that connection, even if the marketplace is closed and reopened. It checks the list again before the next try and sends the same name, including one the person typed. The host refuses a name that is in use, so a retry can't make a second copy. That refusal then means the first Add is still running, so it must not open the name prompt: a second name would add the agent twice.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`

## Recognize a taken name and a changed agent by the host's sentences

Both refusals are a 409 and only the sentence tells them apart. `HermesAgentsClient.add` matches the whole sentence; any other refusal is shown as the host wrote it.

Lives in: `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`

## Send the reviewed version, and leave out an empty commit

`expected_version` and `expected_sha` make the host refuse an agent that changed after its page was read. Agents bundled with Hermes have an empty `sha`, so it is left out.

Lives in: `HermesMobile/Networking/Hermes/HermesREST.swift`

## Create the chat after adding an agent

The host's install makes a Profile but no Bot Chat, and a Bot without one can't be opened. `AgentMarketModel.prepareChat` runs `BotTransport.ensureBotChat`, the same step `BotCreator` uses. It looks for a chat first, so opening again after a failure is safe.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`, `HermesMobile/Features/Bots/BotCreator.swift`

## Send model keys to Providers and the rest to API Keys

The setup route names missing keys without saying what they are for. API Keys doesn't list a key such as `XAI_API_KEY`, which the host files under `provider`, so `AgentMarketModel` looks up each name in `/api/env` and links to the screen that shows it.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`

## Load a bundled agent's picture from the hermes-agent repository

The catalog gives no image for an agent bundled with Hermes. `HermesAgent` builds its address on GitHub from the agent's ID. It loads through `PluginImageLoader`, without cookies or sign-ins (ADR 0089).

Lives in: `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`

## Crop Bot pictures to a square when they are decoded

Marketplace pictures are 4:3, and every Bot avatar view fits the picture into a square, which left a thin strip. `BotAvatarStore.asset` crops a picture that isn't square and rounds its corners, so no view has to handle it. Square pictures are left alone because Hermex's own avatars already have their shape.

Lives in: `HermesMobile/Features/Bots/BotAvatarStore.swift`
