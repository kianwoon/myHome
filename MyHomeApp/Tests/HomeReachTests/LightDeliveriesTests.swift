import XCTest
@testable import HomeReach

@MainActor
final class LightDeliveriesTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    /// Starts waiting, and gives the wait time to begin before the outcomes arrive.
    private func waiting(_ deliveries: LightDeliveries, _ ids: [String]) async -> Task<Set<String>, Never> {
        let start = self.start
        let task = Task { await deliveries.unanswered(ids, since: start) }
        await Task.yield()
        return task
    }

    func testNothingSentIsNothingToWaitFor() async {
        let failed = await LightDeliveries().unanswered(["a"], since: start)
        XCTAssertEqual(failed, [])
    }

    func testWaitsForEveryLightAndNamesTheOneThatDidNotAnswer() async {
        let deliveries = LightDeliveries()
        deliveries.begin("a", sequence: 1, at: start)
        deliveries.begin("b", sequence: 1, at: start)
        let task = await waiting(deliveries, ["a", "b"])
        deliveries.finish("a", sequence: 1, took: true)
        await Task.yield()
        deliveries.finish("b", sequence: 1, took: false)
        let failed = await task.value
        XCTAssertEqual(failed, ["b"])
    }

    func testAnOlderFailureIsNotBlamedOnThisCommand() async {
        let deliveries = LightDeliveries()
        deliveries.begin("a", sequence: 1, at: start.addingTimeInterval(-1))
        deliveries.finish("a", sequence: 1, took: false)
        let failed = await deliveries.unanswered(["a"], since: start)
        XCTAssertEqual(failed, [])
    }

    func testTheOutcomeOfAReplacedCommandIsIgnored() async {
        let deliveries = LightDeliveries()
        deliveries.begin("a", sequence: 1, at: start)
        deliveries.begin("a", sequence: 2, at: start)
        deliveries.finish("a", sequence: 1, took: false)
        deliveries.finish("a", sequence: 2, took: true)
        let failed = await deliveries.unanswered(["a"], since: start)
        XCTAssertEqual(failed, [])
    }

    func testANewerCommandByAnotherRouteEndsTheWait() async {
        let deliveries = LightDeliveries()
        deliveries.begin("a", sequence: 1, at: start)
        let task = await waiting(deliveries, ["a"])
        deliveries.forget(["a"])
        let failed = await task.value
        XCTAssertEqual(failed, [])
    }

    func testStoppingEndsTheWaitAndCountsTheSilentLight() async {
        let deliveries = LightDeliveries()
        deliveries.begin("a", sequence: 1, at: start)
        deliveries.begin("b", sequence: 1, at: start)
        deliveries.finish("a", sequence: 1, took: true)
        let task = await waiting(deliveries, ["a", "b"])
        task.cancel()
        let failed = await task.value
        XCTAssertEqual(failed, ["b"])
    }
}
