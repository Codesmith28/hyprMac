// Draws the hyprMac app icon (same shapes as assets/logo.svg) into an .iconset folder.
//
//   swift scripts/make_icon.swift build/AppIcon.iconset
//   iconutil -c icns build/AppIcon.iconset -o macos/Resources/AppIcon.icns
//
// `make icon` does both. The .icns is committed, so builds never need this.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func fill(_ c: CGContext, _ r: CGRect, _ radius: CGFloat, top: UInt32, bottom: UInt32) {
    c.saveGState()
    c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
    c.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
    c.restoreGState()
}

func draw(pixels px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // 1024-unit canvas, y pointing down like the SVG.
    c.translateBy(x: 0, y: CGFloat(px))
    c.scaleBy(x: CGFloat(px) / 1024, y: -CGFloat(px) / 1024)
    fill(c, CGRect(x: 100, y: 100, width: 824, height: 824), 185, top: 0x2b3245, bottom: 0x171a23)
    fill(c, CGRect(x: 250, y: 250, width: 244, height: 524), 40, top: 0x5eead4, bottom: 0x2bb5c9)
    fill(c, CGRect(x: 530, y: 250, width: 244, height: 244), 40, top: 0x454e66, bottom: 0x454e66)
    fill(c, CGRect(x: 530, y: 530, width: 244, height: 244), 40, top: 0x454e66, bottom: 0x454e66)
    return c.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make_icon.swift OUT.iconset\n".utf8))
    exit(2)
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, draw(pixels: base * scale), nil)
        guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(name)") }
    }
}
