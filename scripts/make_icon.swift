// Draws the layer of the Voilà app icon: a checkmark, in white on transparent. It goes into assets/logo/AppIcon.icon, an Icon Composer icon
// whose dark blue background and glass are applied by macOS, which also derives the Dark, Clear
// and Tinted styles from the same layers.
// Usage: swift make_icon.swift <folder for check.png>
import AppKit

let size = 1024
let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let center = CGPoint(x: 512, y: 512)

func layer(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    draw(ctx)
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
}

// The checkmark alone, white fading to a light blue at the end of its long stroke.
layer("check.png") { ctx in
    ctx.setLineWidth(104)
    ctx.move(to: CGPoint(x: center.x - 214, y: center.y - 6))
    ctx.addLine(to: CGPoint(x: center.x - 70, y: center.y - 160))
    ctx.addLine(to: CGPoint(x: center.x + 222, y: center.y + 168))
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let colors = [NSColor.white.cgColor, NSColor(srgbRed: 0.66, green: 0.84, blue: 1, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0.45, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 250, y: 420), end: CGPoint(x: 780, y: 740), options: [])
}
