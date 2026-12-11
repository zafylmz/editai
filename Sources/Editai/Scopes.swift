import SwiftUI
import AVFoundation
import CoreImage
import EditaiCore

enum ScopeMode: String, CaseIterable, Identifiable {
    case waveform, parade, vectorscope, histogram
    var id: String { rawValue }
    var title: String {
        switch self { case .waveform: return "Dalga formu (Luma)"; case .parade: return "RGB Parade"; case .vectorscope: return "Vektörskop"; case .histogram: return "Histogram" }
    }
}

/// Önizlemedeki bileştirilmiş kareden skoplar (CPU, küçültülmüş kare üzerinde).
enum ScopeMath {
    static let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709)!, .cacheIntermediates: false])
    static let W = 360, H = 200

    /// Kareyi W×H RGBA8 (BT.709) piksellere küçültür.
    static func pixels(_ pb: CVPixelBuffer) -> [UInt8] {
        let img = CIImage(cvPixelBuffer: pb)
        let sx = CGFloat(W) / img.extent.width, sy = CGFloat(H) / img.extent.height
        let small = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var buf = [UInt8](repeating: 0, count: W * H * 4)
        buf.withUnsafeMutableBytes { p in
            ctx.render(small, toBitmap: p.baseAddress!, rowBytes: W * 4, bounds: CGRect(x: 0, y: 0, width: W, height: H), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)
        }
        return buf
    }

    static func image(_ px: [UInt8], _ mode: ScopeMode) -> CGImage? {
        switch mode {
        case .waveform: return waveform(px, parade: false)
        case .parade: return waveform(px, parade: true)
        case .vectorscope: return vectorscope(px)
        case .histogram: return histogram(px)
        }
    }

    /// Sayımları parlaklığa çevirip RGBA görüntü üretir.
    static func make(_ w: Int, _ h: Int, _ planes: [(counts: [UInt32], color: (Float, Float, Float))], gain: Float) -> CGImage? {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            var r: Float = 0, g: Float = 0, b: Float = 0
            for p in planes where p.counts[i] > 0 {
                let v = min(1, sqrt(Float(p.counts[i]) * gain))
                r += v * p.color.0; g += v * p.color.1; b += v * p.color.2
            }
            out[i * 4] = UInt8(min(255, r * 255)); out[i * 4 + 1] = UInt8(min(255, g * 255)); out[i * 4 + 2] = UInt8(min(255, b * 255))
            out[i * 4 + 3] = (r + g + b) > 0 ? 255 : 0
        }
        let data = Data(out) as CFData
        guard let prov = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func waveform(_ px: [UInt8], parade: Bool) -> CGImage? {
        let w = W, h = 256
        if !parade {
            var c = [UInt32](repeating: 0, count: w * h)
            for y in 0..<H { for x in 0..<W {
                let i = (y * W + x) * 4
                let l: Float = 0.2126 * Float(px[i]) + 0.7152 * Float(px[i + 1]) + 0.0722 * Float(px[i + 2])
                c[(255 - Int(l)) * w + x] += 1
            } }
            return make(w, h, [(c, (0.55, 1, 0.6))], gain: 0.25)
        }
        var cs = [[UInt32]](repeating: [UInt32](repeating: 0, count: w * h), count: 3)
        let pw = w / 3
        for y in 0..<H { for x in 0..<W {
            let i = (y * W + x) * 4
            let col = x * pw / W
            for ch in 0..<3 { cs[ch][(255 - Int(px[i + ch])) * w + ch * pw + col] += 1 }
        } }
        return make(w, h, [(cs[0], (1, 0.25, 0.25)), (cs[1], (0.3, 1, 0.3)), (cs[2], (0.35, 0.5, 1))], gain: 0.3)
    }

    static func vectorscope(_ px: [UInt8]) -> CGImage? {
        let n = 256
        var c = [UInt32](repeating: 0, count: n * n)
        for k in 0..<(W * H) {
            let r: Float = Float(px[k * 4]) / 255
            let g: Float = Float(px[k * 4 + 1]) / 255
            let b: Float = Float(px[k * 4 + 2]) / 255
            let cb: Float = -0.1146 * r - 0.3854 * g + 0.5 * b
            let cr: Float = 0.5 * r - 0.4542 * g - 0.0458 * b
            let x = Int(128 + cb * 230), y = Int(128 - cr * 230)
            if x >= 0, x < n, y >= 0, y < n { c[y * n + x] += 1 }
        }
        return make(n, n, [(c, (0.6, 1, 0.65))], gain: 0.3)
    }

    static func histogram(_ px: [UInt8]) -> CGImage? {
        var bins = [[UInt32]](repeating: [UInt32](repeating: 0, count: 256), count: 4)
        for k in 0..<(W * H) {
            let r = Int(px[k * 4]), g = Int(px[k * 4 + 1]), b = Int(px[k * 4 + 2])
            bins[0][r] += 1; bins[1][g] += 1; bins[2][b] += 1
            let l: Float = 0.2126 * Float(r) + 0.7152 * Float(g) + 0.0722 * Float(b)
            bins[3][min(255, Int(l))] += 1
        }
        let w = 256, h = 160
        var planes: [(counts: [UInt32], color: (Float, Float, Float))] = []
        let colors: [(Float, Float, Float)] = [(0.9, 0.2, 0.2), (0.2, 0.85, 0.3), (0.25, 0.45, 1), (0.5, 0.5, 0.5)]
        for ch in 0..<4 {
            let mx = Float(max(1, bins[ch].dropFirst().dropLast().max() ?? 1))
            var c = [UInt32](repeating: 0, count: w * h)
            for x in 0..<256 {
                let v = min(1, Float(bins[ch][x]) / mx)
                let top = h - Int(v * Float(h - 1)) - 1
                for y in max(0, top)..<h { c[y * w + x] = 3 }
            }
            planes.append((c, colors[ch]))
        }
        return make(w, h, planes, gain: 0.25)
    }
}

struct ScopesPanel: View {
    @State private var model = EditorModel.shared
    @AppStorage("editai.scope") private var modeRaw = ScopeMode.waveform.rawValue
    @State private var image: CGImage?
    @State private var lastPixels: [UInt8]?
    @State private var lastTime = -1.0

    var mode: ScopeMode { ScopeMode(rawValue: modeRaw) ?? .waveform }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $modeRaw) { ForEach(ScopeMode.allCases) { Text($0.title).tag($0.rawValue) } }
                    .labelsHidden().pickerStyle(.menu).frame(maxWidth: 200)
                Spacer()
                Text("BT.709").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.text2)
            }.padding(6)
            GeometryReader { g in
                ZStack {
                    Color.black
                    if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                            .aspectRatio(mode == .vectorscope ? 1 : nil, contentMode: mode == .vectorscope ? .fit : .fill)
                            .frame(width: g.size.width, height: g.size.height)
                    } else {
                        Text("Oynatma kafasındaki kare çözümlenecek").font(.system(size: 11)).foregroundStyle(Theme.text2)
                    }
                    graticule(g.size)
                }
            }
            .clipped()
        }
        .task(id: modeRaw) {
            lastTime = -1
            let m = mode
            if let px = lastPixels { image = await Task.detached { ScopeMath.image(px, m) }.value }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: model.transport.playing ? 90_000_000 : 200_000_000)
            }
        }
    }

    func refresh() async {
        guard let out = model.preview.videoOutput, let item = model.preview.player.currentItem else { return }
        let t = item.currentTime()
        guard out.hasNewPixelBuffer(forItemTime: t) || lastPixels == nil else { return }
        guard let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return }
        lastTime = t.seconds
        let m = mode
        let r = await Task.detached { () -> ([UInt8], CGImage?) in
            let px = ScopeMath.pixels(pb)
            return (px, ScopeMath.image(px, m))
        }.value
        lastPixels = r.0
        image = r.1
    }

    @ViewBuilder func graticule(_ s: CGSize) -> some View {
        switch mode {
        case .waveform, .parade:
            Canvas { ctx, size in
                for (v, label) in [(0.0, "0"), (0.25, "25"), (0.5, "50"), (0.75, "75"), (1.0, "100")] {
                    let y = size.height * (1 - v)
                    var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                    ctx.stroke(p, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    ctx.draw(Text(label).font(.system(size: 8)).foregroundColor(.white.opacity(0.45)), at: CGPoint(x: 10, y: min(size.height - 6, max(6, y - 6))))
                }
                if mode == .parade {
                    for k in 1...2 {
                        let x = size.width * CGFloat(k) / 3
                        var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                        ctx.stroke(p, with: .color(.white.opacity(0.25)), lineWidth: 1)
                    }
                }
            }.allowsHitTesting(false)
        case .vectorscope:
            Canvas { ctx, size in
                let d = min(size.width, size.height), c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = d / 2 * (230.0 / 128.0) * 0.5
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.25)), lineWidth: 0.7)
                // Ten tonu çizgisi (yaklaşık 123°)
                let a = -123.0 * .pi / 180
                var p = Path(); p.move(to: c); p.addLine(to: CGPoint(x: c.x + r * 1.1 * cos(a), y: c.y + r * 1.1 * sin(a)))
                ctx.stroke(p, with: .color(.orange.opacity(0.5)), lineWidth: 0.8)
                // Ana renk hedefleri (%75)
                let targets: [(String, Double, Double, Double)] = [("R", 0.75, 0, 0), ("G", 0, 0.75, 0), ("B", 0, 0, 0.75), ("Cy", 0, 0.75, 0.75), ("Mg", 0.75, 0, 0.75), ("Yl", 0.75, 0.75, 0)]
                for (n, rr, gg, bb) in targets {
                    let cb: Double = -0.1146 * rr - 0.3854 * gg + 0.5 * bb
                    let cr: Double = 0.5 * rr - 0.4542 * gg - 0.0458 * bb
                    let x = c.x + CGFloat(cb * 230 / 128) * d / 2, y = c.y - CGFloat(cr * 230 / 128) * d / 2
                    ctx.stroke(Path(CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(.white.opacity(0.4)), lineWidth: 0.7)
                    ctx.draw(Text(n).font(.system(size: 8)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: x + 12, y: y))
                }
            }.allowsHitTesting(false)
        case .histogram:
            EmptyView()
        }
    }
}
