import SwiftUI
import UIKit
import ImageIO

/// One of Apple's own wallpapers, as scripts/make-apple-wallpapers.swift lists it in the bundled
/// folder's manifest: file names in that folder, `dark` set when it has its own night picture.
struct AppleWallpaper: Decodable, Identifiable {
    let id: String
    let name: String
    let light: String
    let dark: String?
    let lightThumb: String
    let darkThumb: String?
}

/// Which wallpaper the app draws behind every screen: the day and night gradients (the default), the
/// user's own photo, or one of Apple's wallpapers when this build carries them. The choice is kept in
/// UserDefaults under the plist's key; the photo is stored, already resized and compressed to the
/// plist's limits, as one file in Application Support.
@MainActor
final class WallpaperStore: ObservableObject {
    static let shared = WallpaperStore()

    enum Choice: Equatable {
        case dayNight, photo
        case apple(id: String)
    }

    @Published private(set) var choice: Choice
    @Published private(set) var photo: UIImage?
    /// Apple's wallpapers in this build; empty when it was built without them.
    let appleWallpapers: [AppleWallpaper]
    /// The chosen Apple wallpaper's pictures, kept in memory so drawing never reads a file.
    private var appleImages: (light: UIImage, dark: UIImage?)?

    private let defaults: UserDefaults
    private var m: GlowTheme.Metrics.Wallpaper { GlowTheme.metrics.wallpaper }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let metrics = GlowTheme.metrics.wallpaper
        let image = Self.fileURL(metrics.photoFileName).flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
        photo = image
        appleWallpapers = Self.appleFile(metrics.appleManifest).flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([AppleWallpaper].self, from: $0) } ?? []
        // A stored choice whose picture is gone falls back to the default. It stays stored, so a later
        // build that carries the picture shows it again.
        choice = .dayNight
        switch defaults.string(forKey: metrics.choiceDefaultsKey).flatMap(Self.choice(stored:)) {
        case .photo where image != nil: choice = .photo
        case .apple(let id): if loadApple(id) { choice = .apple(id: id) }
        default: break
        }
    }

    /// The picture to draw in `scheme`, nil while the gradients are chosen.
    func activePhoto(_ scheme: ColorScheme) -> UIImage? {
        switch choice {
        case .dayNight: return nil
        case .photo: return photo
        case .apple: return scheme == .dark ? appleImages?.dark ?? appleImages?.light : appleImages?.light
        }
    }

    func choose(_ choice: Choice) {
        let stored: String
        switch choice {
        case .dayNight:
            stored = m.dayNightChoice
        case .photo:
            guard photo != nil else { return }
            stored = m.photoChoice
        case .apple(let id):
            guard loadApple(id) else { return }
            stored = m.appleChoicePrefix + id
        }
        self.choice = choice
        defaults.set(stored, forKey: m.choiceDefaultsKey)
    }

    /// A picture from the bundled folder of Apple's wallpapers.
    func applePicture(_ file: String) -> UIImage? {
        Self.appleFile(file).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    private func loadApple(_ id: String) -> Bool {
        guard let wallpaper = appleWallpapers.first(where: { $0.id == id }),
              let light = applePicture(wallpaper.light) else { return false }
        appleImages = (light, wallpaper.dark.flatMap(applePicture))
        return true
    }

    private static func choice(stored: String) -> Choice? {
        let m = GlowTheme.metrics.wallpaper
        if stored == m.photoChoice { return .photo }
        if stored.hasPrefix(m.appleChoicePrefix) { return .apple(id: String(stored.dropFirst(m.appleChoicePrefix.count))) }
        return nil
    }

    private static func appleFile(_ name: String) -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent(GlowTheme.metrics.wallpaper.appleFolder).appendingPathComponent(name)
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
