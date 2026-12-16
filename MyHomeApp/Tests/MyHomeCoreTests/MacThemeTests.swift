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

    // MARK: - The Glow look (iPad "Option A") against its iPhone/iPad sources

    private func mobileFile(_ path: String) -> URL { appRoot.appendingPathComponent("Sources/MyHomeMobile/\(path)") }

    private func plistDict(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil) as? [String: Any])
    }

    private func shippedLook() throws -> MacGlowLook {
        let url = appRoot.appendingPathComponent("\(MacTheme.resourceName).\(MacTheme.resourceExtension)")
        return try XCTUnwrap(MacGlowLook.parse(from: Data(contentsOf: url)))
    }

    private func glowTheme() throws -> [String: Any] { try plistDict(mobileFile("GlowTheme.plist")) }

    /// One entry of an asset colour set: the dark appearance's or the default one. Components are decimals
    /// ("1.000") or 8-bit hex ("0x4C").
    private func glowColour(_ name: String, dark: Bool) throws -> BriturnRGB {
        let url = mobileFile("Assets.xcassets/Glow/\(name).colorset/Contents.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(root["colors"] as? [[String: Any]])
        let entry = try XCTUnwrap(entries.first { ($0["appearances"] != nil) == dark })
        let parts = try XCTUnwrap((entry["color"] as? [String: Any])?["components"] as? [String: String])
        func channel(_ key: String) throws -> Double {
            let text = try XCTUnwrap(parts[key])
            if text.hasPrefix("0x") { return Double(try XCTUnwrap(Int(text.dropFirst(2), radix: 16))) / 255 }
            return try XCTUnwrap(Double(text))
        }
        return BriturnRGB(red: try channel("red"), green: try channel("green"), blue: try channel("blue"))
    }

    private func number(_ dict: [String: Any], _ section: String, _ key: String) throws -> Double {
        let inner = try XCTUnwrap(dict[section] as? [String: Any], section)
        return try XCTUnwrap(inner[key] as? Double, "\(section).\(key)")
    }

    func testWallpaperMatchesTheIOSColourSetsAndStops() throws {
        let look = try shippedLook()
        let names = ["GlowWallpaperTop", "GlowWallpaperMid", "GlowWallpaperLow", "GlowWallpaperBottom"]
        XCTAssertEqual(look.wallpaper.light.count, names.count)
        XCTAssertEqual(look.wallpaper.dark.count, names.count)
        for (index, name) in names.enumerated() {
            assertSame(look.wallpaper.light[index].rgb, try glowColour(name, dark: false), "\(name) light")
            assertSame(look.wallpaper.dark[index].rgb, try glowColour(name, dark: true), "\(name) dark")
        }
        let theme = try glowTheme()
        let wallpaper = try XCTUnwrap(theme["wallpaper"] as? [String: Any])
        XCTAssertEqual(look.wallpaper.lightStops, wallpaper["lightStops"] as? [Double])
        XCTAssertEqual(look.wallpaper.darkStops, wallpaper["darkStops"] as? [Double])
    }

    func testGlassTileAndTypeColourMatchGlowTheme() throws {
        let look = try shippedLook()
        let theme = try glowTheme()
        func same(_ mac: Double, _ section: String, _ key: String) throws {
            XCTAssertEqual(mac, try number(theme, section, key), accuracy: Self.tolerance, "\(section).\(key)")
        }
        try same(look.glass.dimmedOpacity, "glass", "dimmedOpacity")
        try same(look.glass.subtextOpacity, "glass", "subtextOpacity")
        try same(look.glass.textShadowOpacity, "glass", "textShadowOpacity")
        try same(look.glass.textShadowBlur, "glass", "textShadowBlur")
        try same(look.glass.textShadowOffsetY, "glass", "textShadowOffsetY")
        try same(look.tile.radius, "tile", "radius")
        try same(look.tile.onFillOpacity, "tile", "onFillOpacity")
        try same(look.tile.onShadowOpacity, "tile", "onShadowOpacity")
        try same(look.tile.onShadowBlur, "tile", "onShadowBlur")
        try same(look.tile.onShadowOffsetY, "tile", "onShadowOffsetY")
        // The on stripe looks the same on all three apps (its insets differ with the tile's size).
        try same(look.tile.stripeWidth, "tile", "stripeWidth")
        try same(look.tile.stripeGap, "tile", "stripeGap")
        try same(look.tile.stripeGlowBlur, "tile", "stripeGlowBlur")
        try same(look.tile.stripeGlowNightOpacity, "tile", "stripeGlowNightOpacity")
        try same(look.tile.stripeGlowDayOpacity, "tile", "stripeGlowDayOpacity")
        try same(look.tile.stripeEdgeDayOpacity, "tile", "stripeEdgeDayOpacity")
        try same(look.tile.stripeEdgeWidth, "tile", "stripeEdgeWidth")
        try same(look.tile.stripeWellNightOpacity, "tile", "stripeWellNightOpacity")
        try same(look.tile.stripeWellDayOpacity, "tile", "stripeWellDayOpacity")
        try same(look.sceneCard.padding, "sceneCard", "padding")
        try same(look.sceneCard.contentSpacing, "sceneCard", "contentSpacing")
        try same(look.sceneCard.progressSpacing, "sceneCard", "progressSpacing")
        try same(look.sceneCard.nameSize, "sceneCard", "nameSize")
        try same(look.sceneCard.detailSize, "sceneCard", "detailSize")
        try same(look.sceneCard.capsuleHeight, "sceneCard", "capsuleHeight")
        try same(look.sceneCard.capsulePadding, "sceneCard", "capsulePadding")
        try same(look.sceneCard.capsuleTextSize, "sceneCard", "capsuleTextSize")
        try same(look.typeColour.minContrast, "typeColour", "minContrast")
        try same(look.typeColour.darkenStep, "typeColour", "darkenStep")
        let iosTypeColour = try XCTUnwrap(theme["typeColour"] as? [String: Any])
        XCTAssertEqual(look.typeColour.fallbackName, iosTypeColour["fallbackName"] as? String)
        assertSame(look.tileSubtext.rgb, try glowColour("GlowTileSubtext", dark: false), "tile subtext")
        assertSame(look.paper.rgb, try glowColour("GlowPaper", dark: false), "paper")
        assertSame(look.ink.rgb, try glowColour("GlowInk", dark: false), "ink")
        assertSame(look.dangerText.light.rgb, try glowColour("GlowDangerText", dark: false), "danger light")
        assertSame(look.dangerText.dark.rgb, try glowColour("GlowDangerText", dark: true), "danger dark")
        // Mac-only border: a faint edge, not a frame.
        XCTAssertTrue((0.05...0.4).contains(look.glass.borderOpacity))
        XCTAssertGreaterThan(look.glass.borderWidth, 0)
    }

    /// Day and Night switch at the same local hours on the Mac and on iPhone / iPad.
    func testDayHoursMatchTheIOSTheme() throws {
        let mac = try plistDict(appRoot.appendingPathComponent("MacTheme.plist"))
        let ios = try plistDict(mobileFile("GlowTheme.plist"))
        let macHours = try XCTUnwrap(mac[MacTheme.dayHoursKey] as? [String: String])
        XCTAssertEqual(macHours, ios[MacTheme.dayHoursKey] as? [String: String])
        let data = try Data(contentsOf: appRoot.appendingPathComponent("MacTheme.plist"))
        XCTAssertNotNil(MacTheme.dayHours(from: data))
    }

    func testTypeColoursMatchTheConfigExample() throws {
        let look = try shippedLook()
        let home = try XCTUnwrap(try plistDict(appRoot.appendingPathComponent("Config/TuyaCloud.example.plist"))["home"] as? [String: Any])
        let iosByKind = ["fan": "Fans", "curtain": "Curtains", "light": "Lights", "plug": "Plugs", "purifier": "Air purifiers"]
        let configured = try XCTUnwrap(home["typeColours"] as? [String: String])
        for (kind, iosName) in iosByKind {
            XCTAssertEqual(look.typeColours[kind], configured[iosName], "\(kind) colour")
        }
        XCTAssertEqual(look.typeColours["speaker"], home["speakerColour"] as? String)
        XCTAssertEqual(Set(look.typeColours.keys), Set(iosByKind.keys).union(["speaker"]))
        XCTAssertTrue(look.typeColours.values.allSatisfy { MacColourName(rawValue: $0) != nil })
        XCTAssertEqual(look.colourName(forKind: "kettle").rawValue, look.typeColour.fallbackName)
    }

    func testLegibleDarkensAColourUntilItHasContrast() throws {
        let look = try shippedLook()
        let yellow = BriturnRGB(red: 1, green: 0.8, blue: 0)
        XCTAssertLessThan(yellow.whiteContrast, look.typeColour.minContrast)
        XCTAssertGreaterThanOrEqual(look.legible(yellow).whiteContrast, look.typeColour.minContrast)
        let navy = BriturnRGB(red: 0, green: 0, blue: 0.5)
        assertSame(look.legible(navy), navy, "already legible")
    }

    func testBrokenGlowGivesNoLook() throws {
        XCTAssertNil(MacGlowLook.parse(from: Data()))
        let plist = appRoot.appendingPathComponent("\(MacTheme.resourceName).\(MacTheme.resourceExtension)")
        XCTAssertNil(MacGlowLook.parse(from: try PropertyListSerialization.data(
            fromPropertyList: try plistDict(plist).filter { $0.key != "Glow" }, format: .xml, options: 0)))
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
