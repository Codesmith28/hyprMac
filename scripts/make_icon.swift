// Draws the hyprMac app icon (the glyph of assets/logo.svg on a grey squircle) into an .iconset folder.
//
//   swift scripts/make_icon.swift build/AppIcon.iconset
//   iconutil -c icns build/AppIcon.iconset -o macos/Resources/AppIcon.icns
//
// `make icon` does both. The .icns is committed, so builds never need this.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func draw(pixels px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)  // 1024-unit canvas
    // Flat grey squircle on the standard 824/1024 icon grid.
    c.setFillColor(CGColor(srgbRed: 0x8E / 255, green: 0x9A / 255, blue: 0x93 / 255, alpha: 1))
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    c.fillPath()
    // White 2x2 glyph, centred: outer size g, stroke 8%, corner radius 22%, as in assets/logo.svg.
    let g: CGFloat = 460, w = g * 0.08, o = (1024 - g) / 2
    c.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    c.setLineWidth(w)
    c.setLineCap(.round)
    let r = CGRect(x: o + w / 2, y: o + w / 2, width: g - w, height: g - w)
    c.addPath(CGPath(roundedRect: r, cornerWidth: g * 0.22 - w / 2, cornerHeight: g * 0.22 - w / 2, transform: nil))
    c.move(to: CGPoint(x: r.midX, y: r.minY)); c.addLine(to: CGPoint(x: r.midX, y: r.maxY))
    c.move(to: CGPoint(x: r.minX, y: r.midY)); c.addLine(to: CGPoint(x: r.maxX, y: r.midY))
    c.strokePath()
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
