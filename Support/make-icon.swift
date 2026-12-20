// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

// Draws the BandSplit app icon: a gold "BS" monogram on black lacquer.
// Usage: swift Support/make-icon.swift <output-1024.png>
import AppKit
import CoreText

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// macOS icon grid: 824 pt body centred on a 1024 canvas, continuous corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 186
let bodyPath = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)

// Drop shadow under the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(color(0x0B0B0D)); ctx.fillPath()
ctx.restoreGState()

// Black lacquer with a warm sheen.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let lacquer = CGGradient(colorsSpace: space, colors: [color(0x242126), color(0x111013), color(0x050506)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(lacquer, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
let halo = CGGradient(colorsSpace: space, colors: [color(0xDBB566, 0.30), color(0xDBB566, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(halo, startCenter: CGPoint(x: 512, y: 520), startRadius: 0, endCenter: CGPoint(x: 512, y: 520), endRadius: 400, options: [])
let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.midY + 120), options: [])

// Fine concentric rings (the sound-wave motif from the app's logo mark).
for (r, a, w) in [(318.0, 0.30, 3.0), (352.0, 0.16, 2.0), (384.0, 0.08, 1.5)] as [(CGFloat, CGFloat, CGFloat)] {
    ctx.setStrokeColor(color(0xDBB566, a)); ctx.setLineWidth(w)
    ctx.strokeEllipse(in: CGRect(x: 512 - r, y: 512 - r, width: 2 * r, height: 2 * r))
}
ctx.restoreGState()

// Hairline gold border.
ctx.saveGState()
let inner = CGPath(roundedRect: body.insetBy(dx: 7, dy: 7), cornerWidth: corner - 7, cornerHeight: corner - 7, transform: nil)
ctx.addPath(inner); ctx.setLineWidth(4); ctx.replacePathWithStrokedPath(); ctx.clip()
let rim = CGGradient(colorsSpace: space, colors: [color(0xFCE6A4, 0.9), color(0x9E7633, 0.5), color(0xE7C676, 0.8)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(rim, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
ctx.restoreGState()

// "BS" in Didot Bold, as one path, tightly kerned.
let font = CTFontCreateWithName("Didot-Bold" as CFString, 470, nil)
let letters = Array("BS".utf16)
var glyphs = [CGGlyph](repeating: 0, count: letters.count)
CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count)
var advances = [CGSize](repeating: .zero, count: glyphs.count)
CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
let text = CGMutablePath()
var x: CGFloat = 0
for (i, g) in glyphs.enumerated() {
    if let p = CTFontCreatePathForGlyph(font, g, nil) { text.addPath(p, transform: CGAffineTransform(translationX: x, y: 0)) }
    x += advances[i].width - 26   // tight, fashion-house kerning
}
let bb = text.boundingBoxOfPath
var centre = CGAffineTransform(translationX: 512 - bb.midX, y: 512 - bb.midY - 6)
let monogram = text.copy(using: &centre)!

// Soft gold glow, then a dark edge for depth.
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 34, color: color(0xE8C46E, 0.55))
ctx.addPath(monogram); ctx.setFillColor(color(0xC9A050)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 10, color: color(0x000000, 0.7))
ctx.addPath(monogram); ctx.setFillColor(color(0x6E5022)); ctx.fillPath()
ctx.restoreGState()

// Brushed-gold fill.
ctx.saveGState()
ctx.addPath(monogram); ctx.clip()
let gold = CGGradient(colorsSpace: space,
                      colors: [color(0xFFF1C1), color(0xF2D58E), color(0xC9993F), color(0x8E6626), color(0xD9B464), color(0xF7E3A6)] as CFArray,
                      locations: [0, 0.18, 0.45, 0.62, 0.82, 1])!
let mb = monogram.boundingBoxOfPath
ctx.drawLinearGradient(gold, start: CGPoint(x: mb.minX, y: mb.maxY), end: CGPoint(x: mb.maxX * 0.85, y: mb.minY), options: [])
// Fine highlight along the top of the strokes.
let shine = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.35), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 0, y: mb.maxY), end: CGPoint(x: 0, y: mb.midY + 40), options: [])
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(monogram); ctx.setStrokeColor(color(0xFFF3CF, 0.55)); ctx.setLineWidth(1.6); ctx.strokePath()
ctx.restoreGState()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
