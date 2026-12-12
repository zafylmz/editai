import SwiftUI
import AVFoundation
import EditaiCore

/// Oynatma kafası ve oynatma durumu (sık değiştiği için ayrı gözlenir).
@MainActor @Observable
final class Transport {
    var time: Double = 0
    var rate: Float = 0
    var playing: Bool { rate != 0 }
    var loop = false
    var building = false
    var lastError: String?
}

enum PreviewQuality: String, CaseIterable, Identifiable {
    case auto, full, half, quarter, eighth
    var id: String { rawValue }
    var title: String {
        switch self { case .auto: return "Otomatik"; case .full: return "Tam"; case .half: return "1/2"; case .quarter: return "1/4"; case .eighth: return "1/8" }
    }
    func scale(for p: Project) -> Double {
        switch self {
        case .full: return 1; case .half: return 0.5; case .quarter: return 0.25; case .eighth: return 0.125
        case .auto:
            let px = Double(p.width * p.height)
            return px > 3840 * 2160 * 1.1 ? 0.25 : px > 2560 * 1440 * 1.1 ? 0.5 : 1
        }
    }
}

/// AVPlayer tabanlı canlı önizleme: yapı değişince kompozisyonu yeniden kurar, yalnızca parametre değişince anında günceller.
@MainActor
final class PreviewEngine {
    let player = AVPlayer()
    let transport: Transport
    private var built: BuiltComposition?
    private var key: Int?
    private var latest = Project()
    private var scale = 1.0
    private var proxies: [URL: ProxySource] = [:]
    private var buildTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var seekInFlight = false
    private var pendingSeek: Double?
    /// Eski bir aramanın (kesilmiş) tamamlanması yenisinin bayrağını temizlemesin.
    private var seekGen = 0
    private var reverseTimer: Timer?
    var duration: Double = 0
    /// Skoplar için bileştirilmiş kareler.
    private(set) var videoOutput: AVPlayerItemVideoOutput?
    var loopRange: (() -> (Double, Double)?)?

    init(transport: Transport) {
        self.transport = transport
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    private func tick(_ t: Double) {
        guard !seekInFlight, pendingSeek == nil, reverseTimer == nil else { return }
        if player.rate != 0 || abs(transport.time - t) > 0.0005 { transport.time = t }
        if player.rate != transport.rate { transport.rate = player.rate }
        if player.rate > 0, transport.loop {
            let (a, b) = loopRange?() ?? (0, duration)
            if t >= b - 0.02 { seek(a); player.rate = transport.rate == 0 ? 1 : transport.rate }
        }
    }

    // MARK: Proje güncellemesi

    func update(_ p: Project, quality: PreviewQuality, force: Bool = false) {
        latest = p
        let s = quality.scale(for: p)
        let px = ProxyManager.shared.sources
        proxies = px
        let k = CompositionBuilder.structureKey(p, previewScale: s, proxies: px)
        if !force, k == key, let b = built {
            b.update(project: p)
            if player.rate == 0 { redraw() }
            return
        }
        buildTask?.cancel()
        guard p.duration > 0.001 else {
            built = nil; key = nil; duration = 0
            player.replaceCurrentItem(with: nil)
            transport.building = false
            return
        }
        transport.building = true
        buildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)   // ardışık düzenlemeleri birleştir
            guard !Task.isCancelled else { return }
            do {
                let b = try await CompositionBuilder.build(p, previewScale: s, proxies: px)
                guard !Task.isCancelled, let self else { return }
                self.install(b, key: k, scale: s)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.transport.lastError = error.localizedDescription
                self.transport.building = false
            }
        }
    }

    private func install(_ b: BuiltComposition, key k: Int, scale s: Double) {
        let t = transport.time
        let rate = player.rate
        built = b; key = k; scale = s
        if CompositionBuilder.structureKey(latest, previewScale: s, proxies: proxies) == k { b.update(project: latest) }
        duration = b.duration.seconds
        let item = AVPlayerItem(asset: b.composition)
        item.videoComposition = b.videoComposition
        item.audioMix = b.audioMix
        item.seekingWaitsForVideoCompositionRendering = true
        item.audioTimePitchAlgorithm = .timeDomain
        let vo = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(vo)
        videoOutput = vo
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.transport.loop { self.seek(self.loopRange?()?.0 ?? 0); self.player.rate = 1 } else { self.transport.rate = 0 }
            }
        }
        player.replaceCurrentItem(with: item)
        transport.building = false
        transport.lastError = nil
        // Yeni öğe 0. saniyeden başlar: arama bitene kadar zaman göstergesine dokunma (yoksa oynatma kafası başa sıçrar)
        // ve arama kesilirse kaldığın yere yeniden git.
        let target = min(t, max(0, duration - 0.001))
        seekInFlight = true
        seekGen += 1
        let gen = seekGen
        player.seek(to: cm(target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            MainActor.assumeIsolated {
                guard let self, gen == self.seekGen else { return }
                self.seekInFlight = false
                if let p = self.pendingSeek { self.pendingSeek = nil; self.seek(p) }
                else if !finished || abs(self.player.currentTime().seconds - target) > 0.02 { self.seek(self.transport.time) }
                if rate != 0 { self.player.rate = rate }
            }
        }
    }

    /// Duraklatılmış karede parametre değişikliğini hemen göster.
    private func redraw() {
        guard let b = built, let item = player.currentItem else { return }
        item.videoComposition = b.freshVideoComposition()
    }

    // MARK: Taşıma

    private func cm(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 60000) }

    /// Hızlı sürükleme için birleştirilmiş, kare doğruluğunda arama.
    func seek(_ t: Double) {
        let t = max(0, t)
        transport.time = t
        guard player.currentItem != nil else { return }
        if seekInFlight { pendingSeek = t; return }
        seekInFlight = true
        seekGen += 1
        let gen = seekGen
        player.seek(to: cm(min(t, max(0, duration - 0.0001))), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, gen == self.seekGen else { return }
                self.seekInFlight = false
                if let p = self.pendingSeek { self.pendingSeek = nil; self.seek(p) }
            }
        }
    }

    func play(rate r: Float = 1) {
        stopReverse()
        guard player.currentItem != nil else { return }
        if transport.time >= duration - 0.05 { seek(transport.loop ? (loopRange?()?.0 ?? 0) : 0) }
        player.rate = r
        transport.rate = r
    }

    func pause() {
        stopReverse()
        player.pause()
        transport.rate = 0
        transport.time = player.currentTime().seconds.isFinite ? player.currentTime().seconds : transport.time
    }

    func togglePlay() { transport.playing ? pause() : play() }

    /// L: ileri; tekrar basınca 2×, 4×, 8×.
    func shuttleForward() {
        let r = transport.rate
        play(rate: r <= 0 ? 1 : min(8, r * 2))
    }

    /// J: geri; kompozisyon geri oynatmayı desteklemiyorsa kare kare geri gider.
    func shuttleReverse() {
        let r = transport.rate
        let nr: Float = r >= 0 ? -1 : max(-8, r * 2)
        if let item = player.currentItem, item.canPlayReverse {
            player.rate = nr; transport.rate = nr; return
        }
        player.pause()
        stopReverse()
        transport.rate = nr
        let speed = Double(-nr)
        reverseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = self.transport.time - speed / 24
                if t <= 0 { self.seek(0); self.stopReverse(); self.transport.rate = 0 } else { self.seek(t) }
            }
        }
    }

    private func stopReverse() { reverseTimer?.invalidate(); reverseTimer = nil }
}
