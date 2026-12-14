import AppKit
import ImageIO

enum WallpaperSourceKind: Equatable {
    case customImage
    case bundledSystemStill
    case downloadedSystemStill
}

/// Resolve identity and placement together. An unverified selection uses the
/// native background instead of reconstructing a possibly different desktop.
@MainActor
enum WallpaperPlacement {
    struct Selection: Equatable {
        let mode: String
        let kind: WallpaperSourceKind
        let layout: WallpaperLayout
        var isSystemImage: Bool { kind != .customImage }
    }

    private static var cachedData: Data?
    private static var cached: [String: Any]?
    nonisolated static let systemDirectory = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
    nonisolated static let assetDirectory = URL.homeDirectory.appendingPathComponent("Library/Application Support/com.apple.mobileAssetDesktop")

    static func layout(for placement: String, kind: WallpaperSourceKind) -> WallpaperLayout? {
        switch placement {
        case "FillScreen", "Crop": return .fill
        case "FitToScreen": return .fit
        // The system still provider's default framing fills the display;
        // custom images can explicitly use the same token for proportional fit.
        case "SizeToFit": return kind == .customImage ? .fit : .fill
        case "StretchToFillScreen": return .stretch
        case "Center", "Centered": return .center
        default: return nil
        }
    }

    static func current(for screen: NSScreen, image: URL) -> Selection? {
        let store = URL.homeDirectory.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: store),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        // Compare contents rather than modification dates: rapid selections can
        // replace the store without a distinct timestamp or expose a partial write.
        if data != cachedData {
            cachedData = data
            cached = decode(data)
        }
        guard let cached else { return nil }
        return selection(in: cached, display: CFUUIDCreateString(nil, uuid) as String, image: image)
    }

    private static func decode(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func record(_ value: Any?) -> [String: Any]? {
        if let data = value as? Data { return decode(data) }
        return value as? [String: Any]
    }

    static func placement(in root: [String: Any], display: String, image: URL,
                          assetDirectory: URL = assetDirectory,
                          systemDirectory: URL = systemDirectory) -> String? {
        selection(in: root, display: display, image: image,
                  assetDirectory: assetDirectory, systemDirectory: systemDirectory)?.mode
    }

    static func selection(in root: [String: Any], display: String, image: URL,
                          assetDirectory: URL = assetDirectory,
                          systemDirectory: URL = systemDirectory) -> Selection? {
        var matches = [Selection]()
        var ambiguous = false
        func inspect(_ value: [String: Any]) {
            if value["Desktop"] != nil {
                if let desktop = record(value["Desktop"]), let content = record(desktop["Content"]),
                   let choices = content["Choices"] as? [[String: Any]], choices.count == 1,
                   let choice = choices.first, choice["Provider"] as? String == "com.apple.wallpaper.choice.image",
                   let config = record(choice["Configuration"]),
                   let path = record(config["url"])?["relative"] as? String,
                   let selected = URL(string: path),
                   let kind = sourceKind(selected: selected, image: image, configuration: config,
                                         assetDirectory: assetDirectory, systemDirectory: systemDirectory),
                   let options = record(content["EncodedOptionValues"]), let values = record(options["values"]),
                   let placement = record(values["placement"]), let picker = record(placement["picker"]),
                   let selection = record(picker["_0"]), let mode = selection["id"] as? String,
                   let layout = layout(for: mode, kind: kind) {
                    matches.append(Selection(mode: mode, kind: kind, layout: layout))
                } else {
                    // A mismatched observed URL can be a wallpaper switch in
                    // progress. Never borrow matching metadata from another Space.
                    ambiguous = true
                }
            }
            for (key, child) in value {
                guard key != "Desktop", key != "SystemDefault", let child = record(child) else { continue }
                if key == "Displays" {
                    if let selection = record(child[display]) { inspect(selection) }
                } else { inspect(child) }
            }
        }
        inspect(root)
        guard !ambiguous, let first = matches.first,
              matches.allSatisfy({ $0.kind == first.kind && $0.layout == first.layout }) else { return nil }
        return first
    }

    /// Source identity, not a filename extension, determines the framing policy.
    private static func sourceKind(selected: URL, image: URL, configuration: [String: Any],
                                   assetDirectory: URL, systemDirectory: URL) -> WallpaperSourceKind? {
        guard selected.isFileURL, image.isFileURL else { return nil }
        let selectedFile = canonical(selected), observedFile = canonical(image)
        let type = configuration["type"] as? String
        if type == "systemDesktopPicture" {
            guard contains(selectedFile, in: systemDirectory) else { return nil }
            if selectedFile == observedFile {
                guard dimensions(of: image) != nil else { return nil }
                return .bundledSystemStill
            }
            if referencesImage(selected, image: image, assetDirectory: assetDirectory) {
                return .downloadedSystemStill
            }
            return nil
        }
        guard type == nil || type == "image", selectedFile == observedFile,
              !contains(selectedFile, in: systemDirectory) else { return nil }
        return .customImage
    }

    private static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func contains(_ image: URL, in directory: URL) -> Bool {
        let root = canonical(directory).pathComponents
        let file = canonical(image).pathComponents
        return file.count > root.count && file.starts(with: root)
    }

    private static func dimensions(of image: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil), CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
                as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { return nil }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    /// Match descriptor-backed stills by asset identity, cache directory, and
    /// dimensions. Unknown, dynamic, and solar providers keep the native material.
    static func referencesImage(_ selected: URL, image: URL, assetDirectory: URL) -> Bool {
        guard selected.isFileURL, image.isFileURL else { return false }
        if canonical(selected) == canonical(image) { return true }
        guard let data = try? Data(contentsOf: selected), let asset = decode(data),
              asset["isDynamic"] as? Bool == false, asset["isSolar"] as? Bool == false,
              let id = asset["mobileAssetID"] as? String, !id.isEmpty,
              (id as NSString).lastPathComponent == id,
              canonical(image).deletingLastPathComponent() == canonical(assetDirectory),
              image.deletingPathExtension().lastPathComponent == id,
              let width = asset["width"] as? NSNumber, let height = asset["height"] as? NSNumber,
              let size = dimensions(of: image) else { return false }
        return width.doubleValue == size.width && height.doubleValue == size.height
    }
}
