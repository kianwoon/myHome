// The Mac's wallpaper choice: stored as on the iPhone and iPad, and safe when its picture is gone.
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MyHomeCore

final class MacWallpaperTests: XCTestCase {
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func names() throws -> MacGlowLook.Wallpaper {
        let url = appRoot.appendingPathComponent("\(MacTheme.resourceName).\(MacTheme.resourceExtension)")
        return try XCTUnwrap(MacGlowLook.parse(from: Data(contentsOf: url))).wallpaper
    }

    private let sonoma = MacAppleWallpaper(id: "sonoma", name: "Sonoma", light: "l.jpg", dark: "d.jpg", lightThumb: "lt.jpg", darkThumb: "dt.jpg")
    private let blue = MacAppleWallpaper(id: "blue", name: "Blue", light: "b.jpg", dark: nil, lightThumb: "bt.jpg", darkThumb: nil)

    func testStoredWordsMatchTheIOSTheme() throws {
        let mac = try names()
        let theme = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: appRoot.appendingPathComponent("Sources/MyHomeMobile/GlowTheme.plist")), format: nil) as? [String: Any])
        let ios = try XCTUnwrap(theme["wallpaper"] as? [String: Any])
        XCTAssertEqual(mac.choiceDefaultsKey, ios["choiceDefaultsKey"] as? String)
        XCTAssertEqual(mac.dayNightChoice, ios["dayNightChoice"] as? String)
        XCTAssertEqual(mac.photoChoice, ios["photoChoice"] as? String)
        XCTAssertEqual(mac.appleChoicePrefix, ios["appleChoicePrefix"] as? String)
        XCTAssertEqual(mac.appleManifest, ios["appleManifest"] as? String)
        XCTAssertEqual(mac.photoNightScrimOpacity, ios["photoNightScrimOpacity"] as? Double)
    }

    func testChoiceSurvivesStoring() throws {
        let names = try names()
        for choice in [MacWallpaperChoice.dayNight, .photo, .apple(id: "sonoma")] {
            XCTAssertEqual(MacWallpaperChoice(stored: choice.stored(names: names), names: names), choice)
        }
        XCTAssertNil(MacWallpaperChoice(stored: nil, names: names))
        XCTAssertNil(MacWallpaperChoice(stored: "unknown", names: names))
    }

    func testAChoiceWhosePictureIsGoneFallsBack() {
        XCTAssertEqual(MacWallpaperChoice.photo.available(hasPhoto: false, apple: [sonoma]), .dayNight)
        XCTAssertEqual(MacWallpaperChoice.photo.available(hasPhoto: true, apple: []), .photo)
        XCTAssertEqual(MacWallpaperChoice.apple(id: "sonoma").available(hasPhoto: false, apple: []), .dayNight)
        XCTAssertEqual(MacWallpaperChoice.apple(id: "sonoma").available(hasPhoto: false, apple: [sonoma]), .apple(id: "sonoma"))
    }

    func testNightPictureOnlyWhereThereIsOne() {
        XCTAssertEqual(sonoma.file(for: .day), "l.jpg")
        XCTAssertEqual(sonoma.file(for: .night), "d.jpg")
        XCTAssertEqual(blue.file(for: .night), "b.jpg")
    }

    func testManifest() throws {
        XCTAssertEqual(MacAppleWallpaper.list(from: nil), [])
        let json = #"[{"id":"blue","name":"Blue","light":"b.jpg","lightThumb":"bt.jpg"}]"#
        XCTAssertEqual(MacAppleWallpaper.list(from: Data(json.utf8)), [blue])
    }

    func testAPhotoIsStoredWithinTheLimit() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let png = NSMutableData()
        let out = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(out))

        let jpeg = try XCTUnwrap(MacWallpaperPicture.jpeg(png as Data, maxPixels: 200, quality: 0.8))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let image = try XCTUnwrap(MacWallpaperPicture.read(source, maxPixels: 1000))
        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 50)
        XCTAssertNil(MacWallpaperPicture.jpeg(Data("not a picture".utf8), maxPixels: 200, quality: 0.8))
    }
}
