#!/usr/bin/env swift
// Copies the still wallpapers Apple ships on this Mac and in Xcode's newest iOS runtime into the
// gitignored folders the apps bundle (`outputs` in Config/apple-wallpapers.json): one for the iPhone and
// iPad, and one with larger pictures for the Mac.
//
//   MyHomeApp/scripts/make-apple-wallpapers.swift
//
// The pictures are Apple's artwork: they are for the builds on your own devices and must never be
// committed or handed out. iOS gives apps no way to read them on the device, so they are bundled at
// build time; without the folder the app simply does not offer them.
//
// A picture with a light and a dark version (two files, or two frames of one file) becomes one
// wallpaper that follows the app's day and night. Live and layered wallpapers are not pictures, so
// they cannot be copied.
import Foundation
import ImageIO

struct Config: Decodable {
    let macFolders: [String]
    let runtimePlatform: String
    let runtimeFolders: [String]
    let `extension`: String
    /// Thumbnails, and the layers inside live wallpapers (`.ca` packages).
    let excludedPathParts: [String]
    let lightSuffix: String
    let darkSuffix: String
    let minimumPixels: Int
    let thumbnailPixels: Int
    let outputs: [Output]

    /// One app's set. Its size and quality are that app's own limits for a stored photo, so both kinds
    /// of picture cost the same: the dictionary at the key path `limits` in the plist `theme`.
    struct Output: Decodable {
        let folder: String
        let theme: String
        let limits: [String]
    }
}

/// One wallpaper in the app's manifest; `dark` is nil for a picture with one version.
struct Entry: Encodable {
    let id: String
    let name: String
    let light: String
    let dark: String?
    let lightThumb: String
    let darkThumb: String?
}

struct Frame { let file: URL; let index: Int }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let app = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default

guard let configData = try? Data(contentsOf: app.appendingPathComponent("Config/apple-wallpapers.json")),
      let config = try? JSONDecoder().decode(Config.self, from: configData) else { fail("cannot read Config/apple-wallpapers.json") }

func limits(of output: Config.Output) -> (maxPixels: Int, quality: Double) {
    guard let data = try? Data(contentsOf: app.appendingPathComponent(output.theme)),
          let theme = try? PropertyListSerialization.propertyList(from: data, format: nil),
          let limits = output.limits.reduce(theme as Any?, { ($0 as? [String: Any])?[$1] }) as? [String: Any],
          let maxPixels = limits["photoMaxPixels"] as? Int,
          let quality = limits["photoJPEGQuality"] as? Double else { fail("cannot read the photo limits in \(output.theme)") }
    return (maxPixels, quality)
}

/// The root folder of the newest installed simulator runtime of the configured platform.
func newestRuntimeRoot() -> URL? {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["simctl", "list", "runtimes", "-j"]
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let list = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let runtimes = (list?["runtimes"] as? [[String: Any]] ?? []).filter { ($0["platform"] as? String) == config.runtimePlatform }
    let newest = runtimes.max {
        ($0["version"] as? String ?? "").compare($1["version"] as? String ?? "", options: .numeric) == .orderedAscending
    }
    return (newest?["runtimeRoot"] as? String).map { URL(fileURLWithPath: $0) }
}

func pictures(in folder: URL) -> [URL] {
    let files = (fm.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
    return files.filter { file in
        file.pathExtension.lowercased() == config.extension && !config.excludedPathParts.contains { file.path.contains($0) }
    }.sorted { $0.path < $1.path }
}

/// The light and dark frame of a two-version file, from the appearance map the file carries.
func appearanceFrames(_ source: CGImageSource) -> (light: Int, dark: Int)? {
    guard CGImageSourceGetCount(source) > 1,
          let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
          let text = CGImageMetadataCopyStringValueWithPath(metadata, nil, "apple_desktop:apr" as CFString) as String?,
          let data = Data(base64Encoded: text),
          let map = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let light = map["l"] as? Int, let dark = map["d"] as? Int else { return nil }
    return (light, dark)
}

/// "1901.Mini_SpaceGray-744w-1133h@2x~ipad" → "Mini Space Gray".
func readableName(_ stem: String) -> String {
    stem.replacingOccurrences(of: #"^\d+\."#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"-\d+w-\d+h.*$"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: "_", with: " ")
        .replacingOccurrences(of: #"(?<=[a-z]{2})(?=[A-Z])"#, with: " ", options: .regularExpression)
}

func write(_ frame: Frame, to url: URL, pixels: Int, quality: Double) {
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: pixels]
    guard let source = CGImageSourceCreateWithURL(frame.file as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, frame.index, options as CFDictionary),
          let out = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { fail("cannot read \(frame.file.path)") }
    CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(out) else { fail("cannot write \(url.path)") }
}

var folders = config.macFolders.map { URL(fileURLWithPath: $0) }
if let root = newestRuntimeRoot() {
    folders += config.runtimeFolders.map { root.appendingPathComponent($0) }
} else {
    print("no \(config.runtimePlatform) runtime installed: only the Mac's pictures are used")
}

var found: [String: (light: Frame?, dark: Frame?)] = [:]
var order: [String] = []
for file in folders.flatMap(pictures) {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
          min(width, height) >= config.minimumPixels else { continue }
    var stem = file.deletingPathExtension().lastPathComponent
    let isLight = stem.contains(config.lightSuffix), isDark = stem.contains(config.darkSuffix)
    stem = stem.replacingOccurrences(of: isDark ? config.darkSuffix : config.lightSuffix, with: "")
    let name = readableName(stem)
    if found[name] == nil { order.append(name); found[name] = (nil, nil) }
    if let frames = appearanceFrames(source) {
        found[name] = (Frame(file: file, index: frames.light), Frame(file: file, index: frames.dark))
    } else if isDark && !isLight {
        found[name]?.dark = Frame(file: file, index: 0)
    } else {
        found[name]?.light = Frame(file: file, index: 0)
    }
}
if order.isEmpty { fail("no wallpapers found; the existing folders are left as they are") }

for set in config.outputs {
    let (maxPixels, quality) = limits(of: set)
    // Built beside the old folder and swapped in at the end, so a failed run never leaves half a set.
    let output = app.appendingPathComponent(set.folder)
    let staging = output.appendingPathExtension("new")
    try? fm.removeItem(at: staging)
    do { try fm.createDirectory(at: staging, withIntermediateDirectories: true) } catch { fail("\(error)") }

    var entries: [Entry] = []
    for name in order.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
        guard let pair = found[name], let light = pair.light ?? pair.dark else { continue }
        let id = name.lowercased().replacingOccurrences(of: " ", with: "-")
        func save(_ frame: Frame, _ version: String) -> (full: String, thumb: String) {
            let full = "\(id)-\(version).jpg", thumb = "\(id)-\(version)-thumb.jpg"
            write(frame, to: staging.appendingPathComponent(full), pixels: maxPixels, quality: quality)
            write(frame, to: staging.appendingPathComponent(thumb), pixels: config.thumbnailPixels, quality: quality)
            return (full, thumb)
        }
        let day = save(light, "light")
        let night = pair.light == nil ? nil : pair.dark.map { save($0, "dark") }
        entries.append(Entry(id: id, name: name, light: day.full, dark: night?.full, lightThumb: day.thumb, darkThumb: night?.thumb))
    }

    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: staging.appendingPathComponent("manifest.json"))
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: staging, to: output)
    } catch { fail("\(error)") }
    print("\(entries.count) wallpapers (\(entries.filter { $0.dark != nil }.count) with day and night) in \(output.path)")
}
