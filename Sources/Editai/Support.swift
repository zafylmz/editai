import SwiftUI
import AppKit
import AVFoundation
import EditaiCore

// MARK: - Zaman kodu

enum TC {
    /// SS:DD:SS:KK biçimi (kare hızına göre).
    static func format(_ t: Double, fps: Double) -> String {
        let f = max(1, Int(fps.rounded()))
        let total = Int((max(0, t) * Double(f)).rounded(.down) + 0.0001)
        let fr = total % f, s = (total / f) % 60, m = (total / f / 60) % 60, h = total / f / 3600
        return String(format: "%02d:%02d:%02d:%02d", h, m, s, fr)
    }
    static func short(_ t: Double) -> String {
        let s = Int(max(0, t).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    /// "00:00:05:12", "5.5", "1:30" gibi girdileri saniyeye çevirir.
    static func parse(_ s: String, fps: Double) -> Double? {
        let parts = s.split(separator: ":").map { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let v = parts.map { $0! }
        switch v.count {
        case 1: return v[0]
        case 2: return v[0] * 60 + v[1]
        case 3: return v[0] * 60 + v[1] + v[2] / fps
        default: return v[v.count - 4] * 3600 + v[v.count - 3] * 60 + v[v.count - 2] + v[v.count - 1] / fps
        }
    }
}

// MARK: - Renk dönüşümleri

extension RGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent), Double(n.alphaComponent))
    }
}

enum Theme {
    static let bg = Color(nsColor: NSColor(calibratedWhite: 0.105, alpha: 1))
    static let panel = Color(nsColor: NSColor(calibratedWhite: 0.135, alpha: 1))
    static let panelHeader = Color(nsColor: NSColor(calibratedWhite: 0.16, alpha: 1))
    static let lane = Color(nsColor: NSColor(calibratedWhite: 0.125, alpha: 1))
    static let laneAlt = Color(nsColor: NSColor(calibratedWhite: 0.14, alpha: 1))
    static let border = Color.white.opacity(0.08)
    static let accent = Color(red: 0.36, green: 0.55, blue: 1.0)
    static let playhead = Color(red: 1.0, green: 0.32, blue: 0.32)
    static let inOut = Color(red: 0.36, green: 0.55, blue: 1.0).opacity(0.18)
    static let text2 = Color.white.opacity(0.55)

    static func clipColor(_ k: ClipKind, label: Int = 0) -> Color {
        if label > 0, label <= labelColors.count { return labelColors[label - 1] }
        switch k {
        case .video: return Color(red: 0.22, green: 0.40, blue: 0.70)
        case .audio: return Color(red: 0.18, green: 0.52, blue: 0.40)
        case .image: return Color(red: 0.45, green: 0.32, blue: 0.68)
        case .color: return Color(red: 0.62, green: 0.42, blue: 0.20)
        case .text: return Color(red: 0.66, green: 0.28, blue: 0.48)
        case .adjustment: return Color(red: 0.42, green: 0.42, blue: 0.46)
        }
    }
    static let labelColors: [Color] = ([Color.red, .orange, .yellow, .green, .mint, .cyan, .purple, .pink] as [Color]).map { $0.opacity(0.75) }
    static let labelNames = ["Kırmızı", "Turuncu", "Sarı", "Yeşil", "Nane", "Camgöbeği", "Mor", "Pembe"]
}

// MARK: - Küçük resim ve dalga formu önbellekleri

/// Kaynak başına bir kez üretilen film şeridi küçük resimleri.
@MainActor @Observable
final class ThumbCache {
    static let shared = ThumbCache()
    struct Strip { let step: Double; let images: [CGImage] }
    private(set) var strips: [URL: Strip] = [:]
    @ObservationIgnored private var pending: Set<URL> = []

    func strip(_ url: URL, duration: Double, isImage: Bool) -> Strip? {
        if let s = strips[url] { return s }
        guard !pending.contains(url) else { return nil }
        pending.insert(url)
        Task.detached(priority: .utility) {
            var s: Strip
            if isImage {
                let src = CGImageSourceCreateWithURL(url as CFURL, nil)
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 220, kCGImageSourceCreateThumbnailWithTransform: true]
                let img = src.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, opts as CFDictionary) }
                s = Strip(step: 1e9, images: img.map { [$0] } ?? [])
            } else {
                let n = max(1, min(160, Int(duration / 1.0)))
                let step = duration / Double(n)
                let imgs = await MediaProbe.thumbnails(url, duration: duration, count: n, height: 64)
                s = Strip(step: step, images: imgs)
            }
            let strip = s
            await MainActor.run { ThumbCache.shared.strips[url] = strip }
        }
        return nil
    }
}

@MainActor @Observable
final class WaveCache {
    static let shared = WaveCache()
    static let rate = 60
    private(set) var waves: [URL: [Float]] = [:]
    @ObservationIgnored private var pending: Set<URL> = []
    func wave(_ url: URL) -> [Float]? {
        if let w = waves[url] { return w }
        guard !pending.contains(url) else { return nil }
        pending.insert(url)
        Task.detached(priority: .utility) {
            let w = await MediaProbe.waveform(url, rate: WaveCache.rate)
            await MainActor.run { WaveCache.shared.waves[url] = w }
        }
        return nil
    }
}

// MARK: - Görünüm yardımcıları

struct PanelSectionHeader: View {
    let title: String
    @Binding var open: Bool
    var trailing: AnyView? = nil
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.text2)
            Text(title).font(.system(size: 11, weight: .semibold))
            Spacer()
            if let trailing { trailing }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.panelHeader)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
    }
}

/// Pencereye erişim (tam ekran ve ekran taşıma için).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
    }
}

/// Fare imleci (bölücüler ve kırpma tutamakları için).
extension View {
    func cursor(_ c: NSCursor) -> some View {
        onHover { inside in if inside { c.push() } else { NSCursor.pop() } }
    }
}

func fileSizeString(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
