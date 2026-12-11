import SwiftUI
import AppKit
import EditaiCore

struct TLRow: Identifiable {
    let kind: TrackKind
    let index: Int
    let y: CGFloat
    let h: CGFloat
    var id: String { "\(kind.rawValue)\(index)" }
}

struct TLDrag {
    enum Kind { case move, trimHead, trimTail }
    var kind: Kind
    var ids: Set<UUID>
    var anchor: UUID
    var scrollStart: Double = 0
    var dt: Double = 0
    var dvVideo = 0
    var dvAudio = 0
    var duplicate = false
    var ripple = false
    var moved = false
}

/// Zaman çizelgesinin görünüm durumu: yakınlaştırma, kaydırma, sürükleme.
@MainActor @Observable
final class TimelineState {
    static let shared = TimelineState()

    var pps: Double = 40              // saniye başına piksel
    var scrollX: Double = 0           // piksel
    var scrollY: Double = 0
    var videoH: CGFloat = 60
    var audioH: CGFloat = 48
    var viewW: CGFloat = 800
    var viewH: CGFloat = 300
    var hovering = false
    var mouse: CGPoint?
    var drag: TLDrag?
    var snapTime: Double?
    var marquee: CGRect?
    var dropHint: CGRect?
    var pendingDrops: [PendingDrop] = []
    @ObservationIgnored var dropGen = 0

    @ObservationIgnored private var monitor: Any?
    let headerW: CGFloat = 172
    let rulerH: CGFloat = 30
    let gap: CGFloat = 8

    func rows(_ p: Project) -> [TLRow] {
        var out: [TLRow] = []
        var y: CGFloat = 4
        for i in stride(from: p.videoTracks.count - 1, through: 0, by: -1) { out.append(TLRow(kind: .video, index: i, y: y, h: videoH)); y += videoH }
        y += gap
        for i in 0..<p.audioTracks.count { out.append(TLRow(kind: .audio, index: i, y: y, h: audioH)); y += audioH }
        return out
    }
    func contentHeight(_ p: Project) -> CGFloat { (rows(p).last.map { $0.y + $0.h } ?? 0) + 40 }
    func contentWidth(_ p: Project) -> CGFloat { max(viewW, CGFloat((p.duration + 30) * pps)) }

    func row(atY y: CGFloat, _ p: Project) -> TLRow? {
        let yy = y + scrollY
        return rows(p).first { yy >= $0.y && yy < $0.y + $0.h }
    }
    func time(atX x: CGFloat) -> Double { max(0, (Double(x) + scrollX) / pps) }
    func x(of t: Double) -> CGFloat { CGFloat(t * pps - scrollX) }

    func clampScroll(_ p: Project) {
        scrollX = min(max(0, scrollX), max(0, Double(contentWidth(p) - viewW * 0.5)))
        scrollY = min(max(0, scrollY), max(0, Double(contentHeight(p) - viewH)))
    }

    func zoom(by f: Double, anchor: CGFloat?, _ p: Project) {
        let ax = anchor ?? viewW / 2
        let t = (scrollX + Double(ax)) / pps
        pps = min(max(0.3, pps * f), p.fps * 80)
        scrollX = t * pps - Double(ax)
        clampScroll(p)
    }

    func zoomFit(_ p: Project) {
        pps = min(max(0.3, Double(viewW - 60) / max(5, p.duration)), p.fps * 80)
        scrollX = 0
    }

    /// En yakın yakalama noktası (piksel eşiği içinde).
    func snap(_ t: Double, points: [Double], playhead: Double, enabled: Bool) -> Double? {
        guard enabled else { return nil }
        let thr = 9 / pps
        var best: Double?
        var bd = thr
        for s in points + [playhead] { let d = abs(s - t); if d < bd { bd = d; best = s } }
        return best
    }

    // MARK: Kenarda otomatik kaydırma (oynatma kafası veya klip sürüklerken)

    @ObservationIgnored private var edgeTimer: Timer?
    @ObservationIgnored private var edgeSpeed: Double = 0
    @ObservationIgnored private var edgeTick: (() -> Void)?
    @ObservationIgnored var lastClipDrag: DragGesture.Value?

    /// İmleç sol/sağ kenara yaklaşınca (veya dışına çıkınca) zaman çizelgesini o yöne kaydırır; imleç orada durdukça devam eder.
    func autoScroll(x: CGFloat, onTick: @escaping () -> Void) {
        let m: CGFloat = 36
        var v = 0.0
        if x < m { v = -Double(m - x) } else if x > viewW - m { v = Double(x - (viewW - m)) }
        edgeSpeed = max(-60, min(60, v * 0.5))
        edgeTick = onTick
        if edgeSpeed == 0 { stopAutoScroll(); return }
        guard edgeTimer == nil else { return }
        edgeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.scrollX
                self.scrollX += self.edgeSpeed
                self.clampScroll(EditorModel.shared.project)
                if self.scrollX != before { self.edgeTick?() }
            }
        }
    }

    func stopAutoScroll() {
        edgeTimer?.invalidate(); edgeTimer = nil; edgeTick = nil; edgeSpeed = 0
    }

    // MARK: Kaydırma tekerleği / izleme dörtgeni

    func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self else { return e }
            return MainActor.assumeIsolated { self.handleScroll(e) ? nil : e }
        }
    }

    private func handleScroll(_ e: NSEvent) -> Bool {
        guard hovering else { return false }
        let p = EditorModel.shared.project
        var dx = Double(e.scrollingDeltaX), dy = Double(e.scrollingDeltaY)
        let precise = e.hasPreciseScrollingDeltas
        if !precise { dx *= 14; dy *= 14 }
        if e.modifierFlags.contains(.option) || e.modifierFlags.contains(.command) {
            let d = abs(dy) > abs(dx) ? dy : dx
            zoom(by: exp(d * (precise ? 0.008 : 0.004)), anchor: mouse?.x, p)
            return true
        }
        if !precise {
            // Fare tekerleği: zaman çizelgesinde yatay kaydırır; ⇧ ile (sistem yatay delta üretir) dikey.
            if dx != 0 { scrollY -= dx } else { scrollX -= dy }
        } else {
            scrollX -= dx; scrollY -= dy
        }
        clampScroll(p)
        return true
    }
}

/// Finder'dan bırakılıp henüz çözümlenmekte olan dosya (zaman çizelgesinde yer tutucu).
struct PendingDrop: Identifiable {
    let id = UUID()
    let name: String
    let t: Double
    let rowID: String?
}
