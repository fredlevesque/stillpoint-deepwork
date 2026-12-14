import AppKit

/// One normalized placement shared by source resolution and rasterization.
enum WallpaperLayout: Equatable {
    case fill, fit, stretch, center

    func imageRect(_ image: CGSize, in canvas: CGSize) -> CGRect {
        let size: CGSize
        switch self {
        case .stretch:
            size = canvas
        case .center:
            size = image
        case .fill, .fit:
            let horizontal = canvas.width / image.width
            let vertical = canvas.height / image.height
            let scale = self == .fill ? max(horizontal, vertical) : min(horizontal, vertical)
            size = CGSize(width: image.width * scale, height: image.height * scale)
        }
        return CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

/// Registration of a window rectangle with a single display's wallpaper.
struct WallpaperViewport: Equatable {
    let size: CGSize
    let origin: CGPoint
    let displaySize: CGSize
    let scale: CGFloat

    init?(rect: CGRect, display: CGRect, scale: CGFloat) {
        guard [rect.minX, rect.minY, rect.width, rect.height,
               display.minX, display.minY, display.width, display.height, scale].allSatisfy({ $0.isFinite }),
              rect.width > 0, rect.height > 0, display.width > 0, display.height > 0, scale > 0,
              display.insetBy(dx: -1, dy: -1).contains(rect) else { return nil }
        size = rect.size
        origin = CGPoint(x: rect.minX - display.minX, y: display.maxY - rect.maxY)
        displaySize = display.size
        self.scale = scale
    }
}
