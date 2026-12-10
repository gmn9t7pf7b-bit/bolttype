// Renders the Murmel orb as app icon PNG: swift scripts/make-icon.swift out.png
import AppKit

let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpaceCreateDeviceRGB()
// Rounded square background
let bg = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.addPath(bg); ctx.clip()
let bgGrad = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.10, green: 0.07, blue: 0.22, alpha: 1), CGColor(red: 0.03, green: 0.02, blue: 0.08, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
let c = CGPoint(x: 512, y: 512)
// Glow
let glow = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 1.0, green: 0.38, blue: 0.68, alpha: 0.55), CGColor(red: 0.49, green: 0.36, blue: 1.0, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: c, startRadius: 180, endCenter: c, endRadius: 400, options: [])
// Sphere
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - 250, y: c.y - 250, width: 500, height: 500)); ctx.clip()
let sphere = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.62, green: 0.55, blue: 1.0, alpha: 1), CGColor(red: 0.36, green: 0.22, blue: 0.90, alpha: 1),
    CGColor(red: 0.10, green: 0.05, blue: 0.32, alpha: 1)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawRadialGradient(sphere, startCenter: CGPoint(x: c.x - 80, y: c.y + 100), startRadius: 0, endCenter: c, endRadius: 330, options: [.drawsAfterEndLocation])
// Colour blobs
for (i, col) in [CGColor(red: 1, green: 0.38, blue: 0.68, alpha: 0.55), CGColor(red: 0.26, green: 0.8, blue: 1, alpha: 0.5)].enumerated() {
    let path = CGMutablePath()
    for j in 0...120 {
        let a = Double(j) / 120 * 2 * .pi
        let r = 190 + 28 * sin(a * Double(3 + i) + Double(i) * 1.7)
        let p = CGPoint(x: c.x + cos(a) * r + Double(i * 30 - 15), y: c.y + sin(a) * r - 20)
        j == 0 ? path.move(to: p) : path.addLine(to: p)
    }
    ctx.setBlendMode(.screen); ctx.addPath(path); ctx.setFillColor(col); ctx.fillPath()
}
ctx.setBlendMode(.normal)
// Highlight
let hl = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.6), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.addEllipse(in: CGRect(x: c.x - 135, y: c.y + 70, width: 270, height: 160)); ctx.clip()
ctx.drawLinearGradient(hl, start: CGPoint(x: c.x, y: c.y + 230), end: CGPoint(x: c.x, y: c.y + 70), options: [])
ctx.restoreGState()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
