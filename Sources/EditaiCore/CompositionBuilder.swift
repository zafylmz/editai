import Foundation
import AVFoundation
import CoreImage

public enum PipelineDepth: Sendable {
    case sdr8, deep
    var compositorClass: AVVideoCompositing.Type { self == .deep ? EditaiDeepCompositor.self : EditaiCompositor.self }
    public var pixelFormat: OSType { self == .deep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA }
}

public struct BuiltComposition: @unchecked Sendable {
    public let composition: AVMutableComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVMutableAudioMix
    public let box: GraphBox
    public let videoTracks: [AVMutableCompositionTrack]
    public let audioTracks: [AVMutableCompositionTrack]
    let configuration: AVVideoComposition.Configuration
    public var duration: CMTime { composition.duration }
    /// Aynı talimatlarla yeni bir nesne: oynatıcıya atanınca duraklatılmış kare yeniden çizilir.
    public func freshVideoComposition() -> AVVideoComposition { AVVideoComposition(configuration: configuration) }

    /// Yapı değişmeden yalnızca görünüm ayarları değiştiyse yeniden derlemeden günceller.
    public func update(project: Project) { box.graph = box.graph.with(project: project) }
}

/// Önizlemede kaynağın yerine kullanılan küçük kopya (proxy).
public struct ProxySource: Sendable, Hashable {
    public let url: URL
    /// Kaynak genişliği / proxy genişliği (≥ 1).
    public let scale: Double
    public init(url: URL, scale: Double) { self.url = url; self.scale = scale }
}

public enum CompositionBuilder {
    static let ts: CMTimeScale = 60000
    static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: ts) }

    /// Yapısal değişiklikleri (klip konumları, izler, kaynaklar) özetleyen anahtar; değişmezse yeniden derleme gerekmez.
    public static func structureKey(_ p: Project, previewScale: Double, proxies: [URL: ProxySource] = [:]) -> Int {
        var h = Hasher()
        for k in proxies.keys.map(\.path).sorted() { h.combine(k) }
        h.combine(p.width); h.combine(p.height); h.combine(p.fps); h.combine(previewScale)
        for t in p.videoTracks { h.combine(t.hidden); for c in t.clips { h.combine(c.id); h.combine(c.start); h.combine(c.inPoint); h.combine(c.outPoint); h.combine(c.speed); h.combine(c.mediaURL); h.combine(c.transitionIn); h.combine(c.transitionOut) } ; h.combine(-1) }
        for t in p.audioTracks { h.combine(t.muted); h.combine(t.solo); h.combine(t.volumeDB); for c in t.clips { h.combine(c) }; h.combine(-2) }
        return h.finalize()
    }

    public static func build(_ p: Project, previewScale: Double = 1, depth: PipelineDepth = .sdr8, proxies: [URL: ProxySource] = [:], hdr: Bool = false) async throws -> BuiltComposition {
        let total = p.duration
        guard total > 0.001 else { throw EditaiError.emptyProject }
        let comp = AVMutableComposition()
        let assets = AssetCache()

        // Dolgu izi: kompozisyonun her zaman tam süre boyunca karesi olsun diye.
        let blankURL = try await BlankVideo.url()
        let blank = AVURLAsset(url: blankURL)
        guard let blankTrack = try await blank.loadTracks(withMediaType: .video).first,
              let filler = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw EditaiError.reader("dolgu izi") }
        let blankDur = try await blank.load(.duration)
        try filler.insertTimeRange(CMTimeRange(start: .zero, duration: blankDur), of: blankTrack, at: .zero)
        filler.scaleTimeRange(CMTimeRange(start: .zero, duration: blankDur), toDuration: cm(total))

        var trackForClip: [UUID: CMPersistentTrackID] = [:]
        var orientation: [UUID: CGAffineTransform] = [:]
        var proxyScale: [UUID: Double] = [:]
        var intervals: [(Double, Double, CMPersistentTrackID)] = []
        var videoSubs: [AVMutableCompositionTrack] = [filler]

        // Video
        for track in p.videoTracks where !track.hidden {
            var subs: [(AVMutableCompositionTrack, Double)] = []
            let clips = track.clips
            for (i, c) in clips.enumerated() where c.kind == .video {
                // Sıfır uzunlukta parça AVFoundation'da tüm kurulumu düşürür (-11800): atla.
                guard let orig = c.mediaURL, c.duration > 0.001, c.outPoint - c.inPoint > 0.001 else { continue }
                let px = proxies[orig]
                let url = px?.url ?? orig
                guard let (srcTrack, pref) = try await assets.videoTrack(url) else { throw EditaiError.noVideoTrack(url.lastPathComponent) }
                if let px { proxyScale[c.id] = px.scale }
                var pre = 0.0, post = 0.0
                if i > 0, abs(clips[i - 1].end - c.start) < 0.002, let s = c.transitionIn ?? clips[i - 1].transitionOut { pre = min(s.duration / 2, c.headHandle) }
                if i + 1 < clips.count, abs(clips[i + 1].start - c.end) < 0.002, let s = clips[i + 1].transitionIn ?? c.transitionOut { post = min(s.duration / 2, c.tailHandle) }
                let s0 = c.start - pre, s1 = c.end + post
                let srcStart = c.inPoint - pre * c.speed, srcEnd = c.outPoint + post * c.speed
                var slot = subs.firstIndex { $0.1 <= s0 + 1e-6 }
                if slot == nil {
                    guard let t = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                    subs.append((t, 0)); videoSubs.append(t); slot = subs.count - 1
                }
                let (sub, cursor) = subs[slot!]
                if s0 > cursor + 1e-6 { sub.insertEmptyTimeRange(CMTimeRange(start: cm(cursor), end: cm(s0))) }
                let srcRange = CMTimeRange(start: cm(srcStart), end: cm(srcEnd))
                try sub.insertTimeRange(srcRange, of: srcTrack, at: cm(s0))
                if abs(c.speed - 1) > 1e-6 { sub.scaleTimeRange(CMTimeRange(start: cm(s0), duration: srcRange.duration), toDuration: cm(s1 - s0)) }
                subs[slot!].1 = s1
                trackForClip[c.id] = sub.trackID
                orientation[c.id] = pref
                intervals.append((s0, s1, sub.trackID))
            }
        }

        // Ses
        let mix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        var audioSubs: [AVMutableCompositionTrack] = []
        let anySolo = p.audioTracks.contains { $0.solo }
        for track in p.audioTracks where !track.muted && (!anySolo || track.solo) {
            var subs: [(AVMutableCompositionTrack, Double, AVMutableAudioMixInputParameters)] = []
            var boost: [ObjectIdentifier: Double] = [:]
            var subClips: [ObjectIdentifier: [Clip]] = [:]
            for c in track.clips.sorted(by: { $0.start < $1.start }) where c.kind == .audio {
                guard c.duration > 0.001, c.outPoint - c.inPoint > 0.001, let url = c.mediaURL, let srcTrack = try await assets.audioTrack(url) else { continue }
                var slot = subs.firstIndex { $0.1 <= c.start + 1e-6 }
                if slot == nil {
                    guard let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                    let pr = AVMutableAudioMixInputParameters(track: t)
                    pr.audioTimePitchAlgorithm = .spectral
                    subs.append((t, 0, pr)); audioSubs.append(t); params.append(pr); slot = subs.count - 1
                }
                let (sub, cursor, pr) = subs[slot!]
                if c.start > cursor + 1e-6 { sub.insertEmptyTimeRange(CMTimeRange(start: cm(cursor), end: cm(c.start))) }
                let srcRange = CMTimeRange(start: cm(c.inPoint), end: cm(c.outPoint))
                try sub.insertTimeRange(srcRange, of: srcTrack, at: cm(c.start))
                if abs(c.speed - 1) > 1e-6 { sub.scaleTimeRange(CMTimeRange(start: cm(c.start), duration: srcRange.duration), toDuration: cm(c.duration)) }
                subs[slot!].1 = c.end
                let key = ObjectIdentifier(pr)
                boost[key] = max(boost[key] ?? 1, peakGain(c, trackDB: track.volumeDB))
                subClips[key, default: []].append(c)
            }
            // 0 dB üstü: iz başına sabit yükseltme (musluk) + düzey rampaları o orana bölünür.
            for (_, _, pr) in subs {
                let key = ObjectIdentifier(pr)
                let b = boost[key] ?? 1
                if b > 1.0001, let tap = GainTap.make(gain: Float(b)) { pr.audioTapProcessor = tap }
                for c in subClips[key] ?? [] { volumeRamps(pr, c, trackDB: track.volumeDB, boost: b) }
            }
        }
        mix.inputParameters = params

        // Talimatlar: her aralıkta yalnızca gereken izler çözülür.
        let end = comp.duration.seconds
        var cuts = Set<Double>([0, end])
        for (a, b, _) in intervals { if a > 0 && a < end { cuts.insert(a) }; if b > 0 && b < end { cuts.insert(b) } }
        let sorted = cuts.sorted()
        let scale = min(1, max(0.1, previewScale))
        let rw = Int((Double(p.width) * scale / 2).rounded()) * 2, rh = Int((Double(p.height) * scale / 2).rounded()) * 2
        let graph = RenderGraph(project: p, renderSize: CGSize(width: rw, height: rh), previewScale: scale, trackForClip: trackForClip, orientation: orientation, proxyScale: proxyScale, hdr: hdr)
        let box = GraphBox(graph)
        var instructions: [EditaiInstruction] = []
        var prevEnd = CMTime.zero
        for k in 0..<(sorted.count - 1) {
            let a = sorted[k], b = sorted[k + 1]
            let endT = k == sorted.count - 2 ? comp.duration : cm(b)
            guard CMTimeCompare(endT, prevEnd) > 0 else { continue }
            let need = intervals.filter { $0.0 < b - 1e-6 && $0.1 > a + 1e-6 }.map(\.2)
            instructions.append(EditaiInstruction(timeRange: CMTimeRange(start: prevEnd, end: endT), tracks: Array(Set(need)).sorted(), box: box))
            prevEnd = endT
        }
        let fd = p.frameDurationRational
        let config = AVVideoComposition.Configuration(
            colorPrimaries: hdr ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2,
            colorTransferFunction: hdr ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_ITU_R_709_2,
            colorYCbCrMatrix: hdr ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2,
            customVideoCompositorClass: depth.compositorClass,
            frameDuration: CMTime(value: fd.value, timescale: fd.timescale),
            instructions: instructions,
            renderSize: CGSize(width: rw, height: rh))
        let vc = AVVideoComposition(configuration: config)
        return BuiltComposition(composition: comp, videoComposition: vc, audioMix: mix, box: box, videoTracks: videoSubs, audioTracks: audioSubs, configuration: config)
    }

    /// Klip ses düzeyi, anahtar kareler ve açılış/kapanış rampaları.
    /// Klibin ulaştığı en yüksek doğrusal kazanç.
    static func peakGain(_ c: Clip, trackDB: Double) -> Double {
        let db = max(c.volumeDB.value, c.volumeDB.keys.map(\.v).max() ?? -.infinity) + trackDB
        return pow(10, db / 20)
    }

    static func volumeRamps(_ pr: AVMutableAudioMixInputParameters, _ c: Clip, trackDB: Double, boost: Double = 1) {
        let d = c.duration
        func gain(_ lt: Double) -> Float {
            var g = pow(10, (c.volumeDB.at(lt) + trackDB) / 20) / boost
            if c.audioFadeIn > 0 { g *= min(1, lt / c.audioFadeIn) }
            if c.audioFadeOut > 0 { g *= min(1, max(0, (d - lt) / c.audioFadeOut)) }
            return Float(min(1, max(0, g)))
        }
        let animated = c.volumeDB.isAnimated || c.audioFadeIn > 0 || c.audioFadeOut > 0
        if !animated { pr.setVolume(gain(0), at: cm(c.start)); return }
        var pts: [Double] = []
        let step = 0.05
        var x = 0.0
        while x < d { pts.append(x); x += step }
        pts.append(d)
        for k in 0..<(pts.count - 1) {
            pr.setVolumeRamp(fromStartVolume: gain(pts[k]), toEndVolume: gain(pts[k + 1]), timeRange: CMTimeRange(start: cm(c.start + pts[k]), end: cm(c.start + pts[k + 1])))
        }
    }
}

/// Kaynak dosyaları bir derleme boyunca bir kez yükler.
final class AssetCache {
    private var video: [URL: (AVAssetTrack, CGAffineTransform)?] = [:]
    private var audio: [URL: AVAssetTrack?] = [:]
    private var assets: [URL: AVURLAsset] = [:]
    private func asset(_ url: URL) -> AVURLAsset {
        if let a = assets[url] { return a }
        let a = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]); assets[url] = a; return a
    }
    func videoTrack(_ url: URL) async throws -> (AVAssetTrack, CGAffineTransform)? {
        if let v = video[url] { return v }
        guard FileManager.default.fileExists(atPath: url.path) else { throw EditaiError.missingFile(url.lastPathComponent) }
        let r: (AVAssetTrack, CGAffineTransform)?
        if let t = try await asset(url).loadTracks(withMediaType: .video).first { r = (t, try await t.load(.preferredTransform)) } else { r = nil }
        video[url] = r; return r
    }
    func audioTrack(_ url: URL) async throws -> AVAssetTrack? {
        if let v = audio[url] { return v }
        guard FileManager.default.fileExists(atPath: url.path) else { throw EditaiError.missingFile(url.lastPathComponent) }
        let t = try await asset(url).loadTracks(withMediaType: .audio).first
        audio[url] = t; return t
    }
}

/// Kompozisyonu tam süreye yaymak için kullanılan küçük siyah video.
enum BlankVideo {
    private static let lock = NSLock()
    static func url() async throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai", isDirectory: true)
        let url = dir.appendingPathComponent("blank-v1.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent("blank-\(UUID().uuidString).mov")
        let w = try AVAssetWriter(outputURL: tmp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        w.add(input)
        guard w.startWriting() else { throw EditaiError.writer(w.error?.localizedDescription ?? "boş video") }
        w.startSession(atSourceTime: .zero)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        if let pb { CVPixelBufferLockBaseAddress(pb, []); memset(CVPixelBufferGetBaseAddress(pb), 0, CVPixelBufferGetDataSize(pb)); CVPixelBufferUnlockBaseAddress(pb, []) }
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
        if let pb { ad.append(pb, withPresentationTime: .zero) }
        input.markAsFinished()
        w.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await w.finishWriting()
        try lock.withLock {
            if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: tmp, to: url) } else { try? FileManager.default.removeItem(at: tmp) }
        }
        return url
    }
}
