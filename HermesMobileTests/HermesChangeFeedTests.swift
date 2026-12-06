import XCTest
import Observation
@testable import HermesMobile

@MainActor final class HermesChangeFeedTests: XCTestCase {
    func testAttachingReadsOnceAndABurstDuringThatReadAsksForOneMore() async {
        let wire = HermesSessionListWire()
        let probe = FeedProbe(wires: [wire])
        probe.holdsFirstChange = true
        let feed = probe.makeFeed()
        let running = Task { await feed.run { await probe.change() } }
        defer { running.cancel() }
        await waitUntil("attaching reads once") { probe.changes == 1 }

        for _ in 0..<3 { wire.emit("cron.changed") }
        await waitUntil("the burst went quiet") { probe.quietPasses == 3 }
        XCTAssertEqual(probe.changes, 1, "no second change while the first is out")

        probe.release()
        await waitUntil("one more change") { probe.changes == 2 }
    }

    func testAnEventOfAnotherTypeChangesNothing() async {
        let wire = HermesSessionListWire()
        let probe = FeedProbe(wires: [wire])
        let feed = probe.makeFeed()
        let running = Task { await feed.run { await probe.change() } }
        defer { running.cancel() }
        await waitUntil("attaching reads once") { probe.changes == 1 }

        wire.emit("sessions.changed")
        wire.emit("cron.changed")
        await waitUntil("changed") { probe.changes == 2 }
        XCTAssertEqual(probe.quietPasses, 1)
    }

    func testAReplacedClientsEventChangesNothing() async {
        let retired = HermesSessionListWire(), current = HermesSessionListWire()
        let probe = FeedProbe(wires: [retired, current])
        let feed = probe.makeFeed()
        let first = Task { await feed.run { await probe.change() } }
        await waitUntil("first attached") { probe.changes == 1 }
        first.cancel()
        let second = Task { await feed.run { await probe.change() } }
        defer { second.cancel() }
        await waitUntil("second attached") { probe.changes == 2 }

        retired.emit("cron.changed")
        current.emit("cron.changed")
        await waitUntil("changed") { probe.changes == 3 }
        XCTAssertEqual(probe.quietPasses, 1)
    }
}

@MainActor @Observable private final class FeedProbe {
    var quietPasses = 0
    var changes = 0
    var holdsFirstChange = false
    @ObservationIgnored private var wires: [HermesSessionListWire]
    @ObservationIgnored private var held: CheckedContinuation<Void, Never>?

    init(wires: [HermesSessionListWire]) { self.wires = wires }

    func makeFeed() -> HermesChangeFeed {
        HermesChangeFeed(events: ["cron.changed"], quiet: { [unowned self] in quietPasses += 1 },
                         makeWire: { [unowned self] in wires.removeFirst() })
    }

    func change() async {
        changes += 1
        if holdsFirstChange, changes == 1 { await withCheckedContinuation { held = $0 } }
    }

    func release() {
        held?.resume()
        held = nil
    }
}
