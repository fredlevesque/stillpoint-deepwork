import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
guard let context = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: bitmapInfo.rawValue
) else { fatalError("Could not create app icon canvas") }

let iconBounds = CGRect(x: 0, y: 0, width: size, height: size)
let roundedIcon = CGPath(roundedRect: iconBounds, cornerWidth: 224, cornerHeight: 224, transform: nil)
context.addPath(roundedIcon)
context.clip()

let background = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(srgbRed: 0.105, green: 0.145, blue: 0.275, alpha: 1),
        CGColor(srgbRed: 0.031, green: 0.047, blue: 0.112, alpha: 1),
        CGColor(srgbRed: 0.016, green: 0.024, blue: 0.063, alpha: 1)
    ] as CFArray,
    locations: [0, 0.52, 1]
)!
context.drawLinearGradient(
    background,
    start: CGPoint(x: 90, y: 990),
    end: CGPoint(x: 900, y: 60),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

let center = CGPoint(x: 512, y: 512)
let ambientGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(srgbRed: 0.36, green: 0.48, blue: 0.82, alpha: 0.30),
        CGColor(srgbRed: 0.20, green: 0.30, blue: 0.62, alpha: 0.12),
        CGColor(srgbRed: 0.12, green: 0.20, blue: 0.48, alpha: 0)
    ] as CFArray,
    locations: [0, 0.48, 1]
)!
context.drawRadialGradient(
    ambientGlow,
    startCenter: center,
    startRadius: 0,
    endCenter: center,
    endRadius: 510,
    options: [.drawsAfterEndLocation]
)

func drawRipple(radius: CGFloat, width: CGFloat, alpha: CGFloat, shadow: CGFloat = 0) {
    context.saveGState()
    context.setStrokeColor(CGColor(srgbRed: 0.76, green: 0.83, blue: 1, alpha: alpha))
    context.setLineWidth(width)
    if shadow > 0 {
        context.setShadow(
            offset: .zero,
            blur: shadow,
            color: CGColor(srgbRed: 0.38, green: 0.52, blue: 0.95, alpha: alpha * 0.42)
        )
    }
    context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    context.restoreGState()
}

drawRipple(radius: 278, width: 3, alpha: 0.16)
drawRipple(radius: 205, width: 5, alpha: 0.25, shadow: 13)
drawRipple(radius: 126, width: 8, alpha: 0.45, shadow: 19)

let coreGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(srgbRed: 0.94, green: 0.97, blue: 1, alpha: 0.98),
        CGColor(srgbRed: 0.68, green: 0.78, blue: 1, alpha: 0.94),
        CGColor(srgbRed: 0.42, green: 0.56, blue: 0.94, alpha: 0)
    ] as CFArray,
    locations: [0, 0.48, 1]
)!
context.drawRadialGradient(
    coreGlow,
    startCenter: center,
    startRadius: 4,
    endCenter: center,
    endRadius: 83,
    options: [.drawsAfterEndLocation]
)
context.setFillColor(CGColor(srgbRed: 0.91, green: 0.95, blue: 1, alpha: 1))
context.fillEllipse(in: CGRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36))

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputType = outputURL.pathExtension == "icns" ? UTType.icns.identifier : UTType.png.identifier
guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, outputType as CFString, 1, nil) else {
    fatalError("Could not write app icon")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Could not finalize app icon") }
