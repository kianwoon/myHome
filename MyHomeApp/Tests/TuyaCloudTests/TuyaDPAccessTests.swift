import Foundation
import XCTest
@testable import TuyaCloud

/// The schema's access mode is carried onto each dp spec, so callers can tell
/// writable datapoints from read-only ones; an absent mode counts as writable.
final class TuyaDPAccessTests: XCTestCase {
    func testAccessModeIsKeptAndDrivesWritability() throws {
        let schema = try TuyaJSON.parse(Data("""
        [{"id": 1, "code": "a", "mode": "rw", "property": {"type": "bool"}},
         {"id": 2, "code": "b", "mode": "ro", "property": {"type": "bool"}},
         {"id": 3, "code": "c", "property": {"type": "bool"}}]
        """.utf8))
        let spec = TuyaProductSpec.normalise(schema.items)
        XCTAssertEqual(spec.spec["1"]?.access, "rw")
        XCTAssertEqual(spec.spec["1"]?.isWritable, true)
        XCTAssertEqual(spec.spec["2"]?.isWritable, false)
        XCTAssertNil(spec.spec["3"]?.access)
        XCTAssertEqual(spec.spec["3"]?.isWritable, true)
    }
}
