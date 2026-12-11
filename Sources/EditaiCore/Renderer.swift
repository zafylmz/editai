import Foundation
import AVFoundation
import CoreImage
import CoreText
import ImageIO
import Metal

/// Bir projenin kare kare çizilebilir anlık görüntüsü.
public final class RenderGraph: @unchecked Sendable {
    public let project: Project
    /// Çıktı boyutu (önizlemede küçültülmüş olabilir).
    public let renderSize: CGSize
    /// 1 = tam çözünürlük, 0.5 = 1/2 ...
    public let previewScale: Double
    let trackForClip: [UUID: CMPersistentTrackID]
    let orientation: [UUID: CGAffineTransform]
    /// Proxy kullanan kliplerde kaynak/proxy genişlik oranı.
    let proxyScale: [UUID: Double]
    /// Çıktı HLG / BT.2020 mi.
    public let hdr: Bool

    init(project: Project, renderSize: CGSize, previewScale: Double, trackForClip: [UUID: CMPersistentTrackID], orientation: [UUID: CGAffineTransform], proxyScale: [UUID: Double] = [:], hdr: Bool = false) {
        self.project = project; self.renderSize = renderSize; self.previewScale = previewScale
        self.trackForClip = trackForClip; self.orientation = orientation; self.proxyScale = proxyScale; self.hdr = hdr
    }
    /// Yapı aynı kalıp yalnızca parametreler değiştiğinde (efekt, renk, yazı) yeni grafik.
    public func with(project p: Project) -> RenderGraph {
        RenderGraph(project: p, renderSize: renderSize, previewScale: previewScale, trackForClip: trackForClip, orientation: orientation, proxyScale: proxyScale, hdr: hdr)
    }
}

/// Talimatların ortak kullandığı, canlı güncellenebilen grafik kutusu.
public final class GraphBox: @unchecked Sendable {
    private var g: RenderGraph
    private let lock = NSLock()
    init(_ g: RenderGraph) { self.g = g }
    public var graph: RenderGraph {
        get { lock.lock(); defer { lock.unlock() }; return g }
        set { lock.lock(); g = newValue; lock.unlock() }
    }
}

public enum FrameRenderer {
    public static let device: MTLDevice = MTLCreateSystemDefaultDevice()!
    public static let context = CIContext(mtlDevice: device, options: [
        .workingFormat: CIFormat.RGBAh,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .cacheIntermediates: false,
        .name: "Editai",
    ])
    public static let outputSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    public static let hlgSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!

    public static func render(_ image: CIImage, to pb: CVPixelBuffer, hdr: Bool) {
        guard hdr else { render(image, to: pb); return }
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        let r = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        context.render(image, to: pb, bounds: r, colorSpace: hlgSpace)
    }

    public static func render(_ image: CIImage, to pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let r = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        context.render(image, to: pb, bounds: r, colorSpace: outputSpace)
    }

    /// `t` anındaki tam kareyi oluşturur.
    public static func compose(_ g: RenderGraph, time t: Double, source: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let R = CGRect(origin: .zero, size: g.renderSize)
        var acc = CIImage(color: g.project.background.ci).cropped(to: R)
        for track in g.project.videoTracks where !track.hidden {
            switch trackLayer(g, track, t, R, source) {
            case .none: continue
            case .layer(let img, let blend):
                if let f = blend.ciFilter { acc = img.f(f, [kCIInputBackgroundImageKey: acc]) } else { acc = img.composited(over: acc) }
            case .adjust(let clip, let amount):
                let lt = t - clip.start
                var adj = acc
                for e in clip.effects where e.enabled { adj = applyEffect(e, to: adj, local: lt, time: t, rect: R, fps: g.project.fps) }
                acc = acc.mix(with: adj.cropped(to: R), amount: amount * clip.transform.opacity.at(lt))
            }
        }
        return acc.cropped(to: R)
    }

    enum Layer { case none, layer(CIImage, BlendMode), adjust(Clip, Double) }

    static func trackLayer(_ g: RenderGraph, _ track: Track, _ t: Double, _ R: CGRect, _ source: (CMPersistentTrackID) -> CVPixelBuffer?) -> Layer {
        let clips = track.clips
        // Aynı izde bitişik iki klip arasındaki geçiş
        if clips.count > 1 {
            for k in 0..<(clips.count - 1) {
                let a = clips[k], b = clips[k + 1]
                guard abs(a.end - b.start) < 0.002, let spec = b.transitionIn ?? a.transitionOut, spec.duration > 0 else { continue }
                let d = spec.duration, s = b.start - d / 2
                guard t >= s && t < s + d else { continue }
                let p = (t - s) / d
                if a.kind == .adjustment || b.kind == .adjustment { break }
                let la = renderClip(g, a, t, R, source), lb = renderClip(g, b, t, R, source)
                return .layer(transition(spec.type, la, lb, p, R, g), b.blend)
            }
        }
        guard let c = clips.first(where: { t >= $0.start && t < $0.end }) else { return .none }
        let lt = t - c.start
        let idx = clips.firstIndex(of: c)!
        let prevAdj = idx > 0 && abs(clips[idx - 1].end - c.start) < 0.002
        let nextAdj = idx + 1 < clips.count && abs(clips[idx + 1].start - c.end) < 0.002
        var edge: (TransitionSpec, Double, Bool)? = nil  // (spec, p, isIn)
        if let ti = c.transitionIn, !prevAdj, lt < ti.duration { edge = (ti, lt / ti.duration, true) }
        if let to = c.transitionOut, !nextAdj, c.end - t < to.duration { edge = (to, 1 - (c.end - t) / to.duration, false) }
        if c.kind == .adjustment {
            var amt = 1.0
            if let e = edge { amt = e.2 ? e.1 : 1 - e.1 }
            return .adjust(c, amt)
        }
        guard let img = renderClip(g, c, t, R, source) else { return .none }
        if let (spec, p, isIn) = edge {
            return .layer(isIn ? transition(spec.type, nil, img, p, R, g) : transition(spec.type, img, nil, p, R, g), c.blend)
        }
        return .layer(img, c.blend)
    }

    /// Klibi kendi efektleri ve hareket ayarlarıyla, çıktı karesine yerleştirilmiş olarak çizer.
    static func renderClip(_ g: RenderGraph, _ c: Clip, _ t: Double, _ R: CGRect, _ source: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage? {
        let lt = t - c.start
        let tr = c.transform
        var img: CIImage
        var generated = false
        switch c.kind {
        case .video:
            guard let tid = g.trackForClip[c.id], let pb = source(tid) else { return nil }
            img = oriented(CIImage(cvPixelBuffer: pb), g.orientation[c.id] ?? .identity)
            // Proxy zaten küçük: yalnızca hedef önizleme boyutundan büyükse küçült.
            let ps = g.previewScale * (g.proxyScale[c.id] ?? 1)
            if ps < 0.999 { img = img.transformed(by: .init(scaleX: ps, y: ps)) }
        case .image:
            guard let url = c.mediaURL, let i = ImageCache.shared.image(url, maxSide: max(R.width, R.height) * 1.5) else { return nil }
            img = i
        case .color:
            generated = true
            if c.gradient {
                img = CIImage.empty().f("CILinearGradient", ["inputPoint0": CIVector(x: R.minX, y: R.minY), "inputPoint1": CIVector(x: R.maxX, y: R.maxY), "inputColor0": c.color1.ci, "inputColor1": c.color2.ci]).cropped(to: R)
            } else { img = CIImage(color: c.color1.ci).cropped(to: R) }
        case .text:
            generated = true
            guard let style = c.text, let ti = TextRenderer.image(style, lt: lt, duration: c.duration, R: R) else { return nil }
            img = ti
        case .audio, .adjustment:
            return nil
        }
        let base = img.extent
        // Kırpma
        let cl = tr.cropL.at(lt), cr = tr.cropR.at(lt), ct = tr.cropT.at(lt), cb = tr.cropB.at(lt)
        if cl + cr + ct + cb > 0.0001 {
            img = img.cropped(to: CGRect(x: base.minX + base.width * cl, y: base.minY + base.height * cb, width: base.width * max(0, 1 - cl - cr), height: base.height * max(0, 1 - ct - cb)))
        }
        // Efektler (klip uzayında)
        for e in c.effects where e.enabled { img = applyEffect(e, to: img, local: lt, time: t, rect: base, fps: g.project.fps) }
        // Hareket
        var sx = 1.0, sy = 1.0
        if !generated {
            switch tr.fit {
            case .fit: sx = min(R.width / base.width, R.height / base.height); sy = sx
            case .fill: sx = max(R.width / base.width, R.height / base.height); sy = sx
            case .stretch: sx = R.width / base.width; sy = R.height / base.height
            }
        }
        let s = tr.scale.at(lt)
        sx *= s * (tr.flipH ? -1 : 1); sy *= s * (tr.flipV ? -1 : 1)
        let rot = -tr.rotation.at(lt) * .pi / 180
        var m = CGAffineTransform(translationX: -base.midX, y: -base.midY)
        m = m.concatenating(.init(scaleX: sx, y: sy)).concatenating(.init(rotationAngle: rot))
        m = m.concatenating(.init(translationX: R.minX + R.width * tr.x.at(lt), y: R.minY + R.height * (1 - tr.y.at(lt))))
        img = img.transformed(by: m, highQualityDownsample: g.previewScale >= 0.999)
        let op = tr.opacity.at(lt)
        if op < 0.999 { img = img.alpha(op) }
        return img.cropped(to: R)
    }

    static func applyEffect(_ e: EffectInstance, to img: CIImage, local: Double, time: Double, rect: CGRect, fps: Double) -> CIImage {
        guard let d = EffectRegistry.def(e.type) else { return img }
        let ctx = EffectContext(rect: rect, px: max(0.1, rect.height / 1080), time: time, local: local, fps: fps)
        var out = d.apply(img, EffectParams(inst: e, def: d, local: local), ctx)
        let ext = img.extent
        if d.cropsToInput && !ext.isInfinite { out = out.cropped(to: ext) }
        if let op = e.opacity?.at(local), op < 0.999 {
            out = op <= 0.001 ? img : img.mix(with: out, amount: op)
        }
        return out
    }

    /// Videonun kayıtlı yönünü (iPhone dikey çekim vb.) Core Image koordinatlarına uygular.
    static func oriented(_ img: CIImage, _ t: CGAffineTransform) -> CIImage {
        if t.isIdentity { return img }
        let h = img.extent.height
        var r = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h).concatenating(t))
        r = r.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
        return r.transformed(by: CGAffineTransform(translationX: -r.extent.minX, y: -r.extent.minY))
    }

    // MARK: Transitions

    static func transition(_ type: TransitionType, _ A: CIImage?, _ B: CIImage?, _ p: Double, _ R: CGRect, _ g: RenderGraph) -> CIImage {
        let clear = CIImage(color: .clear).cropped(to: R)
        let a = A ?? clear, b = B ?? clear
        let W = R.width, H = R.height, px = H / 1080
        let e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
        func mask(_ rect: CGRect) -> CIImage { CIImage(color: .white).cropped(to: rect).composited(over: CIImage(color: .black)).cropped(to: R) }
        func blendMask(_ m: CIImage) -> CIImage { b.f("CIBlendWithMask", [kCIInputBackgroundImageKey: a, kCIInputMaskImageKey: m]) }
        func scaled(_ i: CIImage, _ s: Double, _ r: Double = 0) -> CIImage {
            i.transformed(by: CGAffineTransform(translationX: -R.midX, y: -R.midY).concatenating(.init(scaleX: s, y: s)).concatenating(.init(rotationAngle: r)).concatenating(.init(translationX: R.midX, y: R.midY)))
        }
        let out: CIImage
        switch type {
        case .dissolve: out = a.mix(with: b, amount: p)
        case .dipBlack, .dipWhite:
            let col = CIImage(color: type == .dipBlack ? .black : .white).cropped(to: R)
            out = p < 0.5 ? a.mix(with: col, amount: p * 2) : col.mix(with: b, amount: (p - 0.5) * 2)
        case .wipeLeft: out = blendMask(mask(CGRect(x: R.maxX - W * e, y: R.minY, width: W * e, height: H)))
        case .wipeRight: out = blendMask(mask(CGRect(x: R.minX, y: R.minY, width: W * e, height: H)))
        case .wipeUp: out = blendMask(mask(CGRect(x: R.minX, y: R.minY, width: W, height: H * e)))
        case .wipeDown: out = blendMask(mask(CGRect(x: R.minX, y: R.maxY - H * e, width: W, height: H * e)))
        case .slideLeft: out = b.transformed(by: .init(translationX: W * (1 - e), y: 0)).composited(over: a)
        case .slideRight: out = b.transformed(by: .init(translationX: -W * (1 - e), y: 0)).composited(over: a)
        case .pushLeft: out = b.transformed(by: .init(translationX: W * (1 - e), y: 0)).composited(over: a.transformed(by: .init(translationX: -W * e, y: 0)))
        case .pushRight: out = b.transformed(by: .init(translationX: -W * (1 - e), y: 0)).composited(over: a.transformed(by: .init(translationX: W * e, y: 0)))
        case .zoom: out = scaled(a, 1 + 0.6 * e).alpha(1 - p).composited(over: scaled(b, 1.25 - 0.25 * e).alpha(p))
        case .spin: out = scaled(a, 1 - 0.5 * e, e * .pi).alpha(1 - p).composited(over: scaled(b, 0.5 + 0.5 * e, (e - 1) * .pi).alpha(p))
        case .blur:
            let r = sin(p * .pi) * 40 * px
            out = a.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: r]).mix(with: b.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: r]), amount: p)
        case .iris:
            let rad = e * hypot(W, H) / 2
            let m = CIImage.empty().f("CIRadialGradient", [kCIInputCenterKey: CIVector(x: R.midX, y: R.midY), "inputRadius0": max(0, rad - 2 * px), "inputRadius1": rad + 0.5, "inputColor0": CIColor.white, "inputColor1": CIColor.black]).cropped(to: R)
            out = blendMask(m)
        case .bars: out = a.f("CIBarsSwipeTransition", [kCIInputTargetImageKey: b, kCIInputTimeKey: p, kCIInputAngleKey: 3.14159, kCIInputWidthKey: 30 * px, "inputBarOffset": 10])
        case .flash: out = a.f("CIFlashTransition", [kCIInputTargetImageKey: b, kCIInputTimeKey: p, kCIInputCenterKey: CIVector(x: R.midX, y: R.midY), kCIInputExtentKey: CIVector(cgRect: R), kCIInputColorKey: CIColor(red: 1, green: 0.95, blue: 0.85), "inputMaxStriationRadius": 2.58, "inputStriationStrength": 0.5, "inputStriationContrast": 1.375, "inputFadeThreshold": 0.85])
        case .copyMachine: out = a.f("CICopyMachineTransition", [kCIInputTargetImageKey: b, kCIInputTimeKey: p, kCIInputExtentKey: CIVector(cgRect: R), kCIInputColorKey: CIColor(red: 0.6, green: 1, blue: 0.8), kCIInputAngleKey: 0, kCIInputWidthKey: 200 * px, "inputOpacity": 1.3])
        }
        return out.cropped(to: R)
    }
}

// MARK: - Image cache

final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    private var cache: [String: CIImage] = [:]
    private let lock = NSLock()
    func image(_ url: URL, maxSide: Double) -> CIImage? {
        let bucket = Int(max(256, maxSide)).nextPowerOf2
        let key = url.path + "|\(bucket)"
        lock.lock(); if let i = cache[key] { lock.unlock(); return i }; lock.unlock()
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: bucket] as CFDictionary)
        else { return nil }
        let img = CIImage(cgImage: cg)
        lock.lock(); cache[key] = img; if cache.count > 60 { cache.removeAll() }; lock.unlock()
        return img
    }
}
extension Int { var nextPowerOf2: Int { var v = 1; while v < self { v <<= 1 }; return v } }

// MARK: - Text

public enum TextRenderer {
    private static var cache: [String: CIImage] = [:]
    private static let lock = NSLock()

    static func image(_ s: TextStyle, lt: Double, duration: Double, R: CGRect) -> CIImage? {
        let ad = max(0.01, min(s.animDuration, duration / 2))
        let pin = min(1, max(0, lt / ad)), pout = min(1, max(0, (duration - lt) / ad))
        func eOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
        func eBack(_ x: Double) -> Double { let k = 1.70158; return 1 + (k + 1) * pow(x - 1, 3) + k * pow(x - 1, 2) }
        var text = s.text
        var alpha = 1.0, scale = 1.0, dx = 0.0, dy = 0.0, blur = 0.0
        for (anim, p) in [(s.animIn, pin), (s.animOut, pout)] where p < 1 {
            switch anim {
            case .none: break
            case .fade: alpha *= p
            case .pop: scale *= max(0.01, eBack(p)); alpha *= min(1, p * 2)
            case .zoom: scale *= 0.6 + 0.4 * eOut(p); alpha *= p
            case .slideUp: dy -= (1 - eOut(p)) * R.height * 0.08; alpha *= p
            case .slideDown: dy += (1 - eOut(p)) * R.height * 0.08; alpha *= p
            case .slideLeft: dx += (1 - eOut(p)) * R.width * 0.1; alpha *= p
            case .blur: blur += (1 - p) * 30 * R.height / 1080; alpha *= p
            case .typewriter:
                if anim == s.animIn { text = String(text.prefix(Int((Double(text.count) * p).rounded(.up)))) } else { alpha *= p }
            }
        }
        guard alpha > 0.001, !text.isEmpty, var img = base(s, text: text, R: R) else { return nil }
        if blur > 0.1 { img = img.f("CIGaussianBlur", [kCIInputRadiusKey: blur]) }
        if scale != 1 || dx != 0 || dy != 0 {
            img = img.transformed(by: CGAffineTransform(translationX: -R.midX, y: -R.midY).concatenating(.init(scaleX: scale, y: scale)).concatenating(.init(translationX: R.midX + dx, y: R.midY + dy)))
        }
        return img.alpha(alpha)
    }

    /// Yazının kare içindeki görünür boyutu (piksel), kutu dahil; önizlemede yakalama/hizalama için.
    public static func measure(_ s: TextStyle, frame R: CGSize) -> CGSize {
        let fontSize = max(4, s.size * R.height)
        let font = CTFontCreateWithName(s.font as CFString, fontSize, nil)
        var lh = CGFloat(s.lineSpacing)
        let settings = [CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: &lh)]
        let a: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): CTParagraphStyleCreate(settings, settings.count),
            NSAttributedString.Key(kCTKernAttributeName as String): s.tracking * fontSize / 100,
        ]
        let fs = CTFramesetterCreateWithAttributedString(NSAttributedString(string: s.text.isEmpty ? " " : s.text, attributes: a))
        var size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: R.width * 0.95, height: .greatestFiniteMagnitude), nil)
        if s.box { size.width += fontSize * 0.6; size.height += fontSize * 0.36 }
        return size
    }

    /// Yazıyı karenin ortasına yerleşmiş, şeffaf zeminli görüntü olarak üretir.
    static func base(_ s: TextStyle, text: String, R: CGRect) -> CIImage? {
        let key = "\(s.hashValue)|\(text)|\(Int(R.width))x\(Int(R.height))"
        lock.lock(); if let c = cache[key] { lock.unlock(); return c }; lock.unlock()
        let fontSize = max(4, s.size * R.height)
        let font = CTFontCreateWithName(s.font as CFString, fontSize, nil)
        var align: CTTextAlignment = s.align == .left ? .left : s.align == .right ? .right : .center
        var lh = CGFloat(s.lineSpacing)
        let settings = [CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: &align),
                        CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: &lh)]
        let para = CTParagraphStyleCreate(settings, settings.count)
        func attr(stroke: Bool) -> NSAttributedString {
            var a: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
                NSAttributedString.Key(kCTKernAttributeName as String): s.tracking * fontSize / 100,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): s.color.cgColor,
            ]
            if stroke {
                a[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = s.strokeWidth * 100 / 3
                a[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = s.strokeColor.cgColor
            }
            return NSAttributedString(string: text, attributes: a)
        }
        let fs = CTFramesetterCreateWithAttributedString(attr(stroke: false))
        let maxW = R.width * 0.95
        let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: maxW, height: .greatestFiniteMagnitude), nil)
        let pad = fontSize * 0.6 + s.shadowBlur * fontSize
        let w = Int(ceil(size.width + pad * 2)), h = Int(ceil(size.height + pad * 2))
        guard w > 0, h > 0, let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let textRect = CGRect(x: pad, y: pad, width: ceil(size.width) + 1, height: ceil(size.height) + 1)
        if s.box {
            let bp = fontSize * 0.3
            cg.setFillColor(s.boxColor.cgColor)
            cg.addPath(CGPath(roundedRect: textRect.insetBy(dx: -bp, dy: -bp * 0.6), cornerWidth: fontSize * 0.15, cornerHeight: fontSize * 0.15, transform: nil))
            cg.fillPath()
        }
        let path = CGPath(rect: textRect, transform: nil)
        if s.shadow {
            cg.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.04), blur: s.shadowBlur * fontSize, color: s.shadowColor.cgColor)
        }
        if s.strokeWidth > 0 {
            let sfs = CTFramesetterCreateWithAttributedString(attr(stroke: true))
            CTFrameDraw(CTFramesetterCreateFrame(sfs, CFRange(location: 0, length: 0), path, nil), cg)
            cg.setShadow(offset: .zero, blur: 0, color: nil)
        }
        CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), path, nil), cg)
        guard let out = cg.makeImage() else { return nil }
        let img = CIImage(cgImage: out).transformed(by: .init(translationX: R.midX - Double(w) / 2, y: R.midY - Double(h) / 2))
        lock.lock(); cache[key] = img; if cache.count > 300 { cache.removeAll() }; lock.unlock()
        return img
    }
}
