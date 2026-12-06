// Renders the app icon as a 1024x1024 PNG: a card on an ocean background with an update arrow.
// Usage: swift make_icon.swift <out.png>
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt rounded square centred in 1024 canvas.
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// Drop shadow under the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35).cgColor)
rgb(0x0B2545).setFill(); tilePath.fill()
ctx.restoreGState()

// Ocean gradient.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [rgb(0x1B98E0), rgb(0x13315C), rgb(0x0B2545)], atLocations: [0, 0.55, 1],
           colorSpace: .sRGB)!.draw(in: tile, angle: -90)

// Waves along the bottom.
func wave(y: CGFloat, amp: CGFloat, color: NSColor, phase: CGFloat) {
    let p = NSBezierPath()
    p.move(to: CGPoint(x: tile.minX, y: tile.minY))
    p.line(to: CGPoint(x: tile.minX, y: y))
    let segs = 4
    let w = tile.width / CGFloat(segs)
    for i in 0..<segs {
        let x0 = tile.minX + CGFloat(i) * w
        let up: CGFloat = (i % 2 == 0) ? 1 : -1
        p.curve(to: CGPoint(x: x0 + w, y: y),
                controlPoint1: CGPoint(x: x0 + w * 0.35 + phase, y: y + amp * up),
                controlPoint2: CGPoint(x: x0 + w * 0.65 + phase, y: y + amp * up))
    }
    p.line(to: CGPoint(x: tile.maxX, y: tile.minY))
    p.close()
    color.setFill(); p.fill()
}
wave(y: 300, amp: 34, color: rgb(0x1B98E0, 0.45), phase: 20)
wave(y: 245, amp: 28, color: rgb(0x8BD3F7, 0.55), phase: -30)
wave(y: 190, amp: 22, color: rgb(0xEEF4ED, 0.85), phase: 10)
ctx.restoreGState()

// Back card (tilted left) and front card (tilted right).
func card(center: CGPoint, angle: CGFloat, fill: NSColor, border: NSColor) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -165, y: -230, width: 330, height: 460)
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.4).cgColor)
    let p = NSBezierPath(roundedRect: r, xRadius: 36, yRadius: 36)
    fill.setFill(); p.fill()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    border.setStroke(); p.lineWidth = 14
    let inner = NSBezierPath(roundedRect: r.insetBy(dx: 22, dy: 22), xRadius: 22, yRadius: 22)
    inner.lineWidth = 6; inner.stroke()
    ctx.restoreGState()
}
card(center: CGPoint(x: 445, y: 560), angle: 12, fill: rgb(0xC8553D), border: rgb(0xF6E7CB, 0.9))
card(center: CGPoint(x: 580, y: 545), angle: -8, fill: rgb(0xF6E7CB), border: rgb(0xC8553D, 0.85))

// Circular update arrow on the front card.
ctx.saveGState()
ctx.translateBy(x: 580, y: 545)
ctx.rotate(by: -8 * .pi / 180)
let arrowColor = rgb(0x13315C)
arrowColor.setStroke(); arrowColor.setFill()
let radius: CGFloat = 92
let ring = NSBezierPath()
ring.appendArc(withCenter: .zero, radius: radius, startAngle: 120, endAngle: 400)
ring.lineWidth = 34; ring.lineCapStyle = .round
ring.stroke()
// Arrowhead at the end of the arc (angle 40°), pointing along the clockwise... direction of travel (counter-clockwise).
let endA: CGFloat = 40 * .pi / 180
let tip = CGPoint(x: cos(endA) * radius, y: sin(endA) * radius)
let tangent = CGPoint(x: -sin(endA), y: cos(endA))   // direction of travel
let normal = CGPoint(x: cos(endA), y: sin(endA))
let head = NSBezierPath()
head.move(to: CGPoint(x: tip.x + tangent.x * 62, y: tip.y + tangent.y * 62))
head.line(to: CGPoint(x: tip.x + normal.x * 52 - tangent.x * 10, y: tip.y + normal.y * 52 - tangent.y * 10))
head.line(to: CGPoint(x: tip.x - normal.x * 52 - tangent.x * 10, y: tip.y - normal.y * 52 - tangent.y * 10))
head.close(); head.fill()
// Down arrow in the middle = "download".
let shaft = NSBezierPath(roundedRect: CGRect(x: -15, y: -10, width: 30, height: 62), xRadius: 10, yRadius: 10)
shaft.fill()
let dhead = NSBezierPath()
dhead.move(to: CGPoint(x: 0, y: -52)); dhead.line(to: CGPoint(x: -40, y: -4)); dhead.line(to: CGPoint(x: 40, y: -4)); dhead.close()
rgb(0xC8553D).setFill(); dhead.fill()
rgb(0xC8553D).setFill(); shaft.fill()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
