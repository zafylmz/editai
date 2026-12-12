import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

public enum EffectCategory: String, CaseIterable, Sendable {
    case color = "Renk düzeltme"
    case lut = "Sinematik LUT'lar"
    case blur = "Bulanıklık ve keskinlik"
    case stylize = "Stilize"
    case light = "Işık ve doku"
    case distort = "Bozulma"
    case keying = "Anahtarlama ve maske"
    case overlay = "Bindirme (PIP)"
    case ai = "Yapay zekâ"
}

public struct ParamDef: Sendable {
    public let key: String, label: String
    public let min: Double, max: Double, def: Double
    public let unit: String
    /// Ayrık seçenekler; değer seçeneğin indeksidir.
    public let options: [String]?
    public init(_ key: String, _ label: String, _ min: Double, _ max: Double, _ def: Double, _ unit: String = "", options: [String]? = nil) {
        self.key = key; self.label = label; self.min = min; self.max = max; self.def = def; self.unit = unit; self.options = options
    }
    public var isToggle: Bool { options == nil && min == 0 && max == 1 && unit == "bool" }
}

public struct ColorDef: Sendable {
    public let key: String, label: String, def: RGBA
    public init(_ key: String, _ label: String, _ def: RGBA) { self.key = key; self.label = label; self.def = def }
}

public struct EffectContext {
    /// Çıktı karesinin dikdörtgeni (önizleme ölçeğinde).
    public let rect: CGRect
    /// Piksel cinsinden değerlerin 1080p'ye göre ölçeği.
    public let px: Double
    /// Zaman çizelgesi zamanı ve klibe göre yerel zaman.
    public let time: Double
    public let local: Double
    public let fps: Double
    public var frame: Int { Int((time * fps).rounded()) }
}

public struct EffectParams {
    let inst: EffectInstance
    let def: EffectDef
    let local: Double
    public func v(_ k: String) -> Double {
        if let a = inst.params[k] { return a.at(local) }
        return def.params.first { $0.key == k }?.def ?? 0
    }
    public func i(_ k: String) -> Int { Int(v(k).rounded()) }
    public func c(_ k: String) -> RGBA { inst.colors[k] ?? def.colors.first { $0.key == k }?.def ?? .white }
    public var file: URL? { inst.file }
}

public final class EffectDef: @unchecked Sendable {
    public let id: String, name: String
    public let category: EffectCategory
    public let params: [ParamDef]
    public let colors: [ColorDef]
    public let usesFile: Bool
    public let cropsToInput: Bool
    let apply: (CIImage, EffectParams, EffectContext) -> CIImage
    init(_ id: String, _ name: String, _ cat: EffectCategory, _ params: [ParamDef] = [], colors: [ColorDef] = [], usesFile: Bool = false, cropsToInput: Bool = true,
         _ apply: @escaping (CIImage, EffectParams, EffectContext) -> CIImage) {
        self.id = id; self.name = name; self.category = cat; self.params = params; self.colors = colors; self.usesFile = usesFile; self.cropsToInput = cropsToInput; self.apply = apply
    }
}

extension CIImage {
    func f(_ name: String, _ p: [String: Any] = [:]) -> CIImage { applyingFilter(name, parameters: p) }
    /// Kenarları koyulaştırmadan bulanıklaştırmak için.
    func clampedFilter(_ name: String, _ p: [String: Any]) -> CIImage {
        let e = extent
        return e.isInfinite ? f(name, p) : clampedToExtent().f(name, p).cropped(to: e)
    }
    func mix(with other: CIImage, amount: Double) -> CIImage {
        if amount >= 1 { return other }
        if amount <= 0 { return self }
        return f("CIDissolveTransition", [kCIInputTargetImageKey: other, kCIInputTimeKey: amount])
    }
    func alpha(_ a: Double) -> CIImage {
        if a >= 0.999 { return self }
        let clear = CIImage(color: .clear).cropped(to: extent)
        return clear.f("CIDissolveTransition", [kCIInputTargetImageKey: self, kCIInputTimeKey: max(0, a)])
    }
}

public extension RGBA { var ci: CIColor { CIColor(red: r, green: g, blue: b, alpha: a, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? CIColor(red: r, green: g, blue: b, alpha: a) } }

// MARK: - Color cube helpers

final class CubeCache: @unchecked Sendable {
    static let shared = CubeCache()
    private var cache: [String: Data] = [:]
    private var order: [String] = []
    private let lock = NSLock()
    func data(_ key: String, size: Int, _ fn: (Double, Double, Double) -> (Double, Double, Double, Double)) -> Data {
        lock.lock(); if let d = cache[key] { lock.unlock(); return d }; lock.unlock()
        var a = [Float](repeating: 0, count: size * size * size * 4)
        let n = Double(size - 1)
        var o = 0
        for bi in 0..<size { for gi in 0..<size { for ri in 0..<size {
            let (r, g, b, al) = fn(Double(ri) / n, Double(gi) / n, Double(bi) / n)
            let aa = min(1, max(0, al))
            a[o] = Float(min(1, max(0, r)) * aa); a[o + 1] = Float(min(1, max(0, g)) * aa); a[o + 2] = Float(min(1, max(0, b)) * aa); a[o + 3] = Float(aa)
            o += 4
        } } }
        let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); cache[key] = d; order.append(key); if order.count > 64 { cache[order.removeFirst()] = nil }; lock.unlock()
        return d
    }
}

func cube(_ img: CIImage, key: String, size: Int = 40, _ fn: (Double, Double, Double) -> (Double, Double, Double, Double)) -> CIImage {
    let d = CubeCache.shared.data(key, size: size, fn)
    return img.f("CIColorCubeWithColorSpace", ["inputCubeDimension": size, "inputCubeData": d, "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!])
}

final class LUTCache: @unchecked Sendable {
    static let shared = LUTCache()
    private var cache: [URL: (Int, Data)] = [:]
    private let lock = NSLock()
    func load(_ url: URL) -> (Int, Data)? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[url] { return c }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var size = 0; var vals: [Float] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN") { continue }
            if line.hasPrefix("LUT_3D_SIZE") { size = Int(line.split(separator: " ").last ?? "") ?? 0; continue }
            if line.hasPrefix("LUT_1D_SIZE") { return nil }
            let p = line.split(separator: " ").compactMap { Float($0) }
            if p.count == 3 { vals += [p[0], p[1], p[2], 1] }
        }
        guard size > 1, vals.count == size * size * size * 4 else { return nil }
        let d = vals.withUnsafeBufferPointer { Data(buffer: $0) }
        cache[url] = (size, d)
        return (size, d)
    }
}

@inline(__always) func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - e0) / max(1e-6, e1 - e0))); return t * t * (3 - 2 * t)
}
@inline(__always) func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
func rgb2hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
    var h = 0.0
    if d > 1e-6 {
        if mx == r { h = (g - b) / d } else if mx == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
        h /= 6; if h < 0 { h += 1 }
    }
    return (h, mx > 0 ? d / mx : 0, mx)
}
func hsv2rgb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
    let i = floor(h * 6), f = h * 6 - i, p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
    switch Int(i) % 6 { case 0: return (v, t, p); case 1: return (q, v, p); case 2: return (p, v, t); case 3: return (p, q, v); case 4: return (t, p, v); default: return (v, p, q) }
}
func hueDist(_ a: Double, _ b: Double) -> Double { let d = abs(a - b); return min(d, 1 - d) }

/// Dört kontrol noktalı yumuşak eğri (0, p1, p2, p3, 1 değerleri x = 0, .25, .5, .75, 1 için).
func curve(_ x: Double, _ p: [Double]) -> Double {
    let xs = [0, 0.25, 0.5, 0.75, 1.0]
    let i = min(3, max(0, Int(x * 4)))
    let t = (x - xs[i]) * 4
    let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(4, i + 2)]
    let t2 = t * t, t3 = t2 * t
    return 0.5 * ((2 * p1) + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
}

// Deterministic pseudo random
@inline(__always) func hash(_ n: Int) -> Double {
    var x = UInt64(truncatingIfNeeded: n &* 2654435761 &+ 1013904223)
    x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
    return Double(x % 100000) / 100000
}
func noise1(_ t: Double, _ seed: Int) -> Double {
    sin(t * 1.3 + hash(seed) * 6.28) * 0.5 + sin(t * 2.7 + hash(seed + 1) * 6.28) * 0.3 + sin(t * 5.1 + hash(seed + 2) * 6.28) * 0.2
}

// MARK: - Registry

public enum EffectRegistry {
    public static func def(_ id: String) -> EffectDef? { byID[id] }
    public static func make(_ id: String) -> EffectInstance {
        var e = EffectInstance(type: id)
        if let d = byID[id] { for p in d.params { e.params[p.key] = Anim(p.def) }; for c in d.colors { e.colors[c.key] = c.def } }
        return e
    }
    static let byID: [String: EffectDef] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static let all: [EffectDef] = colorEffects + CineLUTs.effects + blurEffects + stylizeEffects + lightEffects + distortEffects + keyingEffects + overlayEffects + aiEffects

    // MARK: Renk
    static let colorEffects: [EffectDef] = [
        EffectDef("basic", "Temel düzeltme", .color, [
            ParamDef("exposure", "Pozlama", -3, 3, 0, " EV"), ParamDef("contrast", "Kontrast", -100, 100, 0),
            ParamDef("highlights", "Parlak alanlar", -100, 100, 0), ParamDef("shadows", "Gölgeler", -100, 100, 0),
            ParamDef("whites", "Beyazlar", -100, 100, 0), ParamDef("blacks", "Siyahlar", -100, 100, 0),
            ParamDef("temp", "Sıcaklık", -100, 100, 0), ParamDef("tint", "Renk tonu", -100, 100, 0),
            ParamDef("vibrance", "Canlılık", -100, 100, 0), ParamDef("saturation", "Doygunluk", 0, 200, 100, "%"),
        ]) { img, p, _ in
            let ex = pow(2, p.v("exposure")), con = p.v("contrast") / 100, hi = p.v("highlights") / 100, sh = p.v("shadows") / 100
            let wh = p.v("whites") / 100, bl = p.v("blacks") / 100, te = p.v("temp") / 100, ti = p.v("tint") / 100
            let vib = p.v("vibrance") / 100, sat = p.v("saturation") / 100
            let key = "basic|\(ex)|\(con)|\(hi)|\(sh)|\(wh)|\(bl)|\(te)|\(ti)|\(vib)|\(sat)"
            return cube(img, key: key) { r0, g0, b0 in
                func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
                func enc(_ x: Double) -> Double { let x = max(0, x); return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
                var r = enc(lin(r0) * ex * (1 + 0.12 * te)), g = enc(lin(g0) * ex * (1 - 0.1 * ti)), b = enc(lin(b0) * ex * (1 - 0.12 * te))
                func tone(_ x: Double) -> Double {
                    var y = x
                    y += bl * 0.25 * pow(1 - y, 4); y += wh * 0.25 * pow(y, 4)
                    y += sh * 0.35 * pow(1 - y, 2) * y * 2; y += hi * 0.35 * y * y * (1 - y) * 2
                    y = 0.5 + (y - 0.5) * (1 + con)
                    return y
                }
                r = tone(r); g = tone(g); b = tone(b)
                let l = luma(r, g, b)
                let s = max(r, g, b) - min(r, g, b)
                let k = sat * (1 + vib * (1 - s) * 1.2)
                return (l + (r - l) * k, l + (g - l) * k, l + (b - l) * k, 1)
            }
        },
        EffectDef("colorBalance", "Renk tekerlekleri (gölge / orta / parlak)", .color, [
            ParamDef("sa", "Gölge yoğunluğu", 0, 1, 0.5), ParamDef("ma", "Orta ton yoğunluğu", 0, 1, 0.5), ParamDef("ha", "Parlak yoğunluğu", 0, 1, 0.5),
        ], colors: [ColorDef("s", "Gölge rengi", RGBA(0.5, 0.5, 0.5)), ColorDef("m", "Orta ton rengi", RGBA(0.5, 0.5, 0.5)), ColorDef("h", "Parlak rengi", RGBA(0.5, 0.5, 0.5))]) { img, p, _ in
            let s = p.c("s"), m = p.c("m"), h = p.c("h"), sa = p.v("sa"), ma = p.v("ma"), ha = p.v("ha")
            return cube(img, key: "cb|\(s)|\(m)|\(h)|\(sa)|\(ma)|\(ha)") { r, g, b in
                let l = luma(r, g, b), ws = pow(1 - l, 2), wh = l * l, wm = max(0, 1 - ws - wh)
                func adj(_ x: Double, _ cs: Double, _ cm: Double, _ ch: Double) -> Double { x + (cs - 0.5) * ws * sa + (cm - 0.5) * wm * ma + (ch - 0.5) * wh * ha }
                return (adj(r, s.r, m.r, h.r), adj(g, s.g, m.g, h.g), adj(b, s.b, m.b, h.b), 1)
            }
        },
        EffectDef("curves", "Eğriler (RGB)", .color, [
            ParamDef("m1", "Ana ¼", 0, 1, 0.25), ParamDef("m2", "Ana ½", 0, 1, 0.5), ParamDef("m3", "Ana ¾", 0, 1, 0.75),
            ParamDef("r2", "Kırmızı ½", 0, 1, 0.5), ParamDef("g2", "Yeşil ½", 0, 1, 0.5), ParamDef("b2", "Mavi ½", 0, 1, 0.5),
            ParamDef("lo", "Siyah noktası", 0, 0.5, 0), ParamDef("hi", "Beyaz noktası", 0.5, 1, 1),
        ]) { img, p, _ in
            let m = [p.v("lo"), p.v("m1"), p.v("m2"), p.v("m3"), p.v("hi")]
            let rr = p.v("r2"), gg = p.v("g2"), bb = p.v("b2")
            return cube(img, key: "curves|\(m)|\(rr)|\(gg)|\(bb)") { r, g, b in
                func ch(_ x: Double, _ mid: Double) -> Double { let y = curve(x, m); return curve(min(1, max(0, y)), [0, mid / 2, mid, (1 + mid) / 2, 1]) }
                return (ch(r, rr), ch(g, gg), ch(b, bb), 1)
            }
        },
        EffectDef("hsl", "Seçici renk (HSL)", .color, [
            ParamDef("hue", "Hedef ton", 0, 360, 120, "°"), ParamDef("range", "Aralık", 5, 180, 40, "°"),
            ParamDef("shift", "Ton kaydır", -180, 180, 0, "°"), ParamDef("sat", "Doygunluk", -100, 100, 0), ParamDef("lum", "Parlaklık", -100, 100, 0),
        ]) { img, p, _ in
            let hue = p.v("hue") / 360, rng = p.v("range") / 360, sh = p.v("shift") / 360, sa = p.v("sat") / 100, lu = p.v("lum") / 100
            return cube(img, key: "hsl|\(hue)|\(rng)|\(sh)|\(sa)|\(lu)") { r, g, b in
                var (h, s, v) = rgb2hsv(r, g, b)
                let w = (1 - smooth(rng * 0.5, rng, hueDist(h, hue))) * smooth(0.05, 0.2, s)
                h = (h + sh * w).truncatingRemainder(dividingBy: 1); if h < 0 { h += 1 }
                s = min(1, max(0, s * (1 + sa * w))); v = min(1, max(0, v * (1 + lu * w)))
                let o = hsv2rgb(h, s, v); return (o.0, o.1, o.2, 1)
            }
        },
        EffectDef("lut", "LUT uygula (.cube)", .color, [ParamDef("amount", "Yoğunluk", 0, 100, 100, "%")], usesFile: true) { img, p, _ in
            guard let url = p.file, let (n, d) = LUTCache.shared.load(url) else { return img }
            let out = img.f("CIColorCubeWithColorSpace", ["inputCubeDimension": n, "inputCubeData": d, "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!])
            return img.mix(with: out, amount: p.v("amount") / 100)
        },
        EffectDef("levels", "Seviyeler", .color, [ParamDef("inB", "Giriş siyahı", 0, 0.5, 0), ParamDef("inW", "Giriş beyazı", 0.5, 1, 1), ParamDef("gamma", "Gama", 0.2, 3, 1), ParamDef("outB", "Çıkış siyahı", 0, 0.5, 0), ParamDef("outW", "Çıkış beyazı", 0.5, 1, 1)]) { img, p, _ in
            let a = p.v("inB"), b = p.v("inW"), gm = p.v("gamma"), c = p.v("outB"), d = p.v("outW")
            return cube(img, key: "lv|\(a)|\(b)|\(gm)|\(c)|\(d)") { r, g, bb in
                func f(_ x: Double) -> Double { c + (d - c) * pow(min(1, max(0, (x - a) / max(0.001, b - a))), 1 / gm) }
                return (f(r), f(g), f(bb), 1)
            }
        },
        EffectDef("hue", "Ton döndür", .color, [ParamDef("angle", "Açı", -180, 180, 0, "°")]) { img, p, _ in img.f("CIHueAdjust", [kCIInputAngleKey: p.v("angle") * .pi / 180]) },
        EffectDef("bw", "Siyah-beyaz", .color, [ParamDef("style", "Stil", 0, 3, 0, options: ["Nötr", "Noir", "Tonal", "Yüksek kontrast"]), ParamDef("amount", "Yoğunluk", 0, 100, 100, "%")]) { img, p, _ in
            let o: CIImage
            switch p.i("style") {
            case 1: o = img.f("CIPhotoEffectNoir"); case 2: o = img.f("CIPhotoEffectTonal")
            case 3: o = img.f("CIColorControls", [kCIInputSaturationKey: 0, kCIInputContrastKey: 1.5])
            default: o = img.f("CIPhotoEffectMono")
            }
            return img.mix(with: o, amount: p.v("amount") / 100)
        },
        EffectDef("sepia", "Sepya", .color, [ParamDef("amount", "Yoğunluk", 0, 1, 0.8)]) { img, p, _ in img.f("CISepiaTone", [kCIInputIntensityKey: p.v("amount")]) },
        EffectDef("monochrome", "Tek renk", .color, [ParamDef("amount", "Yoğunluk", 0, 1, 1)], colors: [ColorDef("c", "Renk", RGBA(0.2, 0.5, 1))]) { img, p, _ in
            img.f("CIColorMonochrome", [kCIInputColorKey: p.c("c").ci, kCIInputIntensityKey: p.v("amount")])
        },
        EffectDef("duotone", "İki renk (duotone)", .color, [ParamDef("amount", "Yoğunluk", 0, 100, 100, "%")], colors: [ColorDef("a", "Gölge rengi", RGBA(0.1, 0.05, 0.35)), ColorDef("b", "Parlak rengi", RGBA(1, 0.6, 0.3))]) { img, p, _ in
            let a = p.c("a"), b = p.c("b")
            let o = img.f("CIFalseColor", ["inputColor0": a.ci, "inputColor1": b.ci])
            return img.mix(with: o, amount: p.v("amount") / 100)
        },
        EffectDef("filmLook", "Film görünümü", .color, [ParamDef("style", "Stil", 0, 5, 0, options: ["Chrome", "Solgun", "Anlık", "İşlenmiş", "Aktarım", "Siyah çekim"]), ParamDef("amount", "Yoğunluk", 0, 100, 100, "%")]) { img, p, _ in
            let names = ["CIPhotoEffectChrome", "CIPhotoEffectFade", "CIPhotoEffectInstant", "CIPhotoEffectProcess", "CIPhotoEffectTransfer", "CIPhotoEffectNoir"]
            return img.mix(with: img.f(names[min(5, max(0, p.i("style")))]), amount: p.v("amount") / 100)
        },
        EffectDef("invert", "Renkleri ters çevir", .color) { img, _, _ in img.f("CIColorInvert") },
        EffectDef("posterize", "Posterize", .color, [ParamDef("levels", "Seviye", 2, 30, 6)]) { img, p, _ in img.f("CIColorPosterize", ["inputLevels": p.v("levels")]) },
        EffectDef("gamma", "Gama", .color, [ParamDef("power", "Üs", 0.2, 3, 1)]) { img, p, _ in img.f("CIGammaAdjust", ["inputPower": p.v("power")]) },
    ]

    // MARK: Bulanıklık
    static let blurEffects: [EffectDef] = [
        EffectDef("gaussian", "Gauss bulanıklığı", .blur, [ParamDef("radius", "Yarıçap", 0, 100, 10, " px")]) { img, p, c in img.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: p.v("radius") * c.px]) },
        EffectDef("box", "Kutu bulanıklığı", .blur, [ParamDef("radius", "Yarıçap", 1, 100, 10, " px")]) { img, p, c in img.clampedFilter("CIBoxBlur", [kCIInputRadiusKey: p.v("radius") * c.px]) },
        EffectDef("motionBlur", "Hareket bulanıklığı", .blur, [ParamDef("radius", "Uzunluk", 0, 100, 20, " px"), ParamDef("angle", "Açı", -180, 180, 0, "°")]) { img, p, c in
            img.clampedFilter("CIMotionBlur", [kCIInputRadiusKey: p.v("radius") * c.px, kCIInputAngleKey: p.v("angle") * .pi / 180])
        },
        EffectDef("zoomBlur", "Yakınlaştırma bulanıklığı", .blur, [ParamDef("amount", "Miktar", 0, 100, 20), ParamDef("x", "Merkez X", 0, 1, 0.5), ParamDef("y", "Merkez Y", 0, 1, 0.5)]) { img, p, c in
            img.clampedFilter("CIZoomBlur", [kCIInputCenterKey: CIVector(x: c.rect.width * p.v("x"), y: c.rect.height * (1 - p.v("y"))), kCIInputAmountKey: p.v("amount") * c.px])
        },
        EffectDef("discBlur", "Disk bulanıklığı", .blur, [ParamDef("radius", "Yarıçap", 0, 60, 8, " px")]) { img, p, c in img.clampedFilter("CIDiscBlur", [kCIInputRadiusKey: p.v("radius") * c.px]) },
        EffectDef("bokeh", "Bokeh (alan derinliği)", .blur, [ParamDef("radius", "Yarıçap", 0, 60, 15, " px"), ParamDef("ring", "Halka", 0, 1, 0.3), ParamDef("soft", "Yumuşaklık", 0, 10, 1)]) { img, p, c in
            img.clampedFilter("CIBokehBlur", [kCIInputRadiusKey: p.v("radius") * c.px, "inputRingAmount": p.v("ring"), "inputRingSize": 0.1, "inputSoftness": p.v("soft")])
        },
        EffectDef("tiltShift", "Tilt-shift (minyatür)", .blur, [ParamDef("radius", "Bulanıklık", 0, 40, 12, " px"), ParamDef("center", "Odak çizgisi", 0, 1, 0.55), ParamDef("width", "Odak genişliği", 0.02, 0.6, 0.15)]) { img, p, c in
            let blurred = img.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: p.v("radius") * c.px])
            let H = c.rect.height, y = H * (1 - p.v("center")), w = H * p.v("width")
            let g1 = CIImage.empty().f("CILinearGradient", ["inputPoint0": CIVector(x: 0, y: y + w), "inputPoint1": CIVector(x: 0, y: y + w * 2.5), "inputColor0": CIColor.black, "inputColor1": CIColor.white])
            let g2 = CIImage.empty().f("CILinearGradient", ["inputPoint0": CIVector(x: 0, y: y - w), "inputPoint1": CIVector(x: 0, y: y - w * 2.5), "inputColor0": CIColor.black, "inputColor1": CIColor.white])
            let mask = g1.f("CIAdditionCompositing", [kCIInputBackgroundImageKey: g2]).cropped(to: c.rect)
            return blurred.f("CIBlendWithMask", [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mask])
        },
        EffectDef("sharpen", "Keskinleştir", .blur, [ParamDef("amount", "Miktar", 0, 3, 0.6), ParamDef("radius", "Yarıçap", 0, 10, 1.7, " px")]) { img, p, c in
            img.f("CISharpenLuminance", [kCIInputSharpnessKey: p.v("amount"), kCIInputRadiusKey: p.v("radius") * c.px])
        },
        EffectDef("unsharp", "Netlik (keskin olmayan maske)", .blur, [ParamDef("amount", "Miktar", 0, 3, 0.5), ParamDef("radius", "Yarıçap", 0, 20, 2.5, " px")]) { img, p, c in
            img.clampedFilter("CIUnsharpMask", [kCIInputIntensityKey: p.v("amount"), kCIInputRadiusKey: p.v("radius") * c.px])
        },
        EffectDef("denoise", "Gürültü azaltma", .blur, [ParamDef("level", "Seviye", 0, 0.1, 0.02), ParamDef("sharp", "Keskinlik", 0, 2, 0.4)]) { img, p, _ in
            img.f("CINoiseReduction", ["inputNoiseLevel": p.v("level"), kCIInputSharpnessKey: p.v("sharp")])
        },
        EffectDef("pixelate", "Mozaik (pikselleştir)", .blur, [ParamDef("size", "Blok boyutu", 2, 120, 20, " px")]) { img, p, c in
            img.clampedFilter("CIPixellate", [kCIInputScaleKey: p.v("size") * c.px, kCIInputCenterKey: CIVector(x: 0, y: 0)])
        },
        EffectDef("crystallize", "Kristalize", .blur, [ParamDef("radius", "Yarıçap", 2, 100, 20, " px")]) { img, p, c in img.clampedFilter("CICrystallize", [kCIInputRadiusKey: p.v("radius") * c.px]) },
    ]

    // MARK: Stilize
    static let stylizeEffects: [EffectDef] = [
        EffectDef("vignette", "Vinyet", .stylize, [ParamDef("amount", "Yoğunluk", 0, 1, 0.5), ParamDef("radius", "Yarıçap", 0.2, 1.5, 0.8), ParamDef("falloff", "Yumuşaklık", 0, 1, 0.5)]) { img, p, c in
            img.f("CIVignetteEffect", [kCIInputCenterKey: CIVector(x: c.rect.midX, y: c.rect.midY), kCIInputRadiusKey: hypot(c.rect.width, c.rect.height) / 2 * p.v("radius"), kCIInputIntensityKey: p.v("amount"), "inputFalloff": p.v("falloff")])
        },
        EffectDef("letterbox", "Sinematik bantlar", .stylize, [ParamDef("ratio", "Oran", 0, 3, 0, options: ["2.39:1", "2.00:1", "1.85:1", "4:3"]), ParamDef("opacity", "Opaklık", 0, 1, 1)]) { img, p, c in
            let ratios = [2.39, 2.0, 1.85, 4.0 / 3.0], r = ratios[min(3, max(0, p.i("ratio")))]
            let R = c.rect, bar = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: p.v("opacity")))
            var out = img
            if R.width / R.height < r {
                let h = (R.height - R.width / r) / 2
                out = bar.cropped(to: CGRect(x: R.minX, y: R.minY, width: R.width, height: h)).composited(over: out)
                out = bar.cropped(to: CGRect(x: R.minX, y: R.maxY - h, width: R.width, height: h)).composited(over: out)
            } else {
                let w = (R.width - R.height * r) / 2
                out = bar.cropped(to: CGRect(x: R.minX, y: R.minY, width: w, height: R.height)).composited(over: out)
                out = bar.cropped(to: CGRect(x: R.maxX - w, y: R.minY, width: w, height: R.height)).composited(over: out)
            }
            return out
        },
        EffectDef("chromatic", "Kromatik sapma", .stylize, [ParamDef("amount", "Kayma", 0, 40, 6, " px"), ParamDef("angle", "Açı", -180, 180, 0, "°")]) { img, p, c in
            let d = p.v("amount") * c.px, a = p.v("angle") * .pi / 180, dx = cos(a) * d, dy = sin(a) * d
            let z = CIVector(x: 0, y: 0, z: 0, w: 0)
            let r = img.f("CIColorMatrix", ["inputGVector": z, "inputBVector": z]).transformed(by: .init(translationX: dx, y: dy))
            let g = img.f("CIColorMatrix", ["inputRVector": z, "inputBVector": z])
            let b = img.f("CIColorMatrix", ["inputRVector": z, "inputGVector": z]).transformed(by: .init(translationX: -dx, y: -dy))
            return r.f("CIMaximumCompositing", [kCIInputBackgroundImageKey: g]).f("CIMaximumCompositing", [kCIInputBackgroundImageKey: b])
        },
        EffectDef("glitch", "Glitch", .stylize, [ParamDef("amount", "Yoğunluk", 0, 1, 0.5), ParamDef("bands", "Bant sayısı", 1, 20, 6), ParamDef("speed", "Hız", 1, 30, 12)]) { img, p, c in
            let amt = p.v("amount"), step = Int(c.time * p.v("speed")), R = c.rect
            guard amt > 0 else { return img }
            var out = EffectRegistry.def("chromatic")!.apply(img, EffectParams(inst: EffectRegistry.make("chromatic"), def: EffectRegistry.def("chromatic")!, local: 0), c)
            for i in 0..<Int(p.v("bands")) where hash(step * 31 + i) < amt {
                let y = R.minY + hash(step * 17 + i * 3) * R.height, h = (0.01 + hash(step * 13 + i) * 0.08) * R.height
                let dx = (hash(step * 7 + i * 5) - 0.5) * R.width * 0.15 * amt
                let band = out.cropped(to: CGRect(x: R.minX, y: y, width: R.width, height: h)).transformed(by: .init(translationX: dx, y: 0))
                out = band.composited(over: out)
            }
            return out
        },
        EffectDef("vhs", "VHS / eski kaset", .stylize, [ParamDef("amount", "Yoğunluk", 0, 1, 0.7)]) { img, p, c in
            let a = p.v("amount"), R = c.rect
            var out = img.f("CIColorControls", [kCIInputSaturationKey: 1 - 0.35 * a, kCIInputContrastKey: 1 - 0.1 * a]).clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: 1.2 * c.px * a])
            let z = CIVector(x: 0, y: 0, z: 0, w: 0), d = 3 * c.px * a
            let r = out.f("CIColorMatrix", ["inputGVector": z, "inputBVector": z]).transformed(by: .init(translationX: d, y: 0))
            out = r.f("CIMaximumCompositing", [kCIInputBackgroundImageKey: out.f("CIColorMatrix", ["inputRVector": z])])
            let lines = CIImage.empty().f("CIStripesGenerator", ["inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0.18 * a), "inputColor1": CIColor.clear, "inputWidth": max(1, 2 * c.px), "inputSharpness": 1])
                .transformed(by: .init(rotationAngle: .pi / 2)).cropped(to: R)
            out = lines.composited(over: out)
            let jitter = (hash(c.frame) - 0.5) * 4 * c.px * a
            return out.transformed(by: .init(translationX: jitter, y: 0))
        },
        EffectDef("comic", "Çizgi roman", .stylize) { img, _, _ in img.f("CIComicEffect") },
        EffectDef("edges", "Kenar algılama", .stylize, [ParamDef("amount", "Yoğunluk", 0, 20, 5)]) { img, p, _ in img.f("CIEdges", [kCIInputIntensityKey: p.v("amount")]) },
        EffectDef("neon", "Neon kenarlar", .stylize, [ParamDef("amount", "Yoğunluk", 0, 20, 8), ParamDef("glow", "Parıltı", 0, 40, 10, " px")]) { img, p, c in
            let e = img.f("CIEdges", [kCIInputIntensityKey: p.v("amount")])
            return e.f("CIBloom", [kCIInputRadiusKey: p.v("glow") * c.px, kCIInputIntensityKey: 1.2]).f("CIAdditionCompositing", [kCIInputBackgroundImageKey: e])
        },
        EffectDef("lineArt", "Çizim (karakalem)", .stylize, [ParamDef("edge", "Kenar", 0, 200, 50), ParamDef("threshold", "Eşik", 0, 1, 0.1)]) { img, p, _ in
            let lines = img.f("CILineOverlay", ["inputEdgeIntensity": p.v("edge"), "inputThreshold": p.v("threshold")])
            return lines.composited(over: CIImage(color: .white).cropped(to: img.extent))
        },
        EffectDef("halftone", "Yarım ton (noktalar)", .stylize, [ParamDef("width", "Nokta boyutu", 2, 50, 8, " px"), ParamDef("angle", "Açı", 0, 90, 45, "°")]) { img, p, c in
            img.f("CIDotScreen", [kCIInputWidthKey: p.v("width") * c.px, kCIInputAngleKey: p.v("angle") * .pi / 180, kCIInputSharpnessKey: 0.7, kCIInputCenterKey: CIVector(x: 0, y: 0)])
        },
        EffectDef("emboss", "Kabartma", .stylize, [ParamDef("amount", "Yoğunluk", 0, 3, 1)]) { img, p, _ in
            let a = p.v("amount")
            return img.f("CIConvolution3X3", ["inputWeights": CIVector(values: [-2 * a, -a, 0, -a, 1, a, 0, a, 2 * a], count: 9), "inputBias": 0.5]).f("CIColorControls", [kCIInputSaturationKey: 0])
        },
        EffectDef("strobe", "Flaş / strobe", .stylize, [ParamDef("rate", "Sıklık", 1, 20, 4, " Hz"), ParamDef("amount", "Yoğunluk", 0, 1, 0.8)], colors: [ColorDef("c", "Renk", .white)]) { img, p, c in
            let on = sin(c.local * p.v("rate") * 2 * .pi) > 0.6
            guard on else { return img }
            return CIImage(color: p.c("c").ci).cropped(to: img.extent).alpha(p.v("amount")).composited(over: img)
        },
        EffectDef("scanlines", "Tarama çizgileri", .stylize, [ParamDef("width", "Çizgi kalınlığı", 1, 10, 2, " px"), ParamDef("opacity", "Opaklık", 0, 1, 0.25)]) { img, p, c in
            let lines = CIImage.empty().f("CIStripesGenerator", ["inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: p.v("opacity")), "inputColor1": CIColor.clear, "inputWidth": p.v("width") * c.px, "inputSharpness": 1])
                .transformed(by: .init(rotationAngle: .pi / 2)).cropped(to: img.extent)
            return lines.composited(over: img)
        },
    ]

    // MARK: Işık ve doku
    static let lightEffects: [EffectDef] = [
        EffectDef("grain", "Film greni", .light, [ParamDef("amount", "Yoğunluk", 0, 1, 0.12), ParamDef("size", "Tane boyutu", 1, 4, 1.2)]) { img, p, c in
            let a = p.v("amount"), s = p.v("size") * c.px
            let off = CGFloat(hash(c.frame) * 1000), off2 = CGFloat(hash(c.frame + 7) * 1000)
            let n = CIImage.empty().f("CIRandomGenerator").transformed(by: .init(translationX: off, y: off2)).transformed(by: .init(scaleX: s, y: s))
                .f("CIColorMatrix", ["inputRVector": CIVector(x: a, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: a, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: a, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0.5 * (1 - a), y: 0.5 * (1 - a), z: 0.5 * (1 - a), w: 1)])
                .cropped(to: img.extent)
            return n.f("CISoftLightBlendMode", [kCIInputBackgroundImageKey: img])
        },
        EffectDef("bloom", "Parıltı (bloom)", .light, [ParamDef("radius", "Yarıçap", 0, 60, 12, " px"), ParamDef("amount", "Yoğunluk", 0, 2, 0.6)]) { img, p, c in
            img.clampedFilter("CIBloom", [kCIInputRadiusKey: p.v("radius") * c.px, kCIInputIntensityKey: p.v("amount")])
        },
        EffectDef("gloom", "Kasvet (gloom)", .light, [ParamDef("radius", "Yarıçap", 0, 60, 12, " px"), ParamDef("amount", "Yoğunluk", 0, 1, 0.6)]) { img, p, c in
            img.clampedFilter("CIGloom", [kCIInputRadiusKey: p.v("radius") * c.px, kCIInputIntensityKey: p.v("amount")])
        },
        EffectDef("lightLeak", "Işık sızıntısı", .light, [ParamDef("amount", "Yoğunluk", 0, 1, 0.6), ParamDef("speed", "Hız", 0, 2, 0.4)], colors: [ColorDef("c", "Renk", RGBA(1, 0.45, 0.15))]) { img, p, c in
            let R = c.rect, t = c.local * p.v("speed")
            let cx = R.minX + R.width * (0.5 + 0.45 * sin(t * 1.1)), cy = R.minY + R.height * (0.5 + 0.4 * cos(t * 0.8))
            let col = p.c("c")
            let g = CIImage.empty().f("CIRadialGradient", [kCIInputCenterKey: CIVector(x: cx, y: cy), "inputRadius0": 0, "inputRadius1": max(R.width, R.height) * 0.6,
                                                        "inputColor0": CIColor(red: col.r, green: col.g, blue: col.b, alpha: p.v("amount")), "inputColor1": CIColor.clear]).cropped(to: R)
            return g.f("CIScreenBlendMode", [kCIInputBackgroundImageKey: img])
        },
        EffectDef("shake", "Kamera sarsıntısı", .light, [ParamDef("amount", "Şiddet", 0, 60, 12, " px"), ParamDef("speed", "Hız", 0.5, 10, 3), ParamDef("rot", "Dönme", 0, 5, 0.6, "°"), ParamDef("zoom", "Kenar gizleme", 1, 1.3, 1.06, "×")]) { img, p, c in
            let t = c.local * p.v("speed"), a = p.v("amount") * c.px
            let dx = noise1(t, 1) * a, dy = noise1(t, 9) * a, r = noise1(t, 17) * p.v("rot") * .pi / 180, z = p.v("zoom")
            let R = c.rect
            var tr = CGAffineTransform(translationX: -R.midX, y: -R.midY)
            tr = tr.concatenating(.init(scaleX: z, y: z)).concatenating(.init(rotationAngle: r)).concatenating(.init(translationX: R.midX + dx, y: R.midY + dy))
            return img.transformed(by: tr)
        },
    ]

    // MARK: Bozulma
    static let distortEffects: [EffectDef] = [
        EffectDef("bulge", "Şişirme / balık gözü", .distort, [ParamDef("scale", "Miktar", -1, 1, 0.5), ParamDef("radius", "Yarıçap", 0.05, 1.5, 0.5), ParamDef("x", "Merkez X", 0, 1, 0.5), ParamDef("y", "Merkez Y", 0, 1, 0.5)]) { img, p, c in
            img.clampedFilter("CIBumpDistortion", [kCIInputCenterKey: CIVector(x: c.rect.minX + c.rect.width * p.v("x"), y: c.rect.minY + c.rect.height * (1 - p.v("y"))), kCIInputRadiusKey: c.rect.height * p.v("radius"), kCIInputScaleKey: p.v("scale")])
        },
        EffectDef("pinch", "Sıkıştırma", .distort, [ParamDef("scale", "Miktar", 0, 2, 0.5), ParamDef("radius", "Yarıçap", 0.05, 1.5, 0.5)]) { img, p, c in
            img.clampedFilter("CIPinchDistortion", [kCIInputCenterKey: CIVector(x: c.rect.midX, y: c.rect.midY), kCIInputRadiusKey: c.rect.height * p.v("radius"), kCIInputScaleKey: p.v("scale")])
        },
        EffectDef("twirl", "Girdap", .distort, [ParamDef("angle", "Açı", -720, 720, 180, "°"), ParamDef("radius", "Yarıçap", 0.05, 1.5, 0.5)]) { img, p, c in
            img.clampedFilter("CITwirlDistortion", [kCIInputCenterKey: CIVector(x: c.rect.midX, y: c.rect.midY), kCIInputRadiusKey: c.rect.height * p.v("radius"), kCIInputAngleKey: p.v("angle") * .pi / 180])
        },
        EffectDef("glass", "Cam mercek", .distort, [ParamDef("radius", "Yarıçap", 0.05, 1, 0.25), ParamDef("refraction", "Kırılma", 0, 5, 1.7)]) { img, p, c in
            let r = c.rect.height * p.v("radius")
            return img.clampedFilter("CIGlassLozenge", ["inputPoint0": CIVector(x: c.rect.midX - r, y: c.rect.midY), "inputPoint1": CIVector(x: c.rect.midX + r, y: c.rect.midY), kCIInputRadiusKey: r, "inputRefraction": p.v("refraction")])
        },
        EffectDef("kaleido", "Kaleydoskop", .distort, [ParamDef("count", "Parça", 2, 24, 6), ParamDef("angle", "Açı", 0, 360, 0, "°")]) { img, p, c in
            img.clampedFilter("CIKaleidoscope", ["inputCount": p.v("count"), kCIInputCenterKey: CIVector(x: c.rect.midX, y: c.rect.midY), kCIInputAngleKey: p.v("angle") * .pi / 180])
        },
        EffectDef("mirror", "Ayna", .distort, [ParamDef("mode", "Yön", 0, 3, 0, options: ["Sol → sağ", "Sağ → sol", "Üst → alt", "Alt → üst"])]) { img, p, c in
            let R = c.rect
            switch p.i("mode") {
            case 1:
                let half = img.cropped(to: CGRect(x: R.midX, y: R.minY, width: R.width / 2, height: R.height))
                return half.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(.init(translationX: 2 * R.midX, y: 0))).composited(over: half)
            case 2:
                let half = img.cropped(to: CGRect(x: R.minX, y: R.midY, width: R.width, height: R.height / 2))
                return half.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(.init(translationX: 0, y: 2 * R.midY))).composited(over: half)
            case 3:
                let half = img.cropped(to: CGRect(x: R.minX, y: R.minY, width: R.width, height: R.height / 2))
                return half.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(.init(translationX: 0, y: 2 * R.midY))).composited(over: half)
            default:
                let half = img.cropped(to: CGRect(x: R.minX, y: R.minY, width: R.width / 2, height: R.height))
                return half.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(.init(translationX: 2 * R.midX, y: 0))).composited(over: half)
            }
        },
        EffectDef("multiscreen", "Çoklu ekran", .distort, [ParamDef("n", "Izgara", 2, 5, 2)]) { img, p, c in
            let n = max(2, p.i("n")), R = c.rect, s = 1 / Double(n)
            var out = CIImage.empty()
            for i in 0..<n { for j in 0..<n {
                let t = CGAffineTransform(translationX: -R.minX, y: -R.minY).concatenating(.init(scaleX: s, y: s)).concatenating(.init(translationX: R.minX + R.width * Double(i) * s, y: R.minY + R.height * Double(j) * s))
                out = img.transformed(by: t).composited(over: out)
            } }
            return out
        },
    ]

    // MARK: Anahtarlama
    static let keyingEffects: [EffectDef] = [
        EffectDef("chromaKey", "Krom anahtar (yeşil / mavi perde)", .keying, [ParamDef("tolerance", "Tolerans", 0, 0.5, 0.12), ParamDef("softness", "Yumuşaklık", 0, 0.3, 0.08), ParamDef("spill", "Taşma bastırma", 0, 1, 0.6), ParamDef("minSat", "Min. doygunluk", 0, 1, 0.2)],
                  colors: [ColorDef("key", "Anahtar rengi", RGBA(0.1, 0.8, 0.2))]) { img, p, _ in
            let k = p.c("key"), (kh, _, _) = rgb2hsv(k.r, k.g, k.b)
            let tol = p.v("tolerance"), soft = p.v("softness"), spill = p.v("spill"), ms = p.v("minSat")
            let dom = k.g >= k.r && k.g >= k.b ? 1 : (k.b >= k.r ? 2 : 0)
            return cube(img, key: "ck|\(k)|\(tol)|\(soft)|\(spill)|\(ms)", size: 48) { r, g, b in
                let (h, s, v) = rgb2hsv(r, g, b)
                let d = hueDist(h, kh) + (1 - smooth(ms * 0.5, ms + 0.05, s)) * 0.5 + (1 - smooth(0.05, 0.2, v)) * 0.5
                let a = smooth(tol, tol + soft, d)
                var c = [r, g, b]
                let others = dom == 0 ? max(g, b) : dom == 1 ? max(r, b) : max(r, g)
                if c[dom] > others { c[dom] = c[dom] - (c[dom] - others) * spill }
                return (c[0], c[1], c[2], a)
            }
        },
        EffectDef("lumaKey", "Parlaklık anahtarı", .keying, [ParamDef("threshold", "Eşik", 0, 1, 0.2), ParamDef("softness", "Yumuşaklık", 0, 0.5, 0.1), ParamDef("invert", "Ters çevir", 0, 1, 0, "bool")]) { img, p, _ in
            let th = p.v("threshold"), so = p.v("softness"), inv = p.v("invert") > 0.5
            return cube(img, key: "lk|\(th)|\(so)|\(inv)") { r, g, b in
                var a = smooth(th - so, th + so, luma(r, g, b)); if inv { a = 1 - a }
                return (r, g, b, a)
            }
        },
        EffectDef("mask", "Maske (şekil)", .keying, [ParamDef("shape", "Şekil", 0, 1, 1, options: ["Dikdörtgen", "Elips"]), ParamDef("x", "Merkez X", 0, 1, 0.5), ParamDef("y", "Merkez Y", 0, 1, 0.5),
                                                ParamDef("w", "Genişlik", 0.01, 1.5, 0.5), ParamDef("h", "Yükseklik", 0.01, 1.5, 0.5), ParamDef("feather", "Yumuşatma", 0, 200, 30, " px"), ParamDef("invert", "Ters çevir", 0, 1, 0, "bool")]) { img, p, c in
            let R = c.rect, cx = R.minX + R.width * p.v("x"), cy = R.minY + R.height * (1 - p.v("y"))
            let w = R.width * p.v("w"), h = R.height * p.v("h"), fe = p.v("feather") * c.px
            var mask: CIImage
            if p.i("shape") == 1 {
                let r = min(w, h) / 2
                mask = CIImage.empty().f("CIRadialGradient", [kCIInputCenterKey: CIVector(x: 0, y: 0), "inputRadius0": max(0, r - fe), "inputRadius1": r + fe * 0.01 + 0.5, "inputColor0": CIColor.white, "inputColor1": CIColor.black])
                    .transformed(by: CGAffineTransform(scaleX: w / max(1, 2 * r), y: h / max(1, 2 * r)).concatenating(.init(translationX: cx, y: cy)))
            } else {
                mask = CIImage(color: .white).cropped(to: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)).composited(over: CIImage(color: .black))
                if fe > 0 { mask = mask.cropped(to: R.insetBy(dx: -fe * 3, dy: -fe * 3)).clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: fe]) }
            }
            mask = mask.cropped(to: R)
            if p.v("invert") > 0.5 { mask = mask.f("CIColorInvert") }
            return img.f("CIBlendWithMask", [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: img.extent), kCIInputMaskImageKey: mask])
        },
    ]

    // MARK: Bindirme
    static let overlayEffects: [EffectDef] = [
        EffectDef("roundCorners", "Yuvarlatılmış köşe", .overlay, [ParamDef("radius", "Yarıçap", 0, 300, 40, " px")]) { img, p, c in
            let e = img.extent
            guard !e.isInfinite else { return img }
            let mask = CIImage.empty().f("CIRoundedRectangleGenerator", ["inputExtent": CIVector(cgRect: e), kCIInputRadiusKey: p.v("radius") * c.px, kCIInputColorKey: CIColor.white])
            return img.f("CIBlendWithMask", [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: e), kCIInputMaskImageKey: mask])
        },
        EffectDef("border", "Kenarlık", .overlay, [ParamDef("width", "Kalınlık", 0, 60, 8, " px")], colors: [ColorDef("c", "Renk", .white)]) { img, p, c in
            let e = img.extent, w = p.v("width") * c.px
            guard !e.isInfinite, w > 0 else { return img }
            let col = CIImage(color: p.c("c").ci)
            var out = img
            for r in [CGRect(x: e.minX, y: e.minY, width: e.width, height: w), CGRect(x: e.minX, y: e.maxY - w, width: e.width, height: w),
                      CGRect(x: e.minX, y: e.minY, width: w, height: e.height), CGRect(x: e.maxX - w, y: e.minY, width: w, height: e.height)] {
                out = col.cropped(to: r).composited(over: out)
            }
            return out
        },
        EffectDef("dropShadow", "Gölge", .overlay, [ParamDef("blur", "Bulanıklık", 0, 100, 25, " px"), ParamDef("dist", "Mesafe", 0, 100, 15, " px"), ParamDef("angle", "Açı", -180, 180, -45, "°"), ParamDef("opacity", "Opaklık", 0, 1, 0.6)], cropsToInput: false) { img, p, c in
            let a = p.v("angle") * .pi / 180, d = p.v("dist") * c.px
            let sh = img.f("CIColorMatrix", ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: p.v("opacity"))])
                .f("CIGaussianBlur", [kCIInputRadiusKey: p.v("blur") * c.px]).transformed(by: .init(translationX: cos(a) * d, y: sin(a) * d))
            return img.composited(over: sh)
        },
    ]

    // MARK: Yapay zekâ (Vision)
    static let aiEffects: [EffectDef] = [
        EffectDef("personSeg", "Arka planı kaldır (kişi)", .ai, [ParamDef("mode", "Arka plan", 0, 2, 0, options: ["Saydam", "Bulanık", "Renk"]), ParamDef("blur", "Bulanıklık", 0, 80, 30, " px"), ParamDef("quality", "Kalite", 0, 2, 1, options: ["Hızlı", "Dengeli", "Yüksek"])],
                  colors: [ColorDef("c", "Arka plan rengi", RGBA(0.1, 0.8, 0.2))]) { img, p, c in
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = [VNGeneratePersonSegmentationRequest.QualityLevel.fast, .balanced, .accurate][min(2, max(0, p.i("quality")))]
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let e = img.extent
            guard !e.isInfinite, (try? VNImageRequestHandler(ciImage: img.cropped(to: e), options: [:]).perform([req])) != nil,
                  let mb = req.results?.first?.pixelBuffer else { return img }
            var mask = CIImage(cvPixelBuffer: mb)
            mask = mask.transformed(by: CGAffineTransform(scaleX: e.width / mask.extent.width, y: e.height / mask.extent.height).concatenating(.init(translationX: e.minX, y: e.minY)))
            let bg: CIImage
            switch p.i("mode") {
            case 1: bg = img.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: p.v("blur") * c.px])
            case 2: bg = CIImage(color: p.c("c").ci).cropped(to: e)
            default: bg = CIImage(color: .clear).cropped(to: e)
            }
            return img.f("CIBlendWithMask", [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mask])
        },
        EffectDef("faceBlur", "Yüzleri bulanıklaştır", .ai, [ParamDef("style", "Stil", 0, 1, 0, options: ["Mozaik", "Bulanık"]), ParamDef("amount", "Yoğunluk", 4, 80, 30, " px"), ParamDef("grow", "Genişlet", 1, 2, 1.3, "×")]) { img, p, c in
            let e = img.extent
            let req = VNDetectFaceRectanglesRequest()
            guard !e.isInfinite, (try? VNImageRequestHandler(ciImage: img.cropped(to: e), options: [:]).perform([req])) != nil, let faces = req.results, !faces.isEmpty else { return img }
            let fx = p.i("style") == 0 ? img.clampedFilter("CIPixellate", [kCIInputScaleKey: p.v("amount") * c.px, kCIInputCenterKey: CIVector(x: 0, y: 0)])
                                       : img.clampedFilter("CIGaussianBlur", [kCIInputRadiusKey: p.v("amount") * c.px])
            var mask = CIImage(color: .black).cropped(to: e)
            for f in faces {
                let b = f.boundingBox, g = p.v("grow")
                let w = b.width * e.width * g, h = b.height * e.height * g
                let cx = e.minX + b.midX * e.width, cy = e.minY + b.midY * e.height, r = max(w, h) / 2
                let el = CIImage.empty().f("CIRadialGradient", [kCIInputCenterKey: CIVector(x: 0, y: 0), "inputRadius0": r * 0.85, "inputRadius1": r, "inputColor0": CIColor.white, "inputColor1": CIColor.clear])
                    .transformed(by: CGAffineTransform(scaleX: w / (2 * r), y: h / (2 * r)).concatenating(.init(translationX: cx, y: cy))).cropped(to: e)
                mask = el.composited(over: mask)
            }
            return fx.f("CIBlendWithMask", [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mask])
        },
    ]
}
