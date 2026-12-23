// Which wallpaper the Mac window shows: the Day and Night gradients (the default), the user's own photo,
// or one of Apple's wallpapers when this build carries them. The iPhone and iPad have the same store.
// The choice is this Mac's own. Day or night comes from the clock (`DayPhaseClock`), never from the
// window's colour scheme, which is always dark.
import Combine
import MyHomeCore
import SwiftUI

@MainActor
final class WallpaperStore: ObservableObject {
    static let shared = WallpaperStore()

    @Published private(set) var choice: MacWallpaperChoice = .dayNight
    /// The picture behind the window now, decoded; nil while the gradients are chosen.
    @Published private(set) var picture: CGImage?
    /// Whether a photo of the user's is stored, and a number that changes with it (the card re-reads it).
    @Published private(set) var hasPhoto = false
    @Published private(set) var photoVersion = 0
    /// Apple's wallpapers in this build; empty when it was built without them.
    let appleWallpapers: [MacAppleWallpaper]

    private let names = MacTheme.look?.wallpaper
    private let defaults = UserDefaults.standard
    private var phase: DayPhase?
    /// Counts the pictures asked for, so a slow read never replaces a later choice.
    private var request = 0
    private var clock: AnyCancellable?

    private init() {
        appleWallpapers = MacAppleWallpaper.list(from: names.flatMap { Self.appleFile($0.appleManifest) }
            .flatMap { try? Data(contentsOf: $0) })
        guard let names else { return }
        hasPhoto = photoFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        choice = (MacWallpaperChoice(stored: defaults.string(forKey: names.choiceDefaultsKey), names: names) ?? .dayNight)
            .available(hasPhoto: hasPhoto, apple: appleWallpapers)
        phase = DayPhaseClock.shared.phase
        // Read now, so the window never opens on the gradients first.
        picture = file(for: choice).flatMap { MacWallpaperPicture.read($0, maxPixels: names.photoMaxPixels) }
        clock = DayPhaseClock.shared.$phase.dropFirst().sink { [weak self] phase in
            guard let self, phase != self.phase else { return }
            self.phase = phase
            self.load()
        }
    }

    func choose(_ choice: MacWallpaperChoice) {
        guard let names, choice.available(hasPhoto: hasPhoto, apple: appleWallpapers) == choice else { return }
        self.choice = choice
        defaults.set(choice.stored(names: names), forKey: names.choiceDefaultsKey)
        load()
    }

    /// Keeps a picture (any format the system reads), made no larger than the limit, as the wallpaper
    /// photo and chooses it. False when it cannot be read, is not a picture, or cannot be stored.
    func setPhoto(_ read: @escaping @Sendable () -> Data?) async -> Bool {
        guard let names, let target = photoFile else { return false }
        let stored = await Task.detached(priority: .userInitiated) {
            guard let data = read(),
                  let jpeg = MacWallpaperPicture.jpeg(data, maxPixels: names.photoMaxPixels, quality: names.photoJPEGQuality)
            else { return false }
            return (try? jpeg.write(to: target, options: .atomic)) != nil
        }.value
        guard stored else { return false }
        hasPhoto = true
        photoVersion += 1
        choose(.photo)
        return true
    }

    /// The user's stored photo; nil without a data folder.
    var photoFile: URL? {
        names.flatMap { AppDataDirectory.current?.appendingPathComponent($0.photoFileName) }
    }

    /// A file in the bundled folder of Apple's wallpapers.
    static func appleFile(_ name: String) -> URL? {
        MacTheme.look.flatMap {
            Bundle.main.resourceURL?.appendingPathComponent($0.wallpaper.appleFolder).appendingPathComponent(name)
        }
    }

    private func file(for choice: MacWallpaperChoice) -> URL? {
        switch choice {
        case .dayNight: return nil
        case .photo: return photoFile
        case .apple(let id):
            return appleWallpapers.first { $0.id == id }.flatMap { Self.appleFile($0.file(for: phase ?? .day)) }
        }
    }

    /// Reads the chosen picture away from the main thread; the one on screen stays until it is ready.
    private func load() {
        request += 1
        let mine = request
        guard let names, let file = file(for: choice) else { picture = nil; return }
        Task {
            let image = await Task.detached(priority: .userInitiated) {
                MacWallpaperPicture.read(file, maxPixels: names.photoMaxPixels)
            }.value
            if mine == request { picture = image }
        }
    }
}
