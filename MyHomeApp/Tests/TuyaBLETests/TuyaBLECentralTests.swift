import XCTest
@testable import TuyaBLE

/// The CoreBluetooth transport must never create a CBCentralManager under XCTest
/// (the test host has no Bluetooth usage description, so TCC would abort the process).
final class TuyaBLECentralTests: XCTestCase {
    func testUnderXCTestNoCentralIsCreatedAndAdvertsFinishEmpty() async {
        XCTAssertTrue(TuyaBLECentralTransport.isUnderXCTest)
        let transport = TuyaBLECentralTransport(disconnectTimeout: 1)
        var heard = 0
        for await _ in transport.adverts() { heard += 1 }
        XCTAssertEqual(heard, 0)
    }

    // MARK: - Connection bookkeeping (CoreBluetooth-free)

    private final class Token {}
    private typealias Registry = TuyaBLEConnectionRegistry<Token, Token>

    func testSecondConnectToTheSamePeripheralIsRejectedAsBusy() throws {
        var registry = Registry()
        let id = UUID(), first = Token(), second = Token()
        try registry.register(first, for: id)
        XCTAssertThrowsError(try registry.register(second, for: id)) { XCTAssertEqual($0 as? TuyaBLEError, .busy) }
        // A different peripheral is independent.
        try registry.register(Token(), for: UUID())
        // The loser must not be able to release (and so cancel) the winner's attempt.
        XCTAssertFalse(registry.release(second, for: id))
        XCTAssertTrue(registry.attempts[id] === first)
        XCTAssertTrue(registry.release(first, for: id))
        XCTAssertNil(registry.attempts[id])
        // Once released the peripheral can be connected again.
        try registry.register(second, for: id)
    }

    func testLiveLinkBlocksANewAttemptAndReplacementReturnsTheOldLink() throws {
        var registry = Registry()
        let id = UUID(), old = Token(), new = Token()
        XCTAssertNil(registry.install(old, for: id))
        XCTAssertThrowsError(try registry.register(Token(), for: id)) { XCTAssertEqual($0 as? TuyaBLEError, .busy) }
        XCTAssertTrue(registry.install(new, for: id) === old, "the replaced link is handed back to be closed")
        XCTAssertTrue(registry.removeLink(for: id) === new)
        XCTAssertNoThrow(try registry.register(Token(), for: id))
    }

    func testRemoveAllReturnsEverythingAndEmptiesTheRegistry() throws {
        var registry = Registry()
        _ = registry.install(Token(), for: UUID())
        _ = registry.install(Token(), for: UUID())
        try registry.register(Token(), for: UUID())
        XCTAssertEqual(registry.removeAllLinks().count, 2)
        XCTAssertEqual(registry.removeAllAttempts().count, 1)
        XCTAssertTrue(registry.links.isEmpty && registry.attempts.isEmpty)
    }

    func testUnderXCTestConnectFailsAsBluetoothUnavailable() async {
        let transport = TuyaBLECentralTransport(disconnectTimeout: 1)
        do {
            _ = try await transport.connect(UUID().uuidString, timeout: 1)
            XCTFail("expected bluetoothUnavailable")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .bluetoothUnavailable)
        }
    }
}
