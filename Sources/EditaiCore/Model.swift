import Foundation
import CoreGraphics

// MARK: - Basic values

public struct RGBA: Codable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let clear = RGBA(0, 0, 0, 0)
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

public enum Ease: String, Codable, Sendable, CaseIterable { case linear, easeInOut, easeIn, easeOut, hold }

public struct Keyframe: Codable, Hashable, Sendable {
    /// Klibin başından itibaren saniye (zaman çizelgesi süresi).
    public var t: Double
    public var v: Double
    public var ease: Ease = .easeInOut
    public init(t: Double, v: Double, ease: Ease = .easeInOut) { self.t = t; self.v = v; self.ease = ease }
}

/// Anahtar kare ile canlandırılabilen sayı.
public struct Anim: Codable, Hashable, Sendable {
    public var value: Double
    public var keys: [Keyframe] = []
    public init(_ v: Double) { value = v }
    public var isAnimated: Bool { !keys.isEmpty }

    public func at(_ t: Double) -> Double {
        guard let first = keys.first else { return value }
        if keys.count == 1 || t <= first.t { return first.v }
        guard let last = keys.last, t < last.t else { return keys.last!.v }
        var i = 0
        while i + 1 < keys.count && keys[i + 1].t <= t { i += 1 }
        let a = keys[i], b = keys[i + 1]
        var p = (t - a.t) / max(1e-9, b.t - a.t)
        switch a.ease {
        case .linear: break
        case .hold: p = 0
        case .easeIn: p = p * p * p
        case .easeOut: p = 1 - pow(1 - p, 3)
        case .easeInOut: p = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
        }
        return a.v + (b.v - a.v) * p
    }

    /// Canlandırılmışsa `t` anına anahtar kare yazar, değilse sabit değeri değiştirir.
    public mutating func set(_ v: Double, at t: Double) {
        guard isAnimated else { value = v; return }
        if let i = keys.firstIndex(where: { abs($0.t - t) < 1.0 / 240 }) { keys[i].v = v }
        else { keys.append(Keyframe(t: t, v: v)); keys.sort { $0.t < $1.t } }
    }
    public mutating func toggleAnimation(at t: Double) {
        if isAnimated { value = at(t); keys.removeAll() } else { keys = [Keyframe(t: t, v: value)] }
    }
    public mutating func toggleKey(at t: Double) {
        if let i = keys.firstIndex(where: { abs($0.t - t) < 1.0 / 240 }) { keys.remove(at: i) }
        else { keys.append(Keyframe(t: t, v: at(t))); keys.sort { $0.t < $1.t } }
    }
    public func hasKey(at t: Double) -> Bool { keys.contains { abs($0.t - t) < 1.0 / 240 } }
    /// Klip kırpıldığında anahtar karelerin zamanını kaydırır.
    public mutating func shift(by dt: Double) { for i in keys.indices { keys[i].t += dt } }
}

// MARK: - Clip parts

public enum ClipKind: String, Codable, Sendable { case video, audio, image, color, text, adjustment }
public enum FitMode: String, Codable, Sendable, CaseIterable { case fit, fill, stretch }
public enum BlendMode: String, Codable, Sendable, CaseIterable {
    case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten, colorDodge, colorBurn, difference, exclusion, add, luminosity, color, hue, saturation
    public var title: String {
        switch self {
        case .normal: return "Normal"; case .multiply: return "Çarp"; case .screen: return "Ekran"; case .overlay: return "Bindirme"
        case .softLight: return "Yumuşak ışık"; case .hardLight: return "Sert ışık"; case .darken: return "Koyulaştır"; case .lighten: return "Açıklaştır"
        case .colorDodge: return "Renk soldurma"; case .colorBurn: return "Renk yakma"; case .difference: return "Fark"; case .exclusion: return "Dışlama"
        case .add: return "Ekle"; case .luminosity: return "Parlaklık"; case .color: return "Renk"; case .hue: return "Ton"; case .saturation: return "Doygunluk"
        }
    }
    public var ciFilter: String? {
        switch self {
        case .normal: return nil; case .multiply: return "CIMultiplyBlendMode"; case .screen: return "CIScreenBlendMode"; case .overlay: return "CIOverlayBlendMode"
        case .softLight: return "CISoftLightBlendMode"; case .hardLight: return "CIHardLightBlendMode"; case .darken: return "CIDarkenBlendMode"; case .lighten: return "CILightenBlendMode"
        case .colorDodge: return "CIColorDodgeBlendMode"; case .colorBurn: return "CIColorBurnBlendMode"; case .difference: return "CIDifferenceBlendMode"; case .exclusion: return "CIExclusionBlendMode"
        case .add: return "CIAdditionCompositing"; case .luminosity: return "CILuminosityBlendMode"; case .color: return "CIColorBlendMode"; case .hue: return "CIHueBlendMode"; case .saturation: return "CISaturationBlendMode"
        }
    }
}

public struct Transform: Codable, Hashable, Sendable {
    /// Merkezin konumu, 0...1 (sol üstten).
    public var x = Anim(0.5)
    public var y = Anim(0.5)
    /// 1 = kareye sığdırılmış boyut.
    public var scale = Anim(1)
    public var rotation = Anim(0)
    public var opacity = Anim(1)
    public var cropL = Anim(0), cropR = Anim(0), cropT = Anim(0), cropB = Anim(0)
    public var flipH = false
    public var flipV = false
    public var fit: FitMode = .fit
    public init() {}
}

public enum TransitionType: String, Codable, Sendable, CaseIterable {
    case dissolve, dipBlack, dipWhite, wipeLeft, wipeRight, wipeUp, wipeDown, slideLeft, slideRight, pushLeft, pushRight, zoom, blur, iris, bars, flash, copyMachine, spin
    public var title: String {
        switch self {
        case .dissolve: return "Çapraz çözülme"; case .dipBlack: return "Siyaha geçiş"; case .dipWhite: return "Beyaza geçiş"
        case .wipeLeft: return "Silme ←"; case .wipeRight: return "Silme →"; case .wipeUp: return "Silme ↑"; case .wipeDown: return "Silme ↓"
        case .slideLeft: return "Kayma ←"; case .slideRight: return "Kayma →"; case .pushLeft: return "İtme ←"; case .pushRight: return "İtme →"
        case .zoom: return "Yakınlaştırma"; case .blur: return "Bulanık geçiş"; case .iris: return "Daire (iris)"; case .bars: return "Çubuklar"
        case .flash: return "Flaş"; case .copyMachine: return "Tarayıcı"; case .spin: return "Döndürerek"
        }
    }
}

public struct TransitionSpec: Codable, Hashable, Sendable {
    public var type: TransitionType
    public var duration: Double
    public init(_ type: TransitionType, _ duration: Double = 0.8) { self.type = type; self.duration = duration }
}

public enum TextAnim: String, Codable, Sendable, CaseIterable {
    case none, fade, pop, slideUp, slideDown, slideLeft, typewriter, blur, zoom
    public var title: String {
        switch self {
        case .none: return "Yok"; case .fade: return "Belirme"; case .pop: return "Zıplama"; case .slideUp: return "Aşağıdan kayma"
        case .slideDown: return "Yukarıdan kayma"; case .slideLeft: return "Sağdan kayma"; case .typewriter: return "Daktilo"; case .blur: return "Bulanıktan netleşme"; case .zoom: return "Yakınlaşma"
        }
    }
}
public enum TextAlign: String, Codable, Sendable, CaseIterable { case left, center, right }

public struct TextStyle: Codable, Hashable, Sendable {
    public var text: String
    public var font = "Inter-Bold"
    /// Kare yüksekliğine oranla.
    public var size: Double = 0.08
    public var color = RGBA.white
    public var align: TextAlign = .center
    public var tracking: Double = 0
    public var lineSpacing: Double = 1.1
    public var strokeWidth: Double = 0
    public var strokeColor = RGBA.black
    public var shadow = true
    public var shadowColor = RGBA(0, 0, 0, 0.6)
    public var shadowBlur: Double = 0.25
    public var box = false
    public var boxColor = RGBA(0, 0, 0, 0.6)
    public var animIn: TextAnim = .fade
    public var animOut: TextAnim = .fade
    public var animDuration: Double = 0.5
    public init(text: String) { self.text = text }
}

public struct EffectInstance: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var type: String
    public var enabled = true
    public var params: [String: Anim] = [:]
    public var colors: [String: RGBA] = [:]
    public var file: URL?
    /// Efektin uygulanma oranı (opaklık), 0–1; nil = %100.
    public var opacity: Anim?
    public init(type: String) { self.type = type }
}

// MARK: - Clip

public struct ReverseInfo: Codable, Hashable, Sendable {
    public var url: URL
    public var inPoint: Double
    public var outPoint: Double
    public var sourceDuration: Double
    public init(url: URL, inPoint: Double, outPoint: Double, sourceDuration: Double) { self.url = url; self.inPoint = inPoint; self.outPoint = outPoint; self.sourceDuration = sourceDuration }
}

public struct Clip: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: ClipKind
    public var name: String
    public var mediaURL: URL?
    /// Aynı kaynaktan gelen video ve ses klipleri bu kimlikle birbirine bağlıdır.
    public var linkID: UUID?
    /// Zaman çizelgesindeki başlangıç (sn).
    public var start: Double
    /// Kaynaktaki giriş ve çıkış (sn). Üretilen kliplerde 0 ve süre.
    public var inPoint: Double = 0
    public var outPoint: Double
    /// Kaynağın toplam süresi; 0 = sınırsız (görsel, renk, yazı).
    public var sourceDuration: Double
    public var speed: Double = 1
    public var transform = Transform()
    public var blend: BlendMode = .normal
    public var effects: [EffectInstance] = []
    public var transitionIn: TransitionSpec?
    public var transitionOut: TransitionSpec?
    /// Ses düzeyi (dB), anahtar kare desteğiyle.
    public var volumeDB = Anim(0)
    public var audioFadeIn: Double = 0
    public var audioFadeOut: Double = 0
    public var color1 = RGBA(0.09, 0.14, 0.37)
    public var color2 = RGBA(0.25, 0.43, 1)
    public var gradient = true
    public var text: TextStyle?
    public var label: Int = 0
    /// Ters çevrilmiş kliplerde özgün kaynak (geri almak için).
    public var reversedFrom: ReverseInfo?

    public init(kind: ClipKind, name: String, mediaURL: URL? = nil, start: Double, duration: Double, sourceDuration: Double = 0) {
        self.kind = kind; self.name = name; self.mediaURL = mediaURL; self.start = start
        self.outPoint = duration; self.sourceDuration = sourceDuration
    }

    public var duration: Double { (outPoint - inPoint) / speed }
    public var end: Double { start + duration }
    public var isVisual: Bool { kind != .audio }
    public var hasSource: Bool { kind == .video || kind == .audio }
    /// Kaynakta kaç saniyelik baş/son payı (handle) kaldığı, zaman çizelgesi saniyesi cinsinden.
    public var headHandle: Double { sourceDuration > 0 ? inPoint / speed : .greatestFiniteMagnitude }
    public var tailHandle: Double { sourceDuration > 0 ? max(0, sourceDuration - outPoint) / speed : .greatestFiniteMagnitude }
}

// MARK: - Tracks and project

public enum TrackKind: String, Codable, Sendable { case video, audio }

public struct Track: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: TrackKind
    public var name: String
    public var hidden = false
    public var locked = false
    public var muted = false
    public var solo = false
    public var volumeDB: Double = 0
    public var clips: [Clip] = []
    public init(kind: TrackKind, name: String) { self.kind = kind; self.name = name }
    public var end: Double { clips.map(\.end).max() ?? 0 }
    public mutating func sortClips() { clips.sort { $0.start < $1.start } }
}

public struct Marker: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var t: Double
    public var name: String
    public var color: Int = 0
    public init(t: Double, name: String) { self.t = t; self.name = name }
}

public struct Project: Codable, Hashable, Sendable {
    public var name = "Adsız proje"
    public var width = 1920
    public var height = 1080
    public var fps: Double = 30
    public var background = RGBA.black
    /// İndeks 0 = V1 (en altta).
    public var videoTracks: [Track] = [Track(kind: .video, name: "V1"), Track(kind: .video, name: "V2"), Track(kind: .video, name: "V3")]
    public var audioTracks: [Track] = [Track(kind: .audio, name: "A1"), Track(kind: .audio, name: "A2"), Track(kind: .audio, name: "A3")]
    public var markers: [Marker] = []
    public var inPoint: Double?
    public var outPoint: Double?
    public init() {}

    public var renderSize: CGSize { CGSize(width: width, height: height) }
    public var duration: Double { max(videoTracks.map(\.end).max() ?? 0, audioTracks.map(\.end).max() ?? 0) }
    public var frameDuration: Double { 1 / fps }
    public var allClips: [Clip] { videoTracks.flatMap(\.clips) + audioTracks.flatMap(\.clips) }

    public func clip(_ id: UUID) -> Clip? { allClips.first { $0.id == id } }
    public func location(of id: UUID) -> (kind: TrackKind, track: Int, index: Int)? {
        for (ti, t) in videoTracks.enumerated() { if let i = t.clips.firstIndex(where: { $0.id == id }) { return (.video, ti, i) } }
        for (ti, t) in audioTracks.enumerated() { if let i = t.clips.firstIndex(where: { $0.id == id }) { return (.audio, ti, i) } }
        return nil
    }
    public mutating func update(_ id: UUID, _ body: (inout Clip) -> Void) {
        guard let l = location(of: id) else { return }
        if l.kind == .video { body(&videoTracks[l.track].clips[l.index]) } else { body(&audioTracks[l.track].clips[l.index]) }
    }
    public func tracks(_ k: TrackKind) -> [Track] { k == .video ? videoTracks : audioTracks }
    public mutating func withTracks(_ k: TrackKind, _ body: (inout [Track]) -> Void) {
        if k == .video { body(&videoTracks) } else { body(&audioTracks) }
    }
    /// Tüm kesme noktaları (klip baş ve sonları).
    public var editPoints: [Double] {
        var s = Set<Double>([0])
        for c in allClips { s.insert(c.start); s.insert(c.end) }
        return s.sorted()
    }
    /// Çıktı kare hızının CMTime olarak doğru değeri (23.976, 29.97, 59.94 dahil).
    public var frameDurationRational: (value: Int64, timescale: Int32) {
        for (f, ts) in [(23.976, 24000), (29.97, 30000), (59.94, 60000)] where abs(fps - f) < 0.01 { return (1001, Int32(ts)) }
        return (1, Int32(fps.rounded()))
    }
}

public enum EditaiError: LocalizedError {
    case emptyProject, noVideoTrack(String), missingFile(String), reader(String), writer(String), encoder(String), cancelled
    public var errorDescription: String? {
        switch self {
        case .emptyProject: return "Zaman çizelgesi boş."
        case .noVideoTrack(let n): return "\(n) içinde video izi bulunamadı."
        case .missingFile(let n): return "Dosya bulunamadı: \(n)"
        case .reader(let m): return "Kaynak okunamadı: \(m)"
        case .writer(let m): return "Dosya yazılamadı: \(m)"
        case .encoder(let m): return "Kodlayıcı hatası: \(m)"
        case .cancelled: return "Dışa aktarma iptal edildi."
        }
    }
}
