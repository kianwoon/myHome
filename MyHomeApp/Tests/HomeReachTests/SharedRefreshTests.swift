import HomeReach
import XCTest

@MainActor
final class SharedRefreshTests: XCTestCase {
    /// Work that waits until it is let go, and notes how it ended.
    @MainActor
    private final class Work {
        private var gate: CheckedContinuation<Void, Never>?
        private(set) var started = 0
        private(set) var cancelled = false

        func run() async {
            started += 1
            await withCheckedContinuation { gate = $0 }
            cancelled = Task.isCancelled
        }

        func finish() {
            gate?.resume()
            gate = nil
        }
    }

    private let refresh = SharedRefresh()

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testASecondCallerJoins() async {
        let first = Work(), second = Work()
        let one = Task { await refresh.run { await first.run() } }
        await settle()
        let two = Task { await refresh.run { await second.run() } }
        await settle()
        first.finish()
        await one.value
        await two.value
        XCTAssertEqual(first.started, 1)
        XCTAssertEqual(second.started, 0)
        XCTAssertFalse(first.cancelled)
    }

    func testReplacingStartsFreshAndTheOldCallerWaitsForIt() async {
        let frozen = Work(), fresh = Work()
        var oldCallerDone = false
        let old = Task {
            await refresh.run { await frozen.run() }
            oldCallerDone = true
        }
        await settle()
        let new = Task { await refresh.run(replacing: true) { await fresh.run() } }
        await settle()
        XCTAssertEqual(fresh.started, 1)
        frozen.finish()
        await settle()
        XCTAssertTrue(frozen.cancelled)
        XCTAssertFalse(oldCallerDone)
        fresh.finish()
        await new.value
        await old.value
        XCTAssertFalse(fresh.cancelled)
    }

    func testAReplacedRefreshEndingDoesNotHideTheNewOne() async {
        let frozen = Work(), fresh = Work(), third = Work()
        let old = Task { await refresh.run { await frozen.run() } }
        await settle()
        let new = Task { await refresh.run(replacing: true) { await fresh.run() } }
        await settle()
        frozen.finish()
        await settle()
        let joiner = Task { await refresh.run { await third.run() } }
        await settle()
        XCTAssertEqual(third.started, 0)
        fresh.finish()
        await old.value
        await new.value
        await joiner.value
    }

    func testTheNextRefreshAfterOneEndedRuns() async {
        var runs = 0
        await refresh.run { runs += 1 }
        await refresh.run { runs += 1 }
        await refresh.run(replacing: true) { runs += 1 }
        XCTAssertEqual(runs, 3)
    }
}
