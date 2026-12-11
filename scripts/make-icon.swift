// Editai uygulama simgesini (1024 px) çizer: swift make-icon.swift cikti.png
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }

// Gövde: macOS simge ızgarası (824 px, köşe ~185 px)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: c(0, 0, 0, 0.45))
ctx.addPath(path); ctx.setFillColor(c(0.07, 0.08, 0.16)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let grad = CGGradient(colorsSpace: cs, colors: [c(0.10, 0.11, 0.26), c(0.16, 0.22, 0.62), c(0.32, 0.42, 1.0)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 924, y: 924), options: [])
// üst parlama
let gl = CGGradient(colorsSpace: cs, colors: [c(1, 1, 1, 0.18), c(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gl, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])

// Zaman çizelgesi klipleri (izler)
func clip(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ col: CGColor) {
    let r = CGRect(x: x, y: y, width: w, height: 92)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil)); ctx.setFillColor(col); ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 3, dy: 3), cornerWidth: 23, cornerHeight: 23, transform: nil)); ctx.setStrokeColor(c(1, 1, 1, 0.28)); ctx.setLineWidth(4); ctx.strokePath()
}
clip(190, 600, 330, c(0.98, 0.45, 0.62))
clip(545, 600, 290, c(0.62, 0.48, 1.0))
clip(250, 470, 420, c(0.30, 0.78, 1.0))
clip(190, 340, 250, c(0.30, 0.90, 0.62))
clip(465, 340, 370, c(0.98, 0.80, 0.32))
// Dalga formu çizgileri son kliplerin içinde
ctx.setStrokeColor(c(0.06, 0.10, 0.25, 0.55)); ctx.setLineWidth(9); ctx.setLineCap(.round)
for i in 0..<14 { let x = 500 + CGFloat(i) * 23; let h = [18, 34, 26, 40, 22, 30, 16, 38, 28, 20, 34, 24, 30, 18][i]; ctx.move(to: CGPoint(x: x, y: 386 - CGFloat(h) / 2)); ctx.addLine(to: CGPoint(x: x, y: 386 + CGFloat(h) / 2)) }
ctx.strokePath()

// Oynatma kafası
let px: CGFloat = 612
ctx.setFillColor(c(1, 0.33, 0.33))
ctx.fill(CGRect(x: px - 9, y: 230, width: 18, height: 520))
ctx.move(to: CGPoint(x: px - 46, y: 800)); ctx.addLine(to: CGPoint(x: px + 46, y: 800)); ctx.addLine(to: CGPoint(x: px + 46, y: 760)); ctx.addLine(to: CGPoint(x: px, y: 722)); ctx.addLine(to: CGPoint(x: px - 46, y: 760)); ctx.closePath()
ctx.fillPath()
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Simge: \(out)")
