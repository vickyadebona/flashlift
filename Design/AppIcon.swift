// Keep the shapes and colors in step with App/Views/OpeningView.swift.
// Draws the app icon: swift Design/AppIcon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import CoreGraphics
import Foundation
import ImageIO

let size = 1024
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!  // App icons can't have transparency.
// Drawn on a 180-point square with y pointing down.
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: CGFloat(size) / 180, y: -CGFloat(size) / 180)

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

let head = CGPath(ellipseIn: CGRect(x: 58, y: 36, width: 64, height: 64), transform: nil)
let shoulders = CGMutablePath()
shoulders.move(to: CGPoint(x: 90, y: 111))
shoulders.addCurve(to: CGPoint(x: 148, y: 180), control1: CGPoint(x: 126, y: 111), control2: CGPoint(x: 146, y: 138))
shoulders.addLine(to: CGPoint(x: 32, y: 180))
shoulders.addCurve(to: CGPoint(x: 90, y: 111), control1: CGPoint(x: 34, y: 138), control2: CGPoint(x: 54, y: 111))

// The same portrait twice: in shadow on the left, lit on the right.
for (x, background, skin, clothes) in [(0.0, 0x2B1A1E, 0x553229, 0x4A2B2E), (90.0, 0xF2A65A, 0x9A5530, 0xFFF1DC)] {
    context.saveGState()
    context.clip(to: CGRect(x: x, y: 0, width: 90, height: 180))
    context.setFillColor(color(background))
    context.fill(CGRect(x: 0, y: 0, width: 180, height: 180))
    for (path, fill) in [(head, skin), (shoulders as CGPath, clothes)] {
        context.addPath(path)
        context.setFillColor(color(fill))
        context.fillPath()
    }
    context.restoreGState()
}

let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
let output = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(output, context.makeImage()!, nil)
guard CGImageDestinationFinalize(output) else { fatalError("Couldn't write the icon") }
