import Foundation
import AVFoundation
import VideoToolbox

// MARK: - Settings

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case h264, hevc, hevc10, proresProxy, proresLT, prores422, proresHQ, prores4444, prores4444XQ
    public var title: String {
        switch self {
        case .h264: return "H.264 (High)"; case .hevc: return "HEVC 8-bit"; case .hevc10: return "HEVC 10-bit (Main10)"
        case .proresProxy: return "ProRes 422 Proxy"; case .proresLT: return "ProRes 422 LT"; case .prores422: return "ProRes 422"
        case .proresHQ: return "ProRes 422 HQ"; case .prores4444: return "ProRes 4444"; case .prores4444XQ: return "ProRes 4444 XQ"
        }
    }
    var cmType: CMVideoCodecType {
        switch self {
        case .h264: return kCMVideoCodecType_H264; case .hevc, .hevc10: return kCMVideoCodecType_HEVC
        case .proresProxy: return kCMVideoCodecType_AppleProRes422Proxy; case .proresLT: return kCMVideoCodecType_AppleProRes422LT
        case .prores422: return kCMVideoCodecType_AppleProRes422; case .proresHQ: return kCMVideoCodecType_AppleProRes422HQ
        case .prores4444: return kCMVideoCodecType_AppleProRes4444; case .prores4444XQ: return kCMVideoCodecType_AppleProRes4444XQ
        }
    }
    public var isProRes: Bool { rawValue.hasPrefix("prores") }
    public var depth: PipelineDepth { (self == .h264 || self == .hevc) ? .sdr8 : .deep }
}

public enum RateControl: String, Codable, CaseIterable, Sendable {
    case quality, vbr, cbr
    public var title: String { switch self { case .quality: return "Sabit kalite"; case .vbr: return "Değişken bit hızı (VBR)"; case .cbr: return "Sabit bit hızı (CBR)" } }
}
public enum AudioFormat: String, Codable, CaseIterable, Sendable {
    case aac, pcm, none
    public var title: String { switch self { case .aac: return "AAC-LC"; case .pcm: return "PCM 24-bit (sıkıştırmasız)"; case .none: return "Ses yok" } }
}
public enum Container: String, Codable, CaseIterable, Sendable { case mp4, mov
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    public var ext: String { rawValue }
}

public struct ExportSettings: Codable, Hashable, Sendable {
    public var codec: VideoCodec = .h264
    public var container: Container = .mp4
    public var width = 1920
    public var height = 1080
    public var fps: Double = 30
    public var rate: RateControl = .vbr
    public var quality: Double = 0.75
    public var bitrateMbps: Double = 12
    public var maxBitrateMbps: Double = 18
    public var keyframeSeconds: Double = 1
    public var audio: AudioFormat = .aac
    public var audioKbps = 320
    public var rangeStart: Double?
    public var rangeEnd: Double?
    /// HDR (HLG, BT.2020) çıktı; yalnızca HEVC 10-bit ve ProRes ile.
    public var hdr: Bool? = nil
    public var isHDR: Bool { (hdr ?? false) && codec != .h264 && codec != .hevc }
    public init() {}

    public var estimatedMbps: Double? {
        switch codec {
        case .h264, .hevc, .hevc10: return rate == .quality ? nil : bitrateMbps
        default:
            // Apple ProRes teknik belgesindeki 1080p30 değerlerinden piksel sayısıyla ölçeklenmiş yaklaşık değerler.
            let base: Double = [.proresProxy: 45, .proresLT: 102, .prores422: 147, .proresHQ: 220, .prores4444: 330, .prores4444XQ: 500][codec] ?? 147
            return base * Double(width * height) / (1920 * 1080) * fps / 30
        }
    }
}

public struct ExportPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let group: String
    public let name: String
    public let detail: String
    public let settings: ExportSettings
}

public enum AudioLimits {
    /// Apple AAC-LC kodlayıcısının 48 kHz stereo için kabul ettiği bit hızları (kb/sn).
    public static let aacStereo48k: [Int] = {
        let inF = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let outF = AVAudioFormat(streamDescription: &d), let c = AVAudioConverter(from: inF, to: outF), let r = c.applicableEncodeBitRates, !r.isEmpty else { return [128, 192, 256, 320] }
        return r.map { $0.intValue / 1000 }
    }()
}

public enum ExportPresets {
    /// YouTube'un "Önerilen yükleme kodlama ayarları" sayfasındaki SDR bit hızları (Mb/sn): (standart 24-30 fps, yüksek 48-60 fps).
    public static let youtubeSDR: [(height: Int, std: Double, high: Double)] = [(2160, 45, 68), (1440, 16, 24), (1080, 8, 12), (720, 5, 7.5)]
    /// Aynı sayfadaki HDR bit hızları (aralığın üst ucu).
    public static let youtubeHDR: [(height: Int, std: Double, high: Double)] = [(2160, 56, 85), (1440, 20, 30), (1080, 10, 15), (720, 6.5, 9.5)]

    public static func all(for p: Project) -> [ExportPreset] {
        var list: [ExportPreset] = []
        let hfr = p.fps > 31
        let aspect = Double(p.width) / Double(p.height)
        for yt in youtubeSDR {
            var s = ExportSettings()
            s.codec = .h264; s.container = .mp4; s.rate = .vbr; s.fps = p.fps
            s.height = yt.height; s.width = Int((Double(yt.height) * aspect / 2).rounded()) * 2
            if aspect < 1 { s.width = yt.height; s.height = Int((Double(yt.height) / aspect / 2).rounded()) * 2 }
            s.bitrateMbps = hfr ? yt.high : yt.std; s.maxBitrateMbps = s.bitrateMbps * 1.5
            s.keyframeSeconds = 0.5; s.audio = .aac; s.audioKbps = 320
            let label = yt.height == 2160 ? "4K (2160p)" : "\(yt.height)p"
            list.append(ExportPreset(id: "yt\(yt.height)", group: "YouTube", name: "YouTube \(label)", detail: "H.264 High · \(fmt(s.bitrateMbps)) Mb/sn (YouTube önerisi, \(hfr ? "48–60" : "24–30") fps) · AAC 320 kb/sn", settings: s))
        }
        do {
            var s = ExportSettings(); s.codec = .hevc10; s.container = .mp4; s.rate = .vbr; s.fps = p.fps; s.width = p.width; s.height = p.height
            let yt = youtubeSDR.min { abs($0.height - min(p.width, p.height)) < abs($1.height - min(p.width, p.height)) }!
            s.bitrateMbps = (hfr ? yt.high : yt.std) * 1.5; s.maxBitrateMbps = s.bitrateMbps * 1.5; s.keyframeSeconds = 0.5; s.audioKbps = 320
            list.append(ExportPreset(id: "ytHEVC", group: "YouTube", name: "YouTube yüksek kalite (HEVC 10-bit)", detail: "Sekans çözünürlüğü · \(fmt(s.bitrateMbps)) Mb/sn · daha az bantlaşma", settings: s))
        }
        for yt in youtubeHDR {
            var s = ExportSettings()
            s.codec = .hevc10; s.container = .mp4; s.rate = .vbr; s.fps = p.fps; s.hdr = true
            s.height = yt.height; s.width = Int((Double(yt.height) * aspect / 2).rounded()) * 2
            if aspect < 1 { s.width = yt.height; s.height = Int((Double(yt.height) / aspect / 2).rounded()) * 2 }
            s.bitrateMbps = hfr ? yt.high : yt.std; s.maxBitrateMbps = s.bitrateMbps * 1.5
            s.keyframeSeconds = 0.5; s.audio = .aac; s.audioKbps = 320
            let label = yt.height == 2160 ? "4K (2160p)" : "\(yt.height)p"
            list.append(ExportPreset(id: "ytHDR\(yt.height)", group: "YouTube HDR", name: "YouTube HDR \(label)", detail: "HEVC 10-bit · HLG / BT.2020 · \(fmt(s.bitrateMbps)) Mb/sn (YouTube HDR önerisi) · AAC 320 kb/sn", settings: s))
        }
        do {
            var s = ExportSettings(); s.codec = .h264; s.container = .mp4; s.rate = .vbr; s.fps = p.fps
            s.width = 1080; s.height = 1920; s.bitrateMbps = 16; s.maxBitrateMbps = 24; s.audioKbps = 320
            list.append(ExportPreset(id: "vertical", group: "Sosyal medya", name: "Reels / TikTok / Shorts (1080×1920)", detail: "H.264 · 16 Mb/sn · dikey (Editai önerisi)", settings: s))
            s.width = 1080; s.height = 1080; s.bitrateMbps = 12; s.maxBitrateMbps = 18
            list.append(ExportPreset(id: "square", group: "Sosyal medya", name: "Kare gönderi (1080×1080)", detail: "H.264 · 12 Mb/sn", settings: s))
            s.width = 1080; s.height = 1350
            list.append(ExportPreset(id: "portrait45", group: "Sosyal medya", name: "Instagram dikey (1080×1350)", detail: "H.264 · 12 Mb/sn", settings: s))
        }
        do {
            var s = ExportSettings(); s.codec = .hevc10; s.container = .mov; s.rate = .quality; s.quality = 0.8; s.fps = p.fps; s.width = p.width; s.height = p.height
            list.append(ExportPreset(id: "hevcQ", group: "Genel", name: "HEVC 10-bit · yüksek kalite", detail: "Sabit kalite 80 · Apple cihazları ve arşiv için en verimli", settings: s))
            s.codec = .h264; s.container = .mp4; s.rate = .vbr; s.bitrateMbps = Double(p.height) >= 2000 ? 40 : 16; s.maxBitrateMbps = s.bitrateMbps * 1.5
            list.append(ExportPreset(id: "h264", group: "Genel", name: "H.264 · en uyumlu", detail: "\(fmt(s.bitrateMbps)) Mb/sn · her cihazda açılır", settings: s))
            s.width = (p.width / 4) * 2; s.height = (p.height / 4) * 2; s.bitrateMbps = 4; s.maxBitrateMbps = 6
            list.append(ExportPreset(id: "draft", group: "Genel", name: "Hızlı taslak (yarım çözünürlük)", detail: "H.264 · 4 Mb/sn · onay için hızlı paylaşım", settings: s))
        }
        for (id, c, d) in [("proresHQ", VideoCodec.proresHQ, "Renk düzeltme, arşiv ve başka programa aktarım"), ("prores422", .prores422, "Daha küçük usta kopya"), ("prores4444", .prores4444, "En yüksek kalite, saydamlık desteği")] {
            var s = ExportSettings(); s.codec = c; s.container = .mov; s.fps = p.fps; s.width = p.width; s.height = p.height; s.audio = .pcm
            list.append(ExportPreset(id: id, group: "Usta kopya (master)", name: c.title, detail: d + " · PCM 24-bit ses", settings: s))
        }
        return list
    }
    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

// MARK: - VideoToolbox encoder

final class VideoEncoder {
    let session: VTCompressionSession
    private let lock = NSLock()
    private var out: [CMSampleBuffer] = []
    private var inFlight = 0
    private let sema = DispatchSemaphore(value: 0)
    private(set) var failure: OSStatus = noErr
    private(set) var log: [String] = []
    private(set) var hardware = false
    private(set) var flushed = false

    init(_ s: ExportSettings) throws {
        var sess: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
        var st = VTCompressionSessionCreate(allocator: nil, width: Int32(s.width), height: Int32(s.height), codecType: s.codec.cmType, encoderSpecification: spec,
                                            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &sess)
        if st != noErr {
            log.append("Donanım kodlayıcı açılamadı (\(st)), yazılım kodlayıcıya geçildi")
            st = VTCompressionSessionCreate(allocator: nil, width: Int32(s.width), height: Int32(s.height), codecType: s.codec.cmType, encoderSpecification: nil,
                                            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &sess)
        }
        guard st == noErr, let sess else { throw EditaiError.encoder("Oturum oluşturulamadı (\(st))") }
        session = sess
        if let hw = copy(kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder) as? Bool { hardware = hw }
        log.append(hardware ? "Kodlayıcı: \(s.codec.title), donanım (medya motoru)" : "Kodlayıcı: \(s.codec.title), yazılım")
        configure(s)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }
    deinit { VTCompressionSessionInvalidate(session) }

    private func copy(_ key: CFString) -> Any? {
        var v: CFTypeRef?
        let st = withUnsafeMutablePointer(to: &v) { VTSessionCopyProperty(session, key: key, allocator: nil, valueOut: UnsafeMutableRawPointer($0)) }
        return st == noErr ? v : nil
    }
    @discardableResult private func set(_ key: CFString, _ value: CFTypeRef, _ label: String) -> Bool {
        let st = VTSessionSetProperty(session, key: key, value: value)
        log.append(st == noErr ? "\(label): ✓" : "\(label): desteklenmiyor (\(st))")
        return st == noErr
    }

    /// SDK'da olmayabilecek bir VideoToolbox sabitini çalışma anında bulur.
    static func runtimeKey(_ name: String) -> CFString? {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return p.assumingMemoryBound(to: CFString?.self).pointee
    }

    private func configure(_ s: ExportSettings) {
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse, "Gerçek zamanlı değil (en iyi kalite)")
        set(kVTCompressionPropertyKey_ExpectedFrameRate, s.fps as CFNumber, "Kare hızı \(s.fps)")
        if s.isHDR {
            set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_2020, "Renk: BT.2020 (HDR)")
            set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_2100_HLG, "Aktarım: HLG")
            set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_2020, "Matris: BT.2020")
        } else {
            set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2, "Renk: BT.709")
            set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2, "Aktarım: BT.709")
            set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2, "Matris: BT.709")
        }
        guard !s.codec.isProRes else { return }
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanTrue, "B-kareler")
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, s.keyframeSeconds as CFNumber, "Anahtar kare aralığı \(s.keyframeSeconds) sn")
        let profile: CFString = s.codec == .h264 ? kVTProfileLevel_H264_High_AutoLevel : s.codec == .hevc10 ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        set(kVTCompressionPropertyKey_ProfileLevel, profile, "Profil \(profile)")
        if s.codec == .h264 { set(kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC, "CABAC") }
        // Not: M4 + macOS 26.6'da H.264'e ve HLG (HDR) HEVC'ye HighQuality sözlüğü uygulanınca oturum bozuluyor (-17691); yalnızca SDR HEVC'de kullanılır.
        if s.codec != .h264, !s.isHDR, let presets = copy(kVTCompressionPropertyKey_SupportedPresetDictionaries) as? [String: Any],
           let hq = presets[kVTCompressionPreset_HighQuality as String] as? [String: Any] {
            let st = VTSessionSetProperties(session, propertyDictionary: hq as CFDictionary)
            log.append(st == noErr ? "Hazır ayar: HighQuality ✓" : "Hazır ayar: HighQuality uygulanamadı (\(st))")
        }
        switch s.rate {
        case .quality:
            // macOS 27 anahtarı çalışma anında aranır: eski SDK ile de derlenir, yeni sistemde yine kullanılır.
            if let cqf = Self.runtimeKey("kVTCompressionPropertyKey_ConstantQualityFactor"),
               set(cqf, s.quality as CFNumber, "Sabit kalite faktörü \(s.quality)") {
            } else {
                set(kVTCompressionPropertyKey_Quality, s.quality as CFNumber, "Kalite \(s.quality)")
            }
        case .vbr:
            set(kVTCompressionPropertyKey_AverageBitRate, Int(s.bitrateMbps * 1_000_000) as CFNumber, "Ortalama bit hızı \(s.bitrateMbps) Mb/sn")
            let bytes = s.maxBitrateMbps * 1_000_000 / 8
            set(kVTCompressionPropertyKey_DataRateLimits, [bytes, 1.0] as CFArray, "Tepe bit hızı \(s.maxBitrateMbps) Mb/sn")
        case .cbr:
            if !set(kVTCompressionPropertyKey_ConstantBitRate, Int(s.bitrateMbps * 1_000_000) as CFNumber, "Sabit bit hızı \(s.bitrateMbps) Mb/sn") {
                set(kVTCompressionPropertyKey_AverageBitRate, Int(s.bitrateMbps * 1_000_000) as CFNumber, "Ortalama bit hızı \(s.bitrateMbps) Mb/sn")
            }
        }
    }

    func encode(_ pb: CVPixelBuffer, pts: CMTime, duration: CMTime) throws {
        lock.lock(); inFlight += 1; lock.unlock()
        let st = VTCompressionSessionEncodeFrame(session, imageBuffer: pb, presentationTimeStamp: pts, duration: duration, frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sb in
            guard let self else { return }
            self.lock.lock()
            self.inFlight -= 1
            if status != noErr { self.failure = status } else if let sb { self.out.append(sb) }
            self.lock.unlock()
            self.sema.signal()
        }
        if st != noErr { lock.lock(); inFlight -= 1; lock.unlock(); throw EditaiError.encoder("Kare kodlanamadı (\(st))") }
    }
    func pop() throws -> CMSampleBuffer? {
        lock.lock(); defer { lock.unlock() }
        if failure != noErr { throw EditaiError.encoder("Kodlama hatası (\(failure))") }
        return out.isEmpty ? nil : out.removeFirst()
    }
    /// Kodlayıcının ileri bakış (lookahead) için kare biriktirmesine izin verir; yalnızca çok kare birikince kısa süre bekler.
    func waitIfBusy(limit: Int) {
        lock.lock(); let busy = inFlight >= limit && out.isEmpty; lock.unlock()
        if busy { _ = sema.wait(timeout: .now() + .milliseconds(50)) }
    }
    func flush() { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid); flushed = true }
}

// MARK: - Export engine

public struct ExportResult: Sendable {
    public let url: URL
    public let seconds: Double
    public let mediaDuration: Double
    public let fileSize: Int64
    public let hardware: Bool
    public let log: [String]
    public var realtimeFactor: Double { mediaDuration / max(0.001, seconds) }
}

private final class Once { private var done = false; private let l = NSLock(); func run(_ f: () -> Void) { l.lock(); defer { l.unlock() }; if !done { done = true; f() } } }

public final class ExportEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    public func export(project: Project, settings: ExportSettings, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> ExportResult {
        var p = project
        // Sekansı çıktı boyutuna uyarla (her şey oransal tutulduğu için doğrudan ölçeklenir).
        p.width = settings.width; p.height = settings.height; p.fps = settings.fps
        let built = try await CompositionBuilder.build(p, previewScale: 1, depth: settings.codec.depth, hdr: settings.isHDR)
        return try await withCheckedThrowingContinuation { cont in
            Thread.detachNewThread { [self] in
                do { cont.resume(returning: try self.run(built, settings, url, progress)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    private func run(_ b: BuiltComposition, _ s: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) throws -> ExportResult {
        let t0 = Date()
        try? FileManager.default.removeItem(at: url)
        let full = b.composition.duration
        let start = CompositionBuilder.cm(max(0, s.rangeStart ?? 0))
        var end = s.rangeEnd.map { CompositionBuilder.cm($0) } ?? full
        if CMTimeCompare(end, full) > 0 { end = full }
        guard CMTimeCompare(end, start) > 0 else { throw EditaiError.emptyProject }
        let range = CMTimeRange(start: start, end: end)

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: b.composition) } catch { throw EditaiError.reader(error.localizedDescription) }
        reader.timeRange = range
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: b.videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: s.codec.depth.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true])
        vOut.videoComposition = b.videoComposition
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)
        var aOut: AVAssetReaderAudioMixOutput?
        if s.audio != .none && !b.audioTracks.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: b.audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
            o.audioMix = b.audioMix
            o.audioTimePitchAlgorithm = .spectral
            o.alwaysCopiesSampleData = false
            reader.add(o); aOut = o
        }
        guard reader.startReading() else { throw EditaiError.reader(reader.error?.localizedDescription ?? "bilinmiyor") }

        let enc = try VideoEncoder(s)
        var readerDone = false
        func next() throws -> CMSampleBuffer? {
            while true {
                if isCancelled { return nil }
                if let sb = try enc.pop() { return sb }
                if enc.flushed { return nil }
                if readerDone { enc.flush(); continue }
                if let sb = vOut.copyNextSampleBuffer() {
                    if let pb = CMSampleBufferGetImageBuffer(sb) {
                        try enc.encode(pb, pts: CMSampleBufferGetPresentationTimeStamp(sb), duration: CMSampleBufferGetDuration(sb))
                        enc.waitIfBusy(limit: 48)
                    }
                } else {
                    if reader.status == .failed { throw EditaiError.reader(reader.error?.localizedDescription ?? "okuma hatası") }
                    readerDone = true
                }
            }
        }
        guard let first = try next() else { throw isCancelled ? EditaiError.cancelled : EditaiError.encoder("Hiç kare üretilmedi") }

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: s.codec.isProRes ? .mov : s.container.fileType) } catch { throw EditaiError.writer(error.localizedDescription) }
        writer.shouldOptimizeForNetworkUse = !s.codec.isProRes
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(first))
        vIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(vIn) else { throw EditaiError.writer("Video izi eklenemedi") }
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        var log = enc.log
        if let _ = aOut {
            var settings: [String: Any]
            if s.audio == .pcm {
                settings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                log.append("Ses: PCM 24-bit 48 kHz")
            } else {
                let allowed = AudioLimits.aacStereo48k
                let kbps = allowed.filter { $0 <= s.audioKbps }.max() ?? 256
                settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: kbps * 1000]
                log.append(kbps == s.audioKbps ? "Ses: AAC-LC \(kbps) kb/sn 48 kHz" : "Ses: AAC-LC \(kbps) kb/sn (Apple AAC kodlayıcısının stereo üst sınırı)")
            }
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            i.expectsMediaDataInRealTime = false
            if writer.canAdd(i) { writer.add(i); aIn = i }
        }
        guard writer.startWriting() else { throw EditaiError.writer(writer.error?.localizedDescription ?? "başlatılamadı") }
        writer.startSession(atSourceTime: start)

        let group = DispatchGroup()
        let total = range.duration.seconds
        var pending: CMSampleBuffer? = first
        var failure: Error?
        let failLock = NSLock()
        func fail(_ e: Error) { failLock.lock(); if failure == nil { failure = e }; failLock.unlock() }

        group.enter()
        let vOnce = Once()
        vIn.requestMediaDataWhenReady(on: DispatchQueue(label: "editai.export.video")) {
            while vIn.isReadyForMoreMediaData {
                do {
                    let sb: CMSampleBuffer?
                    if let p = pending { sb = p; pending = nil } else { sb = try next() }
                    guard let sb else { vOnce.run { vIn.markAsFinished(); group.leave() }; return }
                    if !vIn.append(sb) { fail(EditaiError.writer(writer.error?.localizedDescription ?? "video yazılamadı")); vOnce.run { vIn.markAsFinished(); group.leave() }; return }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds - start.seconds
                    progress(min(1, max(0, pts / total)))
                } catch { fail(error); vOnce.run { vIn.markAsFinished(); group.leave() }; return }
            }
        }
        if let aIn, let aOut {
            group.enter()
            let aOnce = Once()
            aIn.requestMediaDataWhenReady(on: DispatchQueue(label: "editai.export.audio")) {
                while aIn.isReadyForMoreMediaData {
                    if self.isCancelled { aOnce.run { aIn.markAsFinished(); group.leave() }; return }
                    guard let sb = aOut.copyNextSampleBuffer() else { aOnce.run { aIn.markAsFinished(); group.leave() }; return }
                    if !aIn.append(sb) { fail(EditaiError.writer(writer.error?.localizedDescription ?? "ses yazılamadı")); aOnce.run { aIn.markAsFinished(); group.leave() }; return }
                }
            }
        }
        group.wait()
        if isCancelled || failure != nil {
            reader.cancelReading(); writer.cancelWriting(); try? FileManager.default.removeItem(at: url)
            throw failure ?? EditaiError.cancelled
        }
        writer.endSession(atSourceTime: end)
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw EditaiError.writer(writer.error?.localizedDescription ?? "tamamlanamadı") }
        progress(1)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return ExportResult(url: url, seconds: Date().timeIntervalSince(t0), mediaDuration: total, fileSize: size ?? 0, hardware: enc.hardware, log: log)
    }
}
