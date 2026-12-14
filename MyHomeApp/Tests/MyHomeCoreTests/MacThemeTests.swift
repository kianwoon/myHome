// MacTheme.plist (the Mac app's warm/cool white) must match the iPhone/iPad asset colour sets.
import BriturnCloud
import XCTest
@testable import MyHomeCore

final class MacThemeTests: XCTestCase {
    private static let tolerance = 0.0005
    private static let colorsetDirs = (warm: "LightWarmWhite", cool: "LightCoolWhite")

    private var appRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func colorset(_ name: String) throws -> BriturnRGB {
        let url = appRoot.appendingPathComponent("Sources/MyHomeMobile/Assets.xcassets/\(name).colorset/Contents.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let colors = try XCTUnwrap(root["colors"] as? [[String: Any]])
        let color = try XCTUnwrap(colors.first?["color"] as? [String: Any])
        let parts = try XCTUnwrap(color["components"] as? [String: String])
        func channel(_ key: String) throws -> Double { try XCTUnwrap(parts[key].flatMap(Double.init)) }
        return BriturnRGB(red: try channel("red"), green: try channel("green"), blue: try channel("blue"))
    }

    private func assertSame(_ lhs: BriturnRGB, _ rhs: BriturnRGB, _ label: String) {
        XCTAssertEqual(lhs.red, rhs.red, accuracy: Self.tolerance, "\(label) red")
        XCTAssertEqual(lhs.green, rhs.green, accuracy: Self.tolerance, "\(label) green")
        XCTAssertEqual(lhs.blue, rhs.blue, accuracy: Self.tolerance, "\(label) blue")
    }

    func testPlistMatchesTheIOSColourSets() throws {
        let plist = appRoot.appendingPathComponent("\(MacTheme.resourceName).\(MacTheme.resourceExtension)")
        let ends = try XCTUnwrap(MacTheme.endpoints(from: Data(contentsOf: plist)))
        assertSame(ends.warm, try colorset(Self.colorsetDirs.warm), "warm white")
        assertSame(ends.cool, try colorset(Self.colorsetDirs.cool), "cool white")
    }

    func testIncompletePlistGivesNoEndpoints() throws {
        let partial = try PropertyListSerialization.data(
            fromPropertyList: [MacTheme.warmKey: ["r": 1.0, "g": 0.5, "b": 0.0]], format: .xml, options: 0)
        XCTAssertNil(MacTheme.endpoints(from: partial))
        XCTAssertNil(MacTheme.endpoints(from: Data()))
    }

    func testOutOfRangeChannelIsRejected() throws {
        let colour: [String: Any] = ["r": 2.0, "g": 0.5, "b": 0.0]
        let bad = try PropertyListSerialization.data(
            fromPropertyList: [MacTheme.warmKey: colour, MacTheme.coolKey: colour], format: .xml, options: 0)
        XCTAssertNil(MacTheme.endpoints(from: bad))
    }
}
