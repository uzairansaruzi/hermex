import Foundation
import Observation

struct BulkItem: Hashable, Sendable {
    let profile: String
    let id: String
}

extension SessionSummary {
    var bulkItem: BulkItem { BulkItem(profile: profile ?? "", id: id) }
}

extension CronJob {
    var bulkItem: BulkItem { BulkItem(profile: profile ?? "", id: id) }
}

enum BulkAction: Hashable, Sendable {
    case archive, unarchive, pause, resume

    var inverse: BulkAction {
        switch self {
        case .archive: .unarchive
        case .unarchive: .archive
        case .pause: .resume
        case .resume: .pause
        }
    }
}

enum BulkResult: Equatable, Sendable {
    case changed
    case unchanged
    case failed(String, endsRun: Bool)

    static func failure(_ error: Error, message: (Error) -> String) -> BulkResult {
        switch error as? BotFailure {
        case .stale?: return .failed(message(BotFailure.transport), endsRun: true)
        case .signInExpired?, .rejected(401)?: return .failed(message(error), endsRun: true)
        default: return .failed(message(error), endsRun: error.isCancellation || CacheFallbackPolicy.shouldUseCache(for: error))
        }
    }
}

struct BulkCandidates: Equatable {
    static let none = BulkCandidates([])
    static let offline = BulkCandidates([], isOffline: true)

    let items: [BulkItem]
    let isOffline: Bool
    private let actions: [BulkItem: BulkAction]

    init(_ candidates: [(BulkItem, BulkAction)], isOffline: Bool = false) {
        self.isOffline = isOffline
        items = candidates.map(\.0)
        actions = Dictionary(candidates, uniquingKeysWith: { first, _ in first })
    }

    subscript(item: BulkItem) -> BulkAction? { actions[item] }
}

struct BulkFailure: Equatable {
    let item: BulkItem
    let message: String
}

struct BulkOutcome: Equatable {
    let action: BulkAction
    let profile: String
    var isUndo = false
    var changed: [BulkItem] = []
    var failures: [BulkFailure] = []
    var notUndone: [BulkItem] = []
    var failuresBeforeUndo: [BulkFailure] = []

    mutating func settle(_ item: BulkItem) {
        failures.removeAll { $0.item == item }
        notUndone.removeAll { $0 == item }
    }
}

struct BulkProgress: Equatable {
    var done: Int
    let total: Int
}

struct BulkStopped: Error {}

@MainActor
struct BulkPermit {
    let isCurrent: () -> Bool
    let maySend: () -> Bool

    func validate() throws {
        guard maySend() else { throw BulkStopped() }
    }
}

@MainActor
struct BulkSource {
    let candidates: () -> BulkCandidates
    let change: (BulkAction, BulkItem, BulkPermit) async -> BulkResult
    let stillApplies: (BulkAction, BulkItem) -> Bool
    var finished: () -> Void = {}
}

@MainActor
@Observable
final class BulkSelection {
    private(set) var isActive = false
    private(set) var selected: Set<BulkItem> = []
    private(set) var outcome: BulkOutcome?
    private(set) var progress: BulkProgress?
    private(set) var isStopping = false

    @ObservationIgnored private var source: BulkSource?
    @ObservationIgnored private var generation = 0

    var isRunning: Bool { progress != nil }
    var profile: String? { selected.first?.profile ?? outcome?.profile }

    var unchangedCount: Int {
        let failed = Set(outcome.map { $0.failures + $0.failuresBeforeUndo }?.map(\.item) ?? [])
        return selected.count { !failed.contains($0) }
    }

    func begin(_ source: BulkSource) {
        end()
        self.source = source
        isActive = true
    }

    func end() {
        generation += 1
        isActive = false
        selected = []
        outcome = nil
        progress = nil
        isStopping = false
        source = nil
    }

    func stop() {
        if isRunning { isStopping = true }
    }

    func canPick(_ item: BulkItem, in candidates: BulkCandidates) -> Bool {
        guard candidates[item] != nil else { return false }
        return selected.first.map { $0.profile == item.profile } ?? true
    }

    func toggle(_ item: BulkItem) {
        guard isActive, !isRunning, let source else { return }
        if selected.remove(item) != nil {
            outcome?.failures.removeAll { $0.item == item }
            outcome?.failuresBeforeUndo.removeAll { $0.item == item }
            if let outcome, outcome.changed.isEmpty, outcome.failures.isEmpty, leftToUndo.isEmpty { self.outcome = nil }
            return
        }
        guard canPick(item, in: source.candidates()) else { return }
        outcome = nil
        selected.insert(item)
    }

    func keepOnly(_ candidates: BulkCandidates) {
        guard !candidates.isOffline else { return }
        let kept = selected.filter { candidates[$0] != nil }
        if kept != selected { selected = kept }
    }

    func failure(for item: BulkItem) -> String? {
        guard let outcome else { return nil }
        return (outcome.failures + outcome.failuresBeforeUndo).first { $0.item == item }?.message
    }

    func count(of action: BulkAction, in candidates: BulkCandidates) -> Int {
        selected.count { candidates[$0] == action }
    }

    private var outcomeToRetry: BulkOutcome? {
        guard let outcome, outcome.isUndo, outcome.failures.isEmpty, leftToUndo.isEmpty else { return outcome }
        return BulkOutcome(action: outcome.action.inverse, profile: outcome.profile, failures: outcome.failuresBeforeUndo)
    }

    func retryable(in candidates: BulkCandidates) -> [BulkItem] {
        guard let outcome = outcomeToRetry, !candidates.isOffline else { return [] }
        let failed = outcome.failures.map(\.item)
        guard outcome.isUndo else { return failed.filter { selected.contains($0) && candidates[$0] == outcome.action } }
        guard !failed.isEmpty, let source else { return [] }
        return failed.filter { source.stillApplies(outcome.action.inverse, $0) } + leftToUndo
    }

    var leftToUndo: [BulkItem] {
        guard let outcome, let source else { return [] }
        return outcome.notUndone.filter { source.stillApplies(outcome.action.inverse, $0) }
    }

    var undoable: [BulkItem] {
        guard let outcome, let source, !source.candidates().isOffline else { return [] }
        if outcome.isUndo { return outcome.failures.isEmpty ? leftToUndo : [] }
        return outcome.changed.reversed().filter { source.stillApplies(outcome.action, $0) }
    }

    @discardableResult
    func run(_ action: BulkAction) -> Task<Void, Never>? {
        guard let source else { return nil }
        let candidates = source.candidates()
        return start(action, candidates.items.filter { selected.contains($0) && candidates[$0] == action })
    }

    @discardableResult
    func retry() -> Task<Void, Never>? {
        guard let source, let outcome = outcomeToRetry else { return nil }
        return start(outcome.action, retryable(in: source.candidates()), after: outcome)
    }

    @discardableResult
    func undo() -> Task<Void, Never>? {
        guard let outcome else { return nil }
        if outcome.isUndo { return start(outcome.action, undoable, after: outcome) }
        return start(outcome.action.inverse, undoable, after: BulkOutcome(
            action: outcome.action.inverse, profile: outcome.profile, isUndo: true, failuresBeforeUndo: outcome.failures
        ))
    }

    private func start(_ action: BulkAction, _ items: [BulkItem], after previous: BulkOutcome? = nil) -> Task<Void, Never>? {
        guard isActive, !isRunning, let source, let profile = items.first?.profile else { return nil }
        var result = previous ?? BulkOutcome(action: action, profile: profile)
        if result.isUndo {
            let failed = Set(result.failures.map(\.item))
            result.notUndone = items.filter { !failed.contains($0) }
        }
        progress = BulkProgress(done: 0, total: items.count)
        isStopping = false
        outcome = nil
        let run = generation
        return Task {
            await perform(action, items, from: source, into: result, run: run)
            if generation == run { source.finished() }
        }
    }

    private func perform(_ action: BulkAction, _ items: [BulkItem], from source: BulkSource,
                         into result: BulkOutcome, run: Int) async {
        guard generation == run else { return }
        var result = result
        let isUndo = result.isUndo
        for (index, item) in items.enumerated() {
            guard !isStopping else { break }
            guard isEligible(item, for: action, isUndo: isUndo, in: source) else {
                if isAlreadyDone(item, by: action, isUndo: isUndo, in: source) { result.settle(item) }
                continue
            }
            let answer = await source.change(action, item, BulkPermit(
                isCurrent: { self.generation == run },
                maySend: {
                    self.generation == run && !self.isStopping
                        && self.isEligible(item, for: action, isUndo: isUndo, in: source)
                }
            ))
            guard generation == run else { return }
            progress?.done = index + 1
            switch answer {
            case .changed:
                selected.remove(item)
                result.settle(item)
                result.changed.append(item)
            case .unchanged:
                let wasAnswered = !isStopping && isEligible(item, for: action, isUndo: isUndo, in: source)
                if wasAnswered || isAlreadyDone(item, by: action, isUndo: isUndo, in: source) { result.settle(item) }
            case .failed(let message, let endsRun):
                result.settle(item)
                result.failures.append(BulkFailure(item: item, message: message))
                if !isUndo, source.candidates()[item] != nil { selected.insert(item) }
                if endsRun { isStopping = true }
            }
        }
        progress = nil
        isStopping = false
        if !(result.changed.isEmpty && result.failures.isEmpty && result.notUndone.isEmpty) {
            outcome = result
        } else if !result.failuresBeforeUndo.isEmpty {
            outcome = BulkOutcome(action: action.inverse, profile: result.profile, failures: result.failuresBeforeUndo)
        }
    }

    private func isEligible(_ item: BulkItem, for action: BulkAction, isUndo: Bool, in source: BulkSource) -> Bool {
        if isUndo { return !source.candidates().isOffline && source.stillApplies(action.inverse, item) }
        return selected.contains(item) && source.candidates()[item] == action
    }

    private func isAlreadyDone(_ item: BulkItem, by action: BulkAction, isUndo: Bool, in source: BulkSource) -> Bool {
        if isUndo { return !source.stillApplies(action.inverse, item) }
        return source.candidates()[item].map { $0 != action } ?? false
    }
}
