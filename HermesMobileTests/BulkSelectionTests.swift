import XCTest
@testable import HermesMobile

@MainActor final class BulkSelectionTests: XCTestCase {
    func testOnlyFailedItemsAreRetriedAndUndoRevertsEveryConfirmedChange() async {
        let host = BulkListHost(live: ["a", "b", "c"], paused: ["d"])
        host.refused = ["b"]
        let selection = host.selecting("a", "b", "c", "d")

        await selection.run(.pause)?.value

        XCTAssertEqual(selection.outcome?.changed, host.items("a", "c"))
        XCTAssertEqual(selection.failure(for: host.item("b")), "host refused")
        XCTAssertEqual(selection.selected, Set(host.items("b", "d")))
        XCTAssertEqual(selection.unchangedCount, 1)

        host.refused = []
        host.requests = []
        await selection.retry()?.value

        XCTAssertEqual(host.requests, host.items("b"))
        XCTAssertEqual(selection.selected, Set(host.items("d")))

        host.live.insert("a")
        host.paused.remove("a")
        host.requests = []
        await selection.undo()?.value

        XCTAssertEqual(host.requests, host.items("b", "c"), "Something else already resumed a")
        XCTAssertEqual(host.live, ["a", "b", "c"])
        XCTAssertTrue(selection.undoable.isEmpty)
    }

    func testStoppingKeepsTheAnswerInFlightAndSendsNothingMore() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a", "b")
        host.duringRequest = { selection.stop() }

        await selection.run(.pause)?.value

        XCTAssertEqual(host.requests, host.items("a"))
        XCTAssertEqual(selection.outcome?.changed, host.items("a"))
        XCTAssertEqual(selection.selected, Set(host.items("b")))
    }

    func testARowHiddenDuringTheRunIsLeftAlone() async {
        let host = BulkListHost(live: ["a", "b", "c"])
        let selection = host.selecting("a", "b", "c")
        host.duringRequest = { host.hidden = ["b"] }

        await selection.run(.pause)?.value

        XCTAssertEqual(host.requests, host.items("a", "c"))
    }

    func testLosingTheHostDuringUndoKeepsEveryUnrevertedItemRetryable() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a", "b")
        await selection.run(.pause)?.value
        host.isLost = true
        host.requests = []

        await selection.undo()?.value

        XCTAssertEqual(host.requests, host.items("b"))
        XCTAssertEqual(selection.retryable(in: host.candidates), host.items("b", "a"))

        host.duringCheck = { selection.stop() }
        await selection.retry()?.value

        XCTAssertEqual(selection.failure(for: host.item("b")), "offline")
        XCTAssertEqual(selection.retryable(in: host.candidates), host.items("b", "a"))
    }

    func testStoppingAnUndoKeepsTheRestToUndo() async {
        let host = BulkListHost(live: ["a", "b", "c"])
        let selection = host.selecting("a", "b", "c")
        await selection.run(.pause)?.value
        host.requests = []
        host.duringRequest = { selection.stop() }

        await selection.undo()?.value

        XCTAssertEqual(host.requests, host.items("c"))
        XCTAssertEqual(selection.undoable, host.items("b", "a"))

        host.duringRequest = nil
        await selection.undo()?.value
        XCTAssertEqual(host.live, ["a", "b", "c"])
        XCTAssertEqual(selection.outcome?.changed.count, 3)
    }

    func testDeselectingAFailedItemKeepsAStoppedUndo() async {
        let host = BulkListHost(live: ["a", "b"])
        host.refused = ["b"]
        let selection = host.selecting("a", "b")
        await selection.run(.pause)?.value
        host.requests = []
        host.duringCheck = { selection.stop() }
        await selection.undo()?.value
        host.duringCheck = nil

        selection.toggle(host.item("b"))

        XCTAssertEqual(selection.undoable, host.items("a"))
        await selection.undo()?.value
        XCTAssertEqual(host.requests, host.items("a"))
        XCTAssertTrue(selection.undoable.isEmpty)
    }

    func testLeavingDuringAnUndoSendsNothingMore() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a", "b")
        await selection.run(.pause)?.value
        host.requests = []
        host.finishes = 0
        host.duringCheck = { selection.end() }

        await selection.undo()?.value

        XCTAssertEqual(host.requests, [])
        XCTAssertEqual(host.finishes, 0)
        XCTAssertFalse(selection.isActive)
    }

    func testARunLeftBeforeItStartsDoesNotTouchTheNextSelection() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a")
        let left = selection.run(.pause)
        host.select("b", in: selection)
        var wasRunning = false
        host.duringRequest = { wasRunning = selection.isRunning }
        let next = selection.run(.pause)

        await left?.value
        await next?.value

        XCTAssertTrue(wasRunning)
        XCTAssertEqual(host.requests, host.items("b"))
        XCTAssertEqual(selection.outcome?.changed, host.items("b"))
    }

    func testStoppingARetryKeepsTheFailuresItDidNotReach() async {
        let host = BulkListHost(live: ["a", "b", "c"])
        host.refused = ["a", "b", "c"]
        let selection = host.selecting("a", "b", "c")
        await selection.run(.pause)?.value
        host.refused = []
        host.duringRequest = { selection.stop() }

        await selection.retry()?.value

        XCTAssertEqual(selection.outcome?.changed, host.items("a"))
        XCTAssertEqual(selection.failure(for: host.item("c")), "host refused")
        XCTAssertEqual(selection.retryable(in: host.candidates), host.items("b", "c"))
    }

    func testUndoKeepsTheReasonOfAnItemThatNeverChanged() async {
        let host = BulkListHost(live: ["a", "b"])
        host.refused = ["b"]
        let selection = host.selecting("a", "b")
        await selection.run(.pause)?.value

        await selection.undo()?.value

        XCTAssertEqual(selection.outcome?.changed, host.items("a"))
        XCTAssertEqual(selection.failure(for: host.item("b")), "host refused")
        XCTAssertEqual(selection.selected, Set(host.items("b")))
        XCTAssertEqual(selection.unchangedCount, 0)

        host.refused = []
        await selection.retry()?.value

        XCTAssertEqual(host.paused, ["b"], "Retry must not pause the item that was undone")
        XCTAssertEqual(selection.outcome?.changed, host.items("b"))
        XCTAssertEqual(selection.undoable, host.items("b"))
    }

    func testAnOfflineListKeepsFailuresToRetryOnceItIsBack() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a", "b")
        host.isLost = true
        await selection.run(.pause)?.value

        selection.keepOnly(.offline)
        XCTAssertTrue(selection.retryable(in: .offline).isEmpty)

        selection.keepOnly(host.candidates)
        XCTAssertEqual(selection.retryable(in: host.candidates), host.items("a"))
        XCTAssertEqual(selection.selected, Set(host.items("a", "b")))
    }

    func testUndoWaitsUntilTheListIsBackOnline() async {
        let host = BulkListHost(live: ["a", "b"])
        let selection = host.selecting("a", "b")
        await selection.run(.pause)?.value
        host.requests = []
        host.duringRequest = { host.isOffline = true }

        await selection.undo()?.value

        XCTAssertEqual(host.requests, host.items("b"))
        XCTAssertTrue(selection.undoable.isEmpty)

        host.isOffline = false
        XCTAssertEqual(selection.undoable, host.items("a"))
    }

    func testASelectionStaysInOneProfileWhenIDsMatch() {
        let host = BulkListHost(live: ["same"], twinProfile: "research")
        let selection = host.selecting("same")

        selection.toggle(BulkItem(profile: "research", id: "same"))

        XCTAssertEqual(selection.selected, Set(host.items("same")))
    }
}

@MainActor private final class BulkListHost {
    var live: Set<String>
    var paused: Set<String>
    var hidden: Set<String> = []
    var refused: Set<String> = []
    var isLost = false
    var isOffline = false
    var requests: [BulkItem] = []
    var duringRequest: (() -> Void)?
    var duringCheck: (() -> Void)?
    var finishes = 0
    private let twinProfile: String?

    init(live: Set<String>, paused: Set<String> = [], twinProfile: String? = nil) {
        self.live = live
        self.paused = paused
        self.twinProfile = twinProfile
    }

    func item(_ id: String) -> BulkItem { BulkItem(profile: "default", id: id) }
    func items(_ ids: String...) -> [BulkItem] { ids.map(item) }

    var candidates: BulkCandidates {
        if isOffline { return .offline }
        let shown = live.union(paused).subtracting(hidden).sorted()
        let own = shown.map { (item($0), live.contains($0) ? BulkAction.pause : .resume) }
        let twins = twinProfile.map { profile in shown.map { (BulkItem(profile: profile, id: $0), BulkAction.pause) } } ?? []
        return BulkCandidates(own + twins)
    }

    func selecting(_ ids: String...) -> BulkSelection {
        let selection = BulkSelection()
        select(ids, in: selection)
        return selection
    }

    func select(_ ids: String..., in selection: BulkSelection) { select(ids, in: selection) }

    private func select(_ ids: [String], in selection: BulkSelection) {
        selection.begin(BulkSource(
            candidates: { self.candidates },
            change: { await self.change($0, $1, permit: $2) },
            stillApplies: { ($0 == .pause ? self.paused : self.live).contains($1.id) },
            finished: { self.finishes += 1 }
        ))
        ids.map(item).forEach(selection.toggle)
    }

    private func change(_ action: BulkAction, _ item: BulkItem, permit: BulkPermit) async -> BulkResult {
        duringCheck?()
        guard permit.maySend() else { return .unchanged }
        requests.append(item)
        duringRequest?()
        if isLost { return .failed("offline", endsRun: true) }
        if refused.contains(item.id) { return .failed("host refused", endsRun: false) }
        if action == .pause {
            live.remove(item.id)
            paused.insert(item.id)
        } else {
            paused.remove(item.id)
            live.insert(item.id)
        }
        return .changed
    }
}

extension BulkPermit {
    static let always = BulkPermit(isCurrent: { true }, maySend: { true })
}
