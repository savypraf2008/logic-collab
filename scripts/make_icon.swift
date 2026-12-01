// Renders the Logic Collab app icon (original artwork): Wi-Fi waves rising from
// an audio waveform on a black/dark-grey squircle, in gamer purple.
// Usage: swift scripts/make_icon.swift <out.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                          CGFloat(hex & 0xFF) / 255, a])!
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}

// MARK: Tile (Apple's macOS grid: 824 pt content inside 1024 canvas)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.45))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x101014)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x24222E), rgb(0x050507)], [0, 1]),
                       start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// purple glow behind the waves
ctx.drawRadialGradient(gradient([rgb(0x9B4DFF, 0.32), rgb(0x9B4DFF, 0)], [0, 1]),
                       startCenter: CGPoint(x: 512, y: 600), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 600), endRadius: 380, options: [])
// magenta glow under the waveform
ctx.drawRadialGradient(gradient([rgb(0xD946EF, 0.22), rgb(0xD946EF, 0)], [0, 1]),
                       startCenter: CGPoint(x: 512, y: 300), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 300), endRadius: 340, options: [])
ctx.restoreGState()

// inner hairline
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setStrokeColor(rgb(0x9B4DFF, 0.45)); ctx.setLineWidth(4); ctx.strokePath()

// MARK: Waveform (bars)
let heights: [CGFloat] = [0.18, 0.34, 0.55, 0.40, 0.78, 1.0, 0.70, 0.92, 0.60, 0.42, 0.66, 0.30, 0.16]
let barW: CGFloat = 30, gap: CGFloat = 18
let totalW = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
let baseY: CGFloat = 290, maxH: CGFloat = 220
var bars = CGMutablePath()
for (i, h) in heights.enumerated() {
    let x = 512 - totalW / 2 + CGFloat(i) * (barW + gap)
    let hh = max(barW, maxH * h)
    bars.addPath(CGPath(roundedRect: CGRect(x: x, y: baseY - hh / 2, width: barW, height: hh),
                        cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
}
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 28, color: rgb(0xB14DFF, 0.7))
ctx.addPath(bars); ctx.setFillColor(rgb(0xA855F7)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bars); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x7C3AED), rgb(0xA855F7), rgb(0xE879F9)], [0, 0.5, 1]),
                       start: CGPoint(x: 512 - totalW / 2, y: 0), end: CGPoint(x: 512 + totalW / 2, y: 0), options: [])
ctx.restoreGState()

// MARK: Wi-Fi waves rising from the waveform
let center = CGPoint(x: 512, y: 500)
let wifi = CGMutablePath()
for r in [112.0, 206.0, 300.0] as [CGFloat] {
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: r, startAngle: .pi * 0.25, endAngle: .pi * 0.75, clockwise: false)
    wifi.addPath(arc.copy(strokingWithWidth: 52, lineCap: .round, lineJoin: .round, miterLimit: 1))
}
wifi.addPath(CGPath(ellipseIn: CGRect(x: center.x - 38, y: center.y - 38, width: 76, height: 76), transform: nil))

ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 36, color: rgb(0x9B4DFF, 0.9))
ctx.addPath(wifi); ctx.setFillColor(rgb(0xC08BFF)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(wifi); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xD8B4FE), rgb(0x9B4DFF)], [0, 0.45, 1]),
                       start: CGPoint(x: 512, y: 820), end: CGPoint(x: 512, y: 460), options: [])
ctx.restoreGState()

// MARK: Write PNG
let img = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote \(out)")
