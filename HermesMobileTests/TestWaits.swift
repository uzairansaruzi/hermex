import XCTest

extension XCTestCase {
    @MainActor
    func waitUntil(_ description: String, timeout: TimeInterval = 30, file: StaticString = #filePath,
                   line: UInt = #line, _ condition: @escaping @MainActor () -> Bool) async {
        while !condition() {
            let changed = XCTestExpectation(description: description)
            withObservationTracking { _ = condition() } onChange: { changed.fulfill() }
            guard await XCTWaiter().fulfillment(of: [changed], timeout: timeout) == .completed else {
                return XCTFail("Nothing changed while waiting for: \(description)", file: file, line: line)
            }
        }
    }
}

func awaitSignal(_ signal: XCTestExpectation, timeout: TimeInterval = 30,
                 file: StaticString = #filePath, line: UInt = #line) async {
    guard await XCTWaiter().fulfillment(of: [signal], timeout: timeout) == .completed else {
        return XCTFail("Never signaled: \(signal.expectationDescription)", file: file, line: line)
    }
}

struct CallCount {
    private(set) var value = 0
    private var waiters: [(target: Int, expectation: XCTestExpectation)] = []

    mutating func record() {
        value += 1
        waiters.removeAll { waiter in
            guard value >= waiter.target else { return false }
            waiter.expectation.fulfill()
            return true
        }
    }

    mutating func expectation(reaching target: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "call \(target)")
        if value >= target {
            expectation.fulfill()
        } else {
            waiters.append((target, expectation))
        }
        return expectation
    }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        storage = initial
    }

    var value: Value { lock.withLock { storage } }

    @discardableResult
    func mutate<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&storage) }
    }
}

extension LockedBox<Int> {
    @discardableResult
    func increment() -> Int {
        mutate { $0 += 1; return $0 }
    }
}

extension LockedBox<[String]> {
    func append(_ text: String) {
        mutate { $0.append(text) }
    }
}

func XCTAssertThrowsErrorAsync<T, E: Error & Equatable>(
    _ expression: @autoclosure () async throws -> T,
    _ expected: E,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("expected \(expected). \(message)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, message, file: file, line: line)
    } catch {
        XCTFail("expected \(expected), got \(error). \(message)", file: file, line: line)
    }
}
