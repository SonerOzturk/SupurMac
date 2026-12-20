// SüpürMac uygulama simgesini (1024x1024 PNG) çizer: macOS biçimli zemin, eğik süpürge, parıltılar.
import AppKit

let out = CommandLine.arguments[1]
let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ colors: [CGColor], _ from: CGPoint, _ to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// MARK: Zemin (macOS ızgarası: 824 pt kare, 100 pt kenar boşluğu)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x2A1F8F)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
linear([rgb(0x5B3DF5), rgb(0x2D7BEF), rgb(0x12C6C9)], CGPoint(x: 100, y: 924), CGPoint(x: 924, y: 100))
// Üstten yumuşak ışık
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.28), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 380, y: 900), startRadius: 0,
                       endCenter: CGPoint(x: 380, y: 900), endRadius: 620, options: [])
// Zemin "toz" izi: süpürülmüş parlak yay
ctx.setStrokeColor(rgb(0xFFFFFF, 0.12)); ctx.setLineWidth(46); ctx.setLineCap(.round)
ctx.addArc(center: CGPoint(x: 512, y: 60), radius: 330, startAngle: .pi * 0.18, endAngle: .pi * 0.82, clockwise: false)
ctx.strokePath()
ctx.restoreGState()

// MARK: Süpürge (dik çizilip döndürülür)
ctx.saveGState()
ctx.translateBy(x: 492, y: 520)
ctx.rotate(by: -0.62)
ctx.translateBy(x: -512, y: -512)
ctx.setShadow(offset: CGSize(width: 10, height: -18), blur: 26, color: rgb(0x0B0B3A, 0.45))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)

// Sap
let handle = CGPath(roundedRect: CGRect(x: 491, y: 470, width: 42, height: 440), cornerWidth: 21, cornerHeight: 21,
                    transform: nil)
ctx.saveGState(); ctx.addPath(handle); ctx.clip()
linear([rgb(0xF2C58A), rgb(0xC9884A), rgb(0x8E5A2C)], CGPoint(x: 491, y: 0), CGPoint(x: 533, y: 0))
ctx.restoreGState()
// Sap ucu
ctx.setFillColor(rgb(0xFF5A6E))
ctx.fillEllipse(in: CGRect(x: 487, y: 880, width: 50, height: 50))

// Çalı (yelpaze)
let bristles = CGMutablePath()
bristles.move(to: CGPoint(x: 438, y: 452))
bristles.addLine(to: CGPoint(x: 586, y: 452))
bristles.addCurve(to: CGPoint(x: 690, y: 150), control1: CGPoint(x: 640, y: 360), control2: CGPoint(x: 690, y: 240))
bristles.addQuadCurve(to: CGPoint(x: 334, y: 150), control: CGPoint(x: 512, y: 104))
bristles.addCurve(to: CGPoint(x: 438, y: 452), control1: CGPoint(x: 334, y: 240), control2: CGPoint(x: 384, y: 360))
bristles.closeSubpath()
ctx.saveGState(); ctx.addPath(bristles); ctx.clip()
linear([rgb(0xFFE27A), rgb(0xFFB938), rgb(0xF08A24)], CGPoint(x: 0, y: 452), CGPoint(x: 0, y: 120))
// Çalı çizgileri
ctx.setStrokeColor(rgb(0xC9621A, 0.55)); ctx.setLineWidth(9); ctx.setLineCap(.round)
for i in 0..<9 {
    let t = CGFloat(i) / 8
    let top = CGPoint(x: 452 + 120 * t, y: 440)
    let bottom = CGPoint(x: 350 + 324 * t, y: 120)
    ctx.move(to: top); ctx.addLine(to: bottom)
}
ctx.strokePath()
// Işık şeridi
ctx.setStrokeColor(rgb(0xFFFFFF, 0.35)); ctx.setLineWidth(14)
ctx.move(to: CGPoint(x: 462, y: 430)); ctx.addLine(to: CGPoint(x: 402, y: 200)); ctx.strokePath()
ctx.restoreGState()

// Bağ
let band = CGPath(roundedRect: CGRect(x: 424, y: 428, width: 176, height: 66), cornerWidth: 22, cornerHeight: 22,
                  transform: nil)
ctx.saveGState(); ctx.addPath(band); ctx.clip()
linear([rgb(0xFF7A8A), rgb(0xE03A52)], CGPoint(x: 0, y: 494), CGPoint(x: 0, y: 428))
ctx.setFillColor(rgb(0xFFFFFF, 0.25)); ctx.fill(CGRect(x: 424, y: 470, width: 176, height: 10))
ctx.restoreGState()

ctx.endTransparencyLayer()
ctx.restoreGState()

// MARK: Parıltılar
func sparkle(_ c: CGPoint, _ r: CGFloat, _ alpha: CGFloat = 1) {
    let p = CGMutablePath()
    let w = r * 0.22
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: r * 0.5, color: rgb(0xFFFFFF, 0.8 * alpha))
    ctx.addPath(p); ctx.setFillColor(rgb(0xFFFFFF, alpha)); ctx.fillPath()
    ctx.restoreGState()
}
sparkle(CGPoint(x: 720, y: 330), 92)
sparkle(CGPoint(x: 812, y: 470), 52, 0.95)
sparkle(CGPoint(x: 640, y: 210), 40, 0.9)
ctx.setFillColor(rgb(0xFFFFFF, 0.8))
ctx.fillEllipse(in: CGRect(x: 818, y: 300, width: 22, height: 22))
ctx.fillEllipse(in: CGRect(x: 760, y: 200, width: 14, height: 14))

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
