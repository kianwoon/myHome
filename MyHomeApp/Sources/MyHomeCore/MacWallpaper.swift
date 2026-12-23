// baseline-guard:allow new source file, no prior baseline
// The Mac's wallpaper choice as data: which one is chosen, Apple's wallpapers in this build, and
// reading a picture no larger than needed. The same choices and stored words as the iPhone and iPad
// (`WallpaperStore` there); every name and limit is in MacTheme.plist `Glow.wallpaper`. No SwiftUI here,
// so the tests can reach it.
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One of Apple's own wallpapers, as scripts/make-apple-wallpapers.swift lists it in the bundled
/// folder's manifest: file names in that folder, `dark` set when it has its own night picture.
public struct MacAppleWallpaper: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let light: String
    public let dark: String?
    public let lightThumb: String
    public let darkThumb: String?

    /// The picture for a phase: a wallpaper without a night picture shows its one picture in both.
    public func file(for phase: DayPhase) -> String { phase == .night ? dark ?? light : light }

    /// The wallpapers a manifest lists; empty when there is none (a build made without them).
    public static func list(from manifest: Data?) -> [MacAppleWallpaper] {
        manifest.flatMap { try? JSONDecoder().decode([MacAppleWallpaper].self, from: $0) } ?? []
    }
}

public enum MacWallpaperChoice: Equatable, Sendable {
    case dayNight, photo
    case apple(id: String)

    /// The choice kept under `choiceDefaultsKey`; nil when nothing readable is stored.
    public init?(stored: String?, names: MacGlowLook.Wallpaper) {
        guard let stored else { return nil }
        if stored == names.dayNightChoice {
            self = .dayNight
        } else if stored == names.photoChoice {
            self = .photo
        } else if stored.hasPrefix(names.appleChoicePrefix) {
            self = .apple(id: String(stored.dropFirst(names.appleChoicePrefix.count)))
        } else {
            return nil
        }
    }

    public func stored(names: MacGlowLook.Wallpaper) -> String {
        switch self {
        case .dayNight: return names.dayNightChoice
        case .photo: return names.photoChoice
        case .apple(let id): return names.appleChoicePrefix + id
        }
    }

    /// What can be shown now: a choice whose picture is gone falls back to the gradients. The stored
    /// choice is left alone, so a later build that carries the picture shows it again.
    public func available(hasPhoto: Bool, apple: [MacAppleWallpaper]) -> MacWallpaperChoice {
        switch self {
        case .dayNight: return .dayNight
        case .photo: return hasPhoto ? self : .dayNight
        case .apple(let id): return apple.contains { $0.id == id } ? self : .dayNight
        }
    }
}

public enum MacWallpaperPicture {
    /// The picture in `source`, upright and with its longer side at most `maxPixels`, decoded now so
    /// drawing it never waits; nil when it is not a picture.
    public static func read(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    public static func read(_ file: URL, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { read($0, maxPixels: maxPixels) }
    }

    /// `data` (any picture format the system reads) as a JPEG within the size limit; nil when it is
    /// not a picture.
    public static func jpeg(_ data: Data, maxPixels: Int, quality: Double) -> Data? {
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = read(source, maxPixels: maxPixels),
              let out = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(out) ? result as Data : nil
    }
}
