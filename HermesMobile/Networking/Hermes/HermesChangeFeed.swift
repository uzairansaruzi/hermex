import SwiftUI

@MainActor
final class HermesChangeFeed {
    private let events: Set<String>
    private let makeWire: @MainActor () -> any BotTransport
    private let quiet: @MainActor () async throws -> Void
    private var wire: (any BotTransport)?
    private var quietTask: Task<Void, Never>?
    private var changeTask: Task<Void, Never>?
    private var changedAgain = false

    convenience init(connection: HermesConnection, events: Set<String>) {
        self.init(events: events) { BotClient(http: connection) }
    }

    init(events: Set<String>,
         quiet: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) },
         makeWire: @escaping @MainActor () -> any BotTransport) {
        self.events = events
        self.quiet = quiet
        self.makeWire = makeWire
    }

    func run(catchingUp: Bool = false, onChange: @escaping @MainActor () async -> Void) async {
        end()
        let wire = makeWire()
        self.wire = wire
        let (open, closing) = AsyncStream.makeStream(of: Never.self)
        wire.onEvent = { [weak self, weak wire] event in
            guard let self, let wire, self.wire === wire,
                  let type = event["type"].text, self.events.contains(type) else { return }
            self.noteChange(on: wire, onChange)
        }
        wire.onDisconnect = { _ in closing.finish() }
        defer {
            wire.close()
            if self.wire === wire { end() }
        }
        do { try await wire.connect() } catch { return }
        if catchingUp { requestChange(on: wire, onChange) }
        for await _ in open {}
    }

    private func end() {
        wire = nil
        quietTask?.cancel(); quietTask = nil
        changeTask?.cancel(); changeTask = nil
        changedAgain = false
    }

    private func noteChange(on wire: any BotTransport, _ onChange: @escaping @MainActor () async -> Void) {
        quietTask?.cancel()
        quietTask = Task { [weak self, quiet] in
            guard (try? await quiet()) != nil, !Task.isCancelled, let self, self.wire === wire else { return }
            self.quietTask = nil
            self.requestChange(on: wire, onChange)
        }
    }

    private func requestChange(on wire: any BotTransport, _ onChange: @escaping @MainActor () async -> Void) {
        changedAgain = true
        guard changeTask == nil else { return }
        changeTask = Task { [weak self] in
            while let self, self.changedAgain, self.wire === wire, !Task.isCancelled {
                self.changedAgain = false
                await onChange()
            }
            guard let self, self.wire === wire else { return }
            self.changeTask = nil
        }
    }
}

private struct HermesChangeFollowing: ViewModifier {
    let feed: HermesChangeFeed?
    let refresh: @MainActor () async -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var missedChanges = false

    func body(content: Content) -> some View {
        content.task(id: scenePhase == .background) {
            guard let feed else { return }
            guard scenePhase != .background else { missedChanges = true; return }
            let catchingUp = missedChanges
            missedChanges = false
            await feed.run(catchingUp: catchingUp, onChange: refresh)
        }
    }
}

extension View {
    func followsHermesChanges(_ feed: HermesChangeFeed?, refresh: @escaping @MainActor () async -> Void) -> some View {
        modifier(HermesChangeFollowing(feed: feed, refresh: refresh))
    }
}
