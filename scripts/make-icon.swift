// Renders the app icon PNG (dark squircle, white waveform, iridescent rim): swift scripts/make-icon.swift out.png
import AppKit

let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpaceCreateDeviceRGB()
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: rect, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Shadow + body
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(squircle); ctx.setFillColor(CGColor(gray: 0.05, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let body = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0.22, alpha: 1), CGColor(gray: 0.03, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(body, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Soft iridescent glow behind the bars
let glow = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.45, green: 0.45, blue: 1.0, alpha: 0.45), CGColor(red: 0.45, green: 0.45, blue: 1.0, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 512), startRadius: 0, endCenter: CGPoint(x: 512, y: 512), endRadius: 380, options: [])
ctx.restoreGState()

// Iridescent rim (conic gradient approximated with segments)
let stops: [(CGFloat, CGFloat, CGFloat)] = [(0.20, 0.62, 1.0), (0.55, 0.40, 1.0), (1.0, 0.38, 0.70), (1.0, 0.62, 0.30), (0.20, 0.62, 1.0)]
ctx.saveGState()
ctx.addPath(squircle)
ctx.setLineWidth(22)
ctx.replacePathWithStrokedPath()
ctx.clip()
let c = CGPoint(x: 512, y: 512)
let n = 360
for i in 0..<n {
    let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
    let f = Double(i) / Double(n) * Double(stops.count - 1)
    let k = Int(f), t = CGFloat(f - Double(k))
    let s0 = stops[k], s1 = stops[min(k + 1, stops.count - 1)]
    ctx.setFillColor(CGColor(red: s0.0 + (s1.0 - s0.0) * t, green: s0.1 + (s1.1 - s0.1) * t, blue: s0.2 + (s1.2 - s0.2) * t, alpha: 1))
    ctx.move(to: c)
    ctx.addLine(to: CGPoint(x: c.x + cos(a0) * 800, y: c.y + sin(a0) * 800))
    ctx.addLine(to: CGPoint(x: c.x + cos(a1) * 800, y: c.y + sin(a1) * 800))
    ctx.closePath(); ctx.fillPath()
}
ctx.restoreGState()

// White waveform bars
let heights: [CGFloat] = [0.32, 0.62, 1.0, 0.62, 0.32]
let barW: CGFloat = 62, gap: CGFloat = 46, maxH: CGFloat = 420
let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
var x = 512 - total / 2
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
for h in heights {
    let bh = maxH * h
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 512 - bh / 2, width: barW, height: bh), cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    ctx.fillPath()
    x += barW + gap
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
