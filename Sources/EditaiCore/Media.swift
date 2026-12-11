import Foundation
import AVFoundation
import CoreText
import VideoToolbox
import UniformTypeIdentifiers

public enum MediaKind: String, Codable, Sendable { case video, audio, image }

public struct MediaInfo: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var url: URL
    public var name: String
    public var kind: MediaKind
    public var duration: Double = 0
    public var width = 0, height = 0
    public var fps: Double = 0
    public var codec = ""
    public var hasAudio = false
    public var hasVideo = false
    public var isHDR = false
    public var fileSize: Int64 = 0
    public var summary: String {
        var s: [String] = []
        if width > 0 { s.append("\(width)×\(height)") }
        if fps > 0 { s.append(String(format: "%.2f fps", fps).replacingOccurrences(of: ".00", with: "")) }
        if !codec.isEmpty { s.append(codec) }
        if isHDR { s.append("HDR") }
        return s.joined(separator: " · ")
    }
}

public enum MediaProbe {
    public static let videoExts: Set<String> = ["mov", "mp4", "m4v", "qt", "mxf", "3gp"]
    public static let audioExts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "alac"]
    public static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"]
    /// AVFoundation'ın açamadığı, ffmpeg ile dönüştürülmesi gereken biçimler.
    public static let convertExts: Set<String> = ["webm", "mkv", "avi", "flv", "wmv", "ts", "mts", "m2ts", "ogv", "vob"]

    public static func kind(of url: URL) -> MediaKind? {
        let e = url.pathExtension.lowercased()
        if videoExts.contains(e) { return .video }
        if audioExts.contains(e) { return .audio }
        if imageExts.contains(e) { return .image }
        if let t = UTType(filenameExtension: e) {
            if t.conforms(to: .movie) { return .video }; if t.conforms(to: .audio) { return .audio }; if t.conforms(to: .image) { return .image }
        }
        return nil
    }

    public static func probe(_ url: URL) async throws -> MediaInfo {
        guard let k = kind(of: url) else { throw EditaiError.reader("Desteklenmeyen biçim: \(url.lastPathComponent)") }
        var m = MediaInfo(url: url, name: url.lastPathComponent, kind: k)
        m.fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if k == .image {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                m.width = props[kCGImagePropertyPixelWidth] as? Int ?? 0; m.height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
                if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&m.width, &m.height) }
            }
            m.hasVideo = true
            return m
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        m.duration = try await asset.load(.duration).seconds
        if let v = try await asset.loadTracks(withMediaType: .video).first {
            m.hasVideo = true
            let (size, tr, fps, fds) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
            let r = CGRect(origin: .zero, size: size).applying(tr)
            m.width = Int(abs(r.width).rounded()); m.height = Int(abs(r.height).rounded()); m.fps = Double(fps)
            if let fd = fds.first {
                m.codec = codecName(CMFormatDescriptionGetMediaSubType(fd))
                if let tf = CMFormatDescriptionGetExtension(fd, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String {
                    m.isHDR = tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) || tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
                }
            }
        }
        m.hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        if k == .video && !m.hasVideo { m.kind = .audio }
        return m
    }

    static func codecName(_ t: FourCharCode) -> String {
        switch t {
        case kCMVideoCodecType_H264: return "H.264"; case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: return "HEVC"
        case kCMVideoCodecType_AV1: return "AV1"; case kCMVideoCodecType_AppleProRes422: return "ProRes 422"; case kCMVideoCodecType_AppleProRes422HQ: return "ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422LT: return "ProRes LT"; case kCMVideoCodecType_AppleProRes422Proxy: return "ProRes Proxy"
        case kCMVideoCodecType_AppleProRes4444: return "ProRes 4444"; case kCMVideoCodecType_AppleProRes4444XQ: return "ProRes 4444 XQ"; case kCMVideoCodecType_AppleProResRAW: return "ProRes RAW"
        default:
            let c = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((t >> $0) & 0xff))) }
            return String(c).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    /// Zaman çizelgesi film şeridi için küçük resimler.
    public static func thumbnails(_ url: URL, duration: Double, count: Int, height: Int = 90) async -> [CGImage] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: height * 4, height: height)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var out: [CGImage] = []
        let n = max(1, count)
        for i in 0..<n {
            let t = duration * (Double(i) + 0.5) / Double(n)
            if let r = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) { out.append(r.image) } else if let last = out.last { out.append(last) }
        }
        return out
    }

    /// Konuşma/sessizlik analizi için ses yüksekliği: saniyede `rate` RMS değeri (dBFS, kanalların ortalaması).
    public static func loudness(_ url: URL, rate: Int = 100) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let sr = 16000
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 1,
                                                                          AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(out)
        guard reader.startReading() else { return [] }
        let per = sr / rate
        var res: [Float] = []
        var acc: Double = 0, n = 0
        while let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
            var len = 0; var ptr: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr, let ptr else { continue }
            ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { f in
                for i in 0..<(len / 4) {
                    acc += Double(f[i] * f[i]); n += 1
                    if n >= per { res.append(Float(10 * log10(max(1e-10, acc / Double(n))))); acc = 0; n = 0 }
                }
            }
        }
        return res
    }

    /// Ses dalga formu: saniyede `rate` tepe değeri (0...1).
    public static func waveform(_ url: URL, rate: Int = 60) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 12000, AVNumberOfChannelsKey: 1,
                                                                          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(out)
        guard reader.startReading() else { return [] }
        let per = 12000 / rate
        var peaks: [Float] = []
        var cur: Int16 = 0, n = 0
        while let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
            var len = 0; var ptr: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr, let ptr else { continue }
            ptr.withMemoryRebound(to: Int16.self, capacity: len / 2) { s in
                for i in 0..<(len / 2) {
                    let v = s[i] == Int16.min ? Int16.max : abs(s[i])
                    if v > cur { cur = v }
                    n += 1
                    if n >= per { peaks.append(Float(cur) / 32767); cur = 0; n = 0 }
                }
            }
        }
        return peaks
    }
}

// MARK: - Fonts

public enum FontLibrary {
    /// Uygulamayla birlikte gelen Google Fonts ailelerini süreç içinde kaydeder.
    public static func registerFonts(in dir: URL) -> [String] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let fonts = files.filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix("._") }
        CTFontManagerRegisterFontURLs(fonts as CFArray, .process, true, nil)
        var fams = Set<String>()
        for u in fonts {
            if let descs = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor] {
                for d in descs { if let f = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String { fams.insert(f) } }
            }
        }
        return fams.sorted()
    }
    /// Bir ailenin yüzleri: (PostScript adı, stil adı).
    public static func faces(_ family: String) -> [(ps: String, style: String)] {
        let d = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        guard let all = CTFontDescriptorCreateMatchingFontDescriptors(d, nil) as? [CTFontDescriptor] else { return [] }
        var out: [(String, String, Double)] = []
        for f in all {
            guard let ps = CTFontDescriptorCopyAttribute(f, kCTFontNameAttribute) as? String else { continue }
            let st = CTFontDescriptorCopyAttribute(f, kCTFontStyleNameAttribute) as? String ?? ps
            let tr = CTFontDescriptorCopyAttribute(f, kCTFontTraitsAttribute) as? [CFString: Any]
            let w = (tr?[kCTFontWeightTrait] as? Double) ?? 0
            let it = ((tr?[kCTFontSlantTrait] as? Double) ?? 0) != 0 ? 0.001 : 0
            if !out.contains(where: { $0.0 == ps }) { out.append((ps, st, w + it)) }
        }
        return out.sorted { $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }
    public static func family(ofPostScript ps: String) -> String {
        CTFontCopyFamilyName(CTFontCreateWithName(ps as CFString, 12, nil)) as String
    }
}

// MARK: - Hardware capabilities

public struct CodecCapabilities: Sendable {
    public let hardwareEncoders: [String]
    public let hardwareDecoders: [String]
    public static func probe() -> CodecCapabilities {
        var list: CFArray?
        VTCopyVideoEncoderList(nil, &list)
        var enc = Set<String>()
        for e in (list as? [[String: Any]]) ?? [] where (e[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool) == true {
            let t = (e[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value ?? 0
            switch t {
            case kCMVideoCodecType_H264: enc.insert("H.264"); case kCMVideoCodecType_HEVC: enc.insert("HEVC")
            case kCMVideoCodecType_HEVCWithAlpha: enc.insert("HEVC + alfa")
            case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes4444: enc.insert("ProRes")
            default: break
            }
        }
        var dec: [String] = []
        for (n, c) in [("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC), ("AV1", kCMVideoCodecType_AV1), ("ProRes", kCMVideoCodecType_AppleProRes422), ("ProRes RAW", kCMVideoCodecType_AppleProResRAW), ("VP9", kCMVideoCodecType_VP9)]
            where VTIsHardwareDecodeSupported(c) { dec.append(n) }
        return CodecCapabilities(hardwareEncoders: enc.sorted(), hardwareDecoders: dec)
    }
}
