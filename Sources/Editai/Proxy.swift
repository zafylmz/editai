import Foundation
import AVFoundation
import VideoToolbox
import EditaiCore

/// Önizleme için küçük (720p H.264, sık anahtar kare) kopyalar. Render her zaman özgün dosyadan yapılır.
@MainActor @Observable
final class ProxyManager {
    static let shared = ProxyManager()

    struct Job { var progress: Double = 0; var failed: String? }

    /// Önizlemede proxy kullan.
    var enabled: Bool = UserDefaults.standard.object(forKey: "editai.proxy.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "editai.proxy.enabled"); refreshPreview() }
    }
    /// 1080p üstü videolar için içe aktarırken otomatik proxy oluştur.
    var auto: Bool = UserDefaults.standard.object(forKey: "editai.proxy.auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: "editai.proxy.auto") }
    }
    private(set) var jobs: [URL: Job] = [:]
    private(set) var ready: [URL: ProxySource] = [:]
    @ObservationIgnored private var known: Set<URL> = []
    @ObservationIgnored private var queue: [MediaInfo] = []
    @ObservationIgnored private var running = false

    /// Önizleme oluşturucuya verilen eşleme.
    var sources: [URL: ProxySource] { enabled ? ready : [:] }

    var activeSummary: (count: Int, progress: Double)? {
        let act = jobs.values.filter { $0.failed == nil }
        guard !act.isEmpty else { return nil }
        return (act.count, act.map(\.progress).reduce(0, +) / Double(act.count))
    }
    func progress(_ url: URL?) -> Double? {
        guard let url, let j = jobs[url], j.failed == nil else { return nil }
        return j.progress
    }
    func hasProxy(_ url: URL?) -> Bool { url.map { ready[$0] != nil } ?? false }

    static var directory: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai/Proxies", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func proxyURL(for m: MediaInfo) -> URL {
        let attrs = try? FileManager.default.attributesOfItem(atPath: m.url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var h: UInt64 = 1469598103934665603
        for b in "\(m.url.path)|\(m.fileSize)|\(Int(mtime))".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let base = m.url.deletingPathExtension().lastPathComponent.prefix(40).replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("\(base)-\(String(h, radix: 16)).mov")
    }

    func needsProxy(_ m: MediaInfo) -> Bool {
        m.kind == .video && m.width * m.height > Int(Double(1920 * 1080) * 1.1)
    }

    /// Medya listesi değişince: var olan proxy'leri tanı, gerekirse yenilerini sıraya al.
    func sync(_ media: [MediaInfo]) {
        for m in media where m.kind == .video && !known.contains(m.url) {
            known.insert(m.url)
            let dst = Self.proxyURL(for: m)
            if FileManager.default.fileExists(atPath: dst.path) { register(m, dst) }
            else if auto && needsProxy(m) { create(m) }
        }
    }

    func create(_ m: MediaInfo) {
        guard m.kind == .video, ready[m.url] == nil, jobs[m.url] == nil || jobs[m.url]?.failed != nil else { return }
        jobs[m.url] = Job()
        queue.append(m)
        pump()
    }

    func delete(_ m: MediaInfo) {
        try? FileManager.default.removeItem(at: Self.proxyURL(for: m))
        ready[m.url] = nil
        refreshPreview()
    }

    private func register(_ m: MediaInfo, _ dst: URL) {
        Task {
            let a = AVURLAsset(url: dst)
            guard let t = try? await a.loadTracks(withMediaType: .video).first, let sz = try? await t.load(.naturalSize), sz.width > 0 else { return }
            let srcW = Double(max(m.width, m.height)), pW = Double(max(abs(sz.width), abs(sz.height)))
            ready[m.url] = ProxySource(url: dst, scale: max(1, srcW / pW))
            refreshPreview()
        }
    }

    private func pump() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let m = queue.removeFirst()
        Task {
            await export(m)
            running = false
            pump()
        }
    }

    private func export(_ m: MediaInfo) async {
        let dst = Self.proxyURL(for: m)
        let tmp = dst.deletingPathExtension().appendingPathExtension("part.mov")
        try? FileManager.default.removeItem(at: tmp)
        let url = m.url
        do {
            try await Task.detached(priority: .utility) {
                try await Self.transcode(url, to: tmp) { pr in
                    Task { @MainActor in ProxyManager.shared.jobs[url]?.progress = pr }
                }
            }.value
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: tmp, to: dst)
            jobs[m.url] = nil
            register(m, dst)
            EditorModel.shared.flash("Proxy hazır: \(m.name)")
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            jobs[m.url]?.failed = error.localizedDescription
            EditorModel.shared.flash("Proxy oluşturulamadı: \(m.name)")
        }
    }

    /// Hızlı proxy: çözücü kareyi donanımda 720p'ye küçültür, H.264 hız öncelikli ve sık anahtar kareyle (akıcı sürükleme) yazılır.
    /// Ses alınmaz (önizleme sesi özgün dosyadan çalar). Hız çoğunlukla kaynağın okunma hızıyla sınırlıdır.
    nonisolated static func transcode(_ src: URL, to out: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: src)
        guard let vt = try await asset.loadTracks(withMediaType: .video).first else { throw EditaiError.noVideoTrack(src.lastPathComponent) }
        let (size, tr, nfr) = try await vt.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let total = try await asset.load(.duration).seconds
        let sw = abs(size.width), sh = abs(size.height)
        let k = min(1, 1280 / max(sw, sh), 720 / min(sw, sh))
        let w = Int((sw * k / 2).rounded()) * 2, h = Int((sh * k / 2).rounded()) * 2
        let fps = nfr > 0 ? Double(nfr) : 30
        let reader = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: vt, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        o.alwaysCopiesSampleData = false
        reader.add(o)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(Double(w * h) * fps * 0.14),
                AVVideoMaxKeyFrameIntervalKey: 10,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String: true,
            ] as [String: Any]])
        input.transform = tr
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard reader.startReading() else { throw EditaiError.reader(reader.error?.localizedDescription ?? "okuma") }
        guard writer.startWriting() else { throw EditaiError.writer(writer.error?.localizedDescription ?? "yazma") }
        writer.startSession(atSourceTime: .zero)
        var last = Date.distantPast
        while let sb = o.copyNextSampleBuffer() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw EditaiError.writer(writer.error?.localizedDescription ?? "yazma") }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            input.append(sb)
            if Date().timeIntervalSince(last) > 0.25 {
                last = Date()
                progress(min(0.99, CMSampleBufferGetPresentationTimeStamp(sb).seconds / max(0.001, total)))
            }
        }
        if reader.status == .failed { throw EditaiError.reader(reader.error?.localizedDescription ?? "okuma") }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw EditaiError.writer(writer.error?.localizedDescription ?? "proxy yazılamadı") }
        progress(1)
    }

    func refreshPreview() {
        let model = EditorModel.shared
        model.preview.update(model.project, quality: model.previewQuality)
    }
}
