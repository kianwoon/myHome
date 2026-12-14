import SwiftUI
import UIKit
import ImageIO

/// Which wallpaper the app draws behind every screen: the day and night gradients (the default) or
/// the user's own photo. The choice is kept in UserDefaults under the plist's key; the photo is
/// stored, already resized and compressed to the plist's limits, as one file in Application Support.
@MainActor
final class WallpaperStore: ObservableObject {
    static let shared = WallpaperStore()

    enum Choice: String { case dayNight, photo }

    @Published private(set) var choice: Choice
    @Published private(set) var photo: UIImage?

    private let defaults: UserDefaults
    private var m: GlowTheme.Metrics.Wallpaper { GlowTheme.metrics.wallpaper }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let metrics = GlowTheme.metrics.wallpaper
        let stored = defaults.string(forKey: metrics.choiceDefaultsKey).flatMap(Choice.init(rawValue:))
        let image = Self.fileURL(metrics.photoFileName).flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
        photo = image
        // A stored photo choice with no photo file behind it falls back to the default.
        choice = stored == .photo && image != nil ? .photo : .dayNight
    }

    /// The photo to draw, nil while the gradients are chosen.
    var activePhoto: UIImage? { choice == .photo ? photo : nil }

    func choose(_ choice: Choice) {
        guard choice == .dayNight || photo != nil else { return }
        self.choice = choice
        defaults.set(choice.rawValue, forKey: m.choiceDefaultsKey)
    }

    /// Stores `data` (any image format the system reads) as the wallpaper photo and chooses it.
    /// Returns false when the data is not an image or the file cannot be written.
    @discardableResult
    func setPhoto(from data: Data) -> Bool {
        let limits = m
        guard let jpeg = Self.resizedJPEG(data, maxPixels: limits.photoMaxPixels, quality: limits.photoJPEGQuality),
              let url = Self.fileURL(limits.photoFileName, create: true),
              (try? jpeg.write(to: url, options: .atomic)) != nil,
              let image = UIImage(data: jpeg) else { return false }
        photo = image
        choose(.photo)
        return true
    }

    /// The image scaled so its longer side is at most `maxPixels`, orientation applied, as JPEG.
    nonisolated static func resizedJPEG(_ data: Data, maxPixels: Int, quality: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: quality)
    }

    private static func fileURL(_ name: String, create: Bool = false) -> URL? {
        let directory = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: create)
        return directory?.appendingPathComponent(name)
    }
}
