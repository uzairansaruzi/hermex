# 0202. Agent marketplace

Area: bots, networking-hermes

The marketplace routes, `/api/profiles/catalog` and `/api/profiles/catalog/setup`, arrived in Hermes v1.1.3. A host without them answers with its missing-route 404 or a 405, which `HermesAgentsClient` turns into `hostTooOld`; a 404 for an unknown agent has a different body.

## Settle a lost Add from the host's receipts

Adding an agent copies files and installs skills, so the connection can drop after the host has finished. `AgentMarketModel.add` then reads the host's `installed` list and counts the agent as added only if that list has the same agent under the same Profile name. Until it does, the model remembers the name for that connection, even if the marketplace is closed and reopened, and the next try sends the same name, including one the person typed.

Hermes prepares the Profile in a hidden folder, writes its `catalog_id` there and then renames the folder into place, so a name and its receipt appear together. That makes a taken name safe to act on. If the list has this agent under that name, an earlier Add finished, so it is opened and not added again. If a list read after the refusal doesn't, the name belongs to another Bot, no earlier Add can still claim it, and the app asks for a new name. If the list can't be read, the app doesn't ask, because a second name could add the agent twice.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`

## Recognize a taken name and a changed agent by the host's sentences

Both refusals are a 409 and only the sentence tells them apart. `HermesAgentsClient.add` matches the whole sentence; any other refusal is shown as the host wrote it.

Lives in: `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`

## Send the reviewed version, and leave out an empty commit

`expected_version` and `expected_sha` make the host refuse an agent that changed after its page was read. Agents bundled with Hermes have an empty `sha`, so it is left out. When a changed agent replaces the one on screen, `AgentPage` turns "Use my model key" off, because the key was offered to the version the person reviewed.

Lives in: `HermesMobile/Networking/Hermes/HermesREST.swift`

## Create the chat after adding an agent

The host's install makes a Profile but no Bot Chat, and a Bot without one can't be opened. `AgentMarketModel.prepareChat` runs `BotTransport.ensureBotChat`, the same step `BotCreator` uses. It looks for a chat first, so opening again after a failure is safe.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`, `HermesMobile/Features/Bots/BotCreator.swift`

## Send model keys to Providers and the rest to API Keys

The setup route names missing keys without saying what they are for. API Keys doesn't list a key such as `XAI_API_KEY`, which the host files under `provider`, so `AgentMarketModel` looks up each name in `/api/env` and links to the screen that shows it. If either read fails, the setup counts as unknown: the agent's page stays open and offers Try Again, because guessing could link to a screen without the key.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`

## Load a bundled agent's picture from the hermes-agent repository

The catalog gives no image for an agent bundled with Hermes. `HermesAgent` builds its address on GitHub from the agent's ID. It loads through `PluginImageLoader`, without cookies or sign-ins (ADR 0089).

Lives in: `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`

## Crop Bot pictures to a square when they are decoded

Marketplace pictures are 4:3, and every Bot avatar view fits the picture into a square, which left a thin strip. `BotAvatarStore.asset` crops a picture that isn't square and rounds its corners, so no view has to handle it. Square pictures are left alone because Hermex's own avatars already have their shape.

Lives in: `HermesMobile/Features/Bots/BotAvatarStore.swift`

## Keep the page open for a required app

The setup route lists an agent's apps but always reports their status as `unknown`, so it can't say whether one is connected. `needsSetup` therefore counts a `required` app as unfinished, and the agent's page stays open after Add with its Connected Apps link. If the app is already connected, that costs one tap on Open Chat; opening the chat at once would hide a missing connection. Optional apps don't hold it.

Lives in: `HermesMobile/Features/Bots/AgentMarketModel.swift`, `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`

## Offer an agent's own first prompts in its empty Bot Chat

`/api/profiles/catalog?include_entries=false` lists each added agent with the `starters` from its installed copy, so a renamed or outdated copy still offers its own. `HermesChatTurnCoordinator.firstPrompts` reads it only for a connected, empty Bot Chat, and picks the row by Profile name. If the host has no such route or the read fails, no cards appear and nothing is reported, because the chat works without them.

Tapping a card puts the whole prompt in the draft and never sends it, as Hermes's desktop app does: many of the prompts are examples to edit. Anyone can publish an agent, so hidden characters are removed when the prompt is decoded. The cards are left out of short windows, where the message box needs the room, and show only their titles at accessibility text sizes. VoiceOver always reads the whole prompt.

Lives in: `HermesMobile/Networking/Hermes/HermesAgentsClient.swift`, `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/ChatComposerPresentation.swift`
