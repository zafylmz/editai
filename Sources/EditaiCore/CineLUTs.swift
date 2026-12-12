import Foundation
import CoreImage

// Yerleşik sinematik LUT'lar.
// Her görünüm Rec.709 / sRGB görüntü (log olmayan) için matematiksel olarak üretilir; 33³ küp olarak
// önbelleğe alınır, "Yoğunluk" ile karıştırılır ve istenirse .cube dosyası olarak dışa aktarılabilir.

public struct CineLook: Sendable {
    public let id: String
    public let name: String
    public let detail: String
    let fn: @Sendable (Double, Double, Double) -> (Double, Double, Double)
}

// MARK: - Renk matematiği

enum LM {
    @inline(__always) static func cl(_ x: Double) -> Double { min(1, max(0, x)) }
    @inline(__always) static func L(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// Normalleştirilmiş sigmoid kontrast eğrisi (0→0, 1→1). `a` dikliği, `p` pivot.
    static func sig(_ x: Double, _ a: Double, _ p: Double = 0.5) -> Double {
        guard a > 0.01 else { return x }
        func s(_ v: Double) -> Double { 1 / (1 + exp(-a * (v - p))) }
        let lo = s(0), hi = s(1)
        return (s(cl(x)) - lo) / (hi - lo)
    }
    /// Kontrast: x ile sigmoid arasında karışım (0…1).
    static func con(_ x: Double, _ k: Double, a: Double = 7, p: Double = 0.5) -> Double { x + (sig(x, a, p) - x) * k }
    /// Siyahları kaldır / beyazları indir (solgunluk).
    @inline(__always) static func range(_ x: Double, _ black: Double, _ white: Double) -> Double { black + (white - black) * x }
    /// Pozlama (yaklaşık doğrusal alanda).
    static func ev(_ x: Double, _ stops: Double) -> Double {
        let lin = pow(cl(x), 2.2) * pow(2, stops)
        return pow(lin, 1 / 2.2)
    }
    /// Parlak alanları yumuşakça bastırır (omuz).
    /// Yalnızca `knee` üstündeki parlak alanları yumuşakça bastırır (film omzu); orta tonlara dokunmaz.
    static func shoulder(_ x: Double, _ k: Double, knee: Double = 0.65) -> Double {
        guard k > 0, x > knee else { return x }
        let u = (x - knee) / (1 - knee), s = 1 + k * 3
        return knee + (1 - knee) * (1 - exp(-u * s)) / (1 - exp(-s)) * (1 - 0.12 * k) + (1 - knee) * 0.12 * k * u
    }

    static func sat(_ c: (Double, Double, Double), _ s: Double) -> (Double, Double, Double) {
        let l = L(c.0, c.1, c.2)
        return (l + (c.0 - l) * s, l + (c.1 - l) * s, l + (c.2 - l) * s)
    }
    /// Gölgelere ve parlak alanlara renk (işaretli ofset) ekler.
    static func split(_ c: (Double, Double, Double), sh: (Double, Double, Double), hi: (Double, Double, Double), mid: (Double, Double, Double) = (0, 0, 0)) -> (Double, Double, Double) {
        let l = cl(L(c.0, c.1, c.2))
        let ws = pow(1 - l, 2), wh = pow(l, 2), wm = 1 - abs(l - 0.5) * 2
        return (c.0 + sh.0 * ws + hi.0 * wh + mid.0 * wm,
                c.1 + sh.1 * ws + hi.1 * wh + mid.1 * wm,
                c.2 + sh.2 * ws + hi.2 * wh + mid.2 * wm)
    }
    static func each(_ c: (Double, Double, Double), _ f: (Double) -> Double) -> (Double, Double, Double) { (f(c.0), f(c.1), f(c.2)) }
    static func clamp(_ c: (Double, Double, Double)) -> (Double, Double, Double) { (cl(c.0), cl(c.1), cl(c.2)) }

    /// Belirli bir ton aralığındaki renkleri hedef tona çeker, doygunluğunu/parlaklığını değiştirir.
    /// center/width 0…1 ton biriminde; shift hedef tona doğru oran (0…1).
    static func hue(_ c: (Double, Double, Double), center: Double, width: Double, toward: Double? = nil, shift: Double = 0, sat: Double = 1, val: Double = 1) -> (Double, Double, Double) {
        var (h, s, v) = rgb2hsv(cl(c.0), cl(c.1), cl(c.2))
        let d = hueDist(h, center)
        guard d < width, s > 0.001 else { return c }
        let w = smooth(width, width * 0.35, d) * smooth(0, 0.15, s)  // merkezde 1, kenarda 0; gri tonlara dokunmaz
        if let t = toward {
            var dh = t - h; if dh > 0.5 { dh -= 1 }; if dh < -0.5 { dh += 1 }
            h += dh * shift * w; h = h.truncatingRemainder(dividingBy: 1); if h < 0 { h += 1 }
        }
        s = cl(s * (1 + (sat - 1) * w)); v = cl(v * (1 + (val - 1) * w))
        return hsv2rgb(h, s, v)
    }
    /// 3×3 kanal karıştırıcı (satırlar çıktı R, G, B).
    static func mix(_ c: (Double, Double, Double), _ m: [Double]) -> (Double, Double, Double) {
        (m[0] * c.0 + m[1] * c.1 + m[2] * c.2, m[3] * c.0 + m[4] * c.1 + m[5] * c.2, m[6] * c.0 + m[7] * c.1 + m[8] * c.2)
    }
}

// MARK: - Görünümler

public enum CineLUTs {
    public static let size = 33

    public static let looks: [CineLook] = [
        CineLook(id: "tealOrange", name: "Teal & Orange", detail: "Hollywood aksiyon görünümü: turkuaz gölgeler, sıcak ten tonları") { r, g, b in
            var c = (r, g, b)
            c = LM.hue(c, center: 0.07, width: 0.09, toward: 0.075, shift: 0.5, sat: 1.12)          // ten → turuncu
            c = LM.hue(c, center: 0.42, width: 0.2, toward: 0.5, shift: 0.65, sat: 0.9)               // yeşil → turkuaz
            c = LM.hue(c, center: 0.6, width: 0.16, toward: 0.51, shift: 0.7, sat: 0.95)             // mavi → turkuaz
            c = LM.split(c, sh: (-0.055, 0.02, 0.05), hi: (0.05, 0.015, -0.05))
            c = LM.each(c) { LM.con($0, 0.45) }
            return LM.sat(c, 1.08)
        },
        CineLook(id: "bleachBypass", name: "Bleach Bypass", detail: "Gümüş tutmalı, düşük doygunluk, sert kontrast (savaş / gerilim)") { r, g, b in
            let l = LM.L(r, g, b)
            var c = LM.sat((r, g, b), 0.45)
            // Gümüş katmanı: renkleri parlaklıkla "overlay" karıştır
            func ov(_ a: Double, _ b: Double) -> Double { b < 0.5 ? 2 * a * b : 1 - 2 * (1 - a) * (1 - b) }
            c = (c.0 + (ov(c.0, l) - c.0) * 0.6, c.1 + (ov(c.1, l) - c.1) * 0.6, c.2 + (ov(c.2, l) - c.2) * 0.6)
            c = LM.each(c) { LM.con($0, 0.55, a: 8) }
            return LM.split(c, sh: (-0.005, 0.005, 0.012), hi: (0.01, 0.01, 0.0))
        },
        CineLook(id: "print2383", name: "Baskı filmi (2383 tarzı)", detail: "Sinema baskı filmi öykünmesi: derin siyahlar, sıcak parlaklar, yoğun kırmızılar") { r, g, b in
            var c = (r, g, b)
            c = LM.mix(c, [1.06, -0.04, -0.02, -0.02, 1.03, -0.01, -0.02, -0.06, 1.08])
            c = (LM.con(c.0, 0.62, a: 7.5, p: 0.46), LM.con(c.1, 0.58, a: 7, p: 0.48), LM.con(c.2, 0.5, a: 6.5, p: 0.5))
            c = LM.split(c, sh: (-0.02, 0.012, 0.018), hi: (0.035, 0.012, -0.035))
            c = LM.hue(c, center: 0.0, width: 0.06, toward: 0.015, shift: 0.4, sat: 1.1, val: 0.93) // kırmızılar yoğun
            c = LM.each(c) { LM.shoulder($0, 0.35) }
            return LM.sat(c, 1.04)
        },
        CineLook(id: "eterna", name: "Yumuşak sinema (Eterna tarzı)", detail: "Düşük kontrast, sakin doygunluk, hafif yeşil-camgöbeği gölgeler") { r, g, b in
            var c = LM.sat((r, g, b), 0.78)
            c = LM.each(c) { LM.range(LM.con($0, -0.15), 0.035, 0.97) }
            c = LM.split(c, sh: (-0.012, 0.012, 0.01), hi: (0.012, 0.008, -0.006))
            return LM.hue(c, center: 0.33, width: 0.12, toward: 0.4, shift: 0.3, sat: 0.85)
        },
        CineLook(id: "kodachrome", name: "Canlı slayt (Kodachrome tarzı)", detail: "Doygun kırmızı ve maviler, sıcak orta tonlar, nostaljik canlılık") { r, g, b in
            var c = (r, g, b)
            c = LM.hue(c, center: 0.0, width: 0.07, sat: 1.25, val: 0.92)
            c = LM.hue(c, center: 0.6, width: 0.1, toward: 0.62, shift: 0.3, sat: 1.2, val: 0.85)
            c = LM.hue(c, center: 0.14, width: 0.06, toward: 0.12, shift: 0.4, sat: 1.15)
            c = LM.split(c, sh: (0.0, -0.005, 0.01), hi: (0.03, 0.02, -0.03), mid: (0.015, 0.005, -0.015))
            c = LM.each(c) { LM.con($0, 0.45, a: 7, p: 0.47) }
            return LM.sat(c, 1.18)
        },
        CineLook(id: "tungsten800", name: "Gece neon (800T tarzı)", detail: "Tungsten dengeli gece filmi: soğuk gölgeler, kırmızımsı parlaklar") { r, g, b in
            var c = LM.mix((r, g, b), [0.94, 0.03, 0.03, 0.0, 0.98, 0.04, 0.02, 0.06, 1.06])
            c = LM.split(c, sh: (-0.04, 0.01, 0.05), hi: (0.06, -0.005, -0.03))
            c = LM.hue(c, center: 0.95, width: 0.1, sat: 1.2)                                         // neon pembe/kırmızı
            c = LM.hue(c, center: 0.5, width: 0.12, sat: 1.15)                                        // camgöbeği tabelalar
            c = LM.each(c) { LM.range(LM.con($0, 0.4, p: 0.45), 0.02, 1) }
            return LM.sat(c, 1.1)
        },
        CineLook(id: "matrix", name: "Dijital yeşil (Matrix tarzı)", detail: "Yeşil-sarı ton, soğuk ve sert dijital dünya") { r, g, b in
            var c = LM.sat((r, g, b), 0.6)
            c = LM.mix(c, [0.86, 0.12, 0.02, 0.05, 1.02, 0.03, 0.02, 0.18, 0.74])
            c = LM.split(c, sh: (-0.02, 0.025, -0.01), hi: (0.0, 0.03, -0.03))
            return LM.each(c) { LM.con($0, 0.5, a: 7.5, p: 0.48) }
        },
        CineLook(id: "neoNoir", name: "Neo-noir", detail: "Derin mavi gölgeler, eflatun parlaklar, karanlık şehir gecesi") { r, g, b in
            var c = LM.sat((r, g, b), 0.6)
            c = LM.mix(c, [0.9, 0.05, 0.05, 0.0, 0.95, 0.05, 0.02, 0.08, 1.1])
            c = LM.split(c, sh: (-0.04, 0.0, 0.1), hi: (0.05, -0.02, 0.04))
            c = LM.hue(c, center: 0.08, width: 0.08, toward: 0.06, shift: 0.3, sat: 1.25)            // tenleri koru
            return LM.each(c) { LM.con(LM.ev($0, -0.6), 0.65, a: 8, p: 0.42) }
        },
        CineLook(id: "desertWestern", name: "Çöl sıcağı (Western)", detail: "Sarı-turuncu kızgın güneş, toprak tonları, sıkışık kontrast") { r, g, b in
            var c = LM.mix((r, g, b), [1.08, 0.04, -0.02, 0.02, 1.0, -0.02, -0.04, 0.04, 0.82])
            c = LM.hue(c, center: 0.6, width: 0.14, sat: 0.55)                                        // gökyüzü soluk
            c = LM.hue(c, center: 0.33, width: 0.12, toward: 0.17, shift: 0.5, sat: 0.7)              // yeşil → kuru ot
            c = LM.split(c, sh: (0.03, 0.01, -0.02), hi: (0.04, 0.03, -0.05))
            c = LM.each(c) { LM.con($0, 0.5, a: 7, p: 0.5) }
            return LM.sat(c, 0.92)
        },
        CineLook(id: "pastel", name: "Pastel simetri", detail: "Kaldırılmış siyahlar, pembe-sarı pastel renkler, masalsı yumuşaklık") { r, g, b in
            var c = (r, g, b)
            c = LM.hue(c, center: 0.95, width: 0.1, toward: 0.97, shift: 0.3, sat: 1.1)               // pembeler
            c = LM.hue(c, center: 0.13, width: 0.08, toward: 0.12, shift: 0.3, sat: 1.15)             // sarılar
            c = LM.hue(c, center: 0.6, width: 0.14, toward: 0.5, shift: 0.4, sat: 0.85)               // mavi → turkuaz
            c = LM.split(c, sh: (0.02, 0.0, 0.015), hi: (0.02, 0.015, 0.0))
            c = LM.each(c) { LM.range(LM.con($0, -0.2), 0.08, 0.97) }
            return LM.sat(c, 0.95)
        },
        CineLook(id: "dayForNight", name: "Amerikan gecesi (gündüzden gece)", detail: "Gündüz çekimini mavi gece sahnesine çevirir") { r, g, b in
            var c = LM.sat((r, g, b), 0.35)
            c = LM.each(c) { LM.ev($0, -2.0) }
            c = LM.mix(c, [0.72, 0.0, 0.0, 0.0, 0.9, 0.05, 0.02, 0.1, 1.25])
            c = LM.split(c, sh: (-0.005, 0.0, 0.025), hi: (-0.02, 0.01, 0.05))
            return LM.each(c) { LM.con($0, 0.25, p: 0.3) }
        },
        CineLook(id: "nordic", name: "Kış soğuğu (İskandinav)", detail: "Soğuk mavi-gri, düşük doygunluk, temiz beyazlar") { r, g, b in
            var c = LM.sat((r, g, b), 0.65)
            c = LM.mix(c, [0.94, 0.02, 0.04, 0.0, 0.99, 0.03, 0.0, 0.04, 1.06])
            c = LM.split(c, sh: (-0.015, 0.005, 0.03), hi: (-0.01, 0.0, 0.015))
            c = LM.hue(c, center: 0.07, width: 0.08, sat: 1.15)                                       // ten tonunu canlı tut
            return LM.each(c) { LM.range(LM.con($0, 0.2), 0.025, 1) }
        },
        CineLook(id: "goldenHour", name: "Altın saat", detail: "Sıcak altın ışık, yumuşak parlaklar, parıldayan ten") { r, g, b in
            var c = LM.mix((r, g, b), [1.07, 0.03, 0.0, 0.01, 1.01, 0.0, -0.02, 0.0, 0.88])
            c = LM.hue(c, center: 0.09, width: 0.1, toward: 0.08, shift: 0.3, sat: 1.18)
            c = LM.hue(c, center: 0.6, width: 0.12, sat: 0.8)
            c = LM.split(c, sh: (0.015, 0.005, -0.01), hi: (0.05, 0.03, -0.03))
            c = LM.each(c) { LM.shoulder(LM.range(LM.con($0, 0.2), 0.015, 1), 0.5) }
            return LM.sat(c, 1.06)
        },
        CineLook(id: "vintage70", name: "70'ler vintage", detail: "Soluk siyahlar, sarı-yeşil gölgeler, sıcak ve eski fotoğraf hissi") { r, g, b in
            var c = LM.sat((r, g, b), 0.8)
            c = LM.mix(c, [1.02, 0.03, -0.01, 0.02, 0.98, 0.0, 0.0, 0.08, 0.84])
            c = LM.split(c, sh: (0.02, 0.035, -0.01), hi: (0.04, 0.02, -0.04), mid: (0.012, -0.008, 0.006))
            c = LM.hue(c, center: 0.6, width: 0.14, toward: 0.52, shift: 0.3, sat: 0.75)
            return LM.each(c) { LM.range(LM.con($0, 0.15), 0.09, 0.95) }
        },
        CineLook(id: "moody", name: "Dramatik soluk (moody)", detail: "Koyu, soluk, zeytin-yeşil tonlar ve hafif kaldırılmış siyahlar") { r, g, b in
            var c = LM.each((r, g, b)) { LM.ev($0, -0.4) }
            c = LM.hue(c, center: 0.3, width: 0.14, toward: 0.2, shift: 0.45, sat: 0.6, val: 0.9)    // yeşil → zeytin
            c = LM.hue(c, center: 0.6, width: 0.14, toward: 0.53, shift: 0.3, sat: 0.65)
            c = LM.sat(c, 0.62)
            c = LM.split(c, sh: (-0.015, 0.012, 0.012), hi: (0.02, 0.012, -0.012))
            return LM.each(c) { LM.range(LM.con($0, 0.45, a: 7, p: 0.52), 0.045, 0.96) }
        },
    ]

    public static func look(_ id: String) -> CineLook? { looks.first { $0.id == id } }

    /// Küp verisi (RGBA float, kırmızı en hızlı değişen eksen).
    static func cubeData(_ lk: CineLook) -> Data {
        CubeCache.shared.data("cine|\(lk.id)", size: size) { r, g, b in
            let o = LM.clamp(lk.fn(r, g, b)); return (o.0, o.1, o.2, 1)
        }
    }

    public static func apply(_ lk: CineLook, to img: CIImage, amount: Double) -> CIImage {
        guard amount > 0.001 else { return img }
        let out = img.f("CIColorCubeWithColorSpace", ["inputCubeDimension": size, "inputCubeData": cubeData(lk), "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!])
        return img.mix(with: out, amount: amount)
    }

    /// Görünümü standart .cube metni olarak verir (başka programlarda kullanmak için).
    public static func cubeText(_ lk: CineLook, size n: Int = 33) -> String {
        var s = "TITLE \"Editai – \(lk.name)\"\nLUT_3D_SIZE \(n)\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        s.reserveCapacity(n * n * n * 28)
        let d = Double(n - 1)
        for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
            let o = LM.clamp(lk.fn(Double(ri) / d, Double(gi) / d, Double(bi) / d))
            s += String(format: "%.6f %.6f %.6f\n", o.0, o.1, o.2)
        } } }
        return s
    }

    static let effects: [EffectDef] = looks.map { lk in
        EffectDef("cine.\(lk.id)", lk.name, .lut, [ParamDef("amount", "Yoğunluk", 0, 100, 100, "%")]) { img, p, _ in
            apply(lk, to: img, amount: p.v("amount") / 100)
        }
    }
}
