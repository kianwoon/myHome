import XCTest
@testable import TuyaBLE

/// The CoreBluetooth transport must never create a CBCentralManager under XCTest
/// (the test host has no Bluetooth usage description, so TCC would abort the process).
final class TuyaBLECentralTests: XCTestCase {
    func testUnderXCTestNoCentralIsCreatedAndAdvertsFinishEmpty() async {
        XCTAssertTrue(TuyaBLECentralTransport.isUnderXCTest)
        let transport = TuyaBLECentralTransport()
        var heard = 0
        for await _ in transport.adverts() { heard += 1 }
        XCTAssertEqual(heard, 0)
    }

    func testUnderXCTestConnectFailsAsBluetoothUnavailable() async {
        let transport = TuyaBLECentralTransport()
        do {
            _ = try await transport.connect(UUID().uuidString, timeout: 1)
            XCTFail("expected bluetoothUnavailable")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .bluetoothUnavailable)
        }
    }
}
