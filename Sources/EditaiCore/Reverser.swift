import Foundation
import AVFoundation
import CoreMedia

/// Bir kaynağın [a, b) aralığını tersten oynayan yeni bir dosyaya yazar (görüntü HEVC, ses AAC).
public enum Reverser {
    public static var directory: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai/Reversed", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    public static func outputURL(_ src: URL, _ a: Double, _ b: Double) -> URL {
        var h: UInt64 = 1469598103934665603
        let attrs = try? FileManager.default.attributesOfItem(atPath: src.path)
        let mt = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        for c in "\(src.path)|\(Int(mt))|\(Int(a * 1000))|\(Int(b * 1000))".utf8 { h = (h ^ UInt64(c)) &* 1099511628211 }
        return directory.appendingPathComponent("\(src.deletingPathExtension().lastPathComponent.prefix(40))-ters-\(String(h, radix: 16)).mov")
    }

    /// Önbellekte varsa onu döndürür.
    public static func reverse(_ src: URL, from a: Double, to b: Double, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let out = outputURL(src, a, b)
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let tmp = out.deletingPathExtension().appendingPathExtension("part.mov")
        try? FileManager.default.removeItem(at: tmp)
        let asset = AVURLAsset(url: src, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let vTrack = try await asset.loadTracks(withMediaType: .video).first
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mov)
        let span = b - a

        var vIn: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        var fps = 30.0
        if let vt = vTrack {
            let (size, tr, nfr, rate) = try await vt.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate)
            fps = nfr > 0 ? Double(nfr) : 30
            let w = Int(abs(size.width)), h = Int(abs(size.height))
            let bps = max(Double(rate) * 1.3, Double(w * h) * fps * 0.12)
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(bps), AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()), AVVideoMaxKeyFrameIntervalKey: Int(fps.rounded())],
            ])
            inp.transform = tr
            inp.expectsMediaDataInRealTime = false
            writer.add(inp)
            vIn = inp
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: nil)
        }
        var aIn: AVAssetWriterInput?
        if aTrack != nil {
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256000])
            inp.expectsMediaDataInRealTime = false
            writer.add(inp)
            aIn = inp
        }
        func dbg(_ m: String) { if ProcessInfo.processInfo.environment["EDITAI_DEBUG"] != nil { FileHandle.standardError.write((m + "\n").data(using: .utf8)!) } }
        dbg("başlıyor")
        guard writer.startWriting() else { throw EditaiError.writer(writer.error?.localizedDescription ?? "ters çevirme") }
        writer.startSession(atSourceTime: .zero)

        func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60000) }

        // Ses önce okunup ters çevrilir; yazıcı görüntü ve sesi zamanda iç içe ister, bu yüzden görüntüyle birlikte beslenir.
        var rev: [Float] = []
        var fmt: CMAudioFormatDescription?
        if let at = aTrack {
            let r = try AVAssetReader(asset: asset)
            r.timeRange = CMTimeRange(start: cm(a), end: cm(b))
            let o = AVAssetReaderTrackOutput(track: at, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            r.add(o)
            guard r.startReading() else { throw EditaiError.reader(r.error?.localizedDescription ?? "ses okuma") }
            var pcm: [Float] = []
            while let sb = o.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
                let n = CMBlockBufferGetDataLength(bb) / 4
                var chunk = [Float](repeating: 0, count: n)
                chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
                pcm += chunk
            }
            let frames = pcm.count / 2
            rev = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames { rev[2 * i] = pcm[2 * (frames - 1 - i)]; rev[2 * i + 1] = pcm[2 * (frames - 1 - i) + 1] }
            var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                   mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
        }
        let audioFrames = rev.count / 2
        dbg("ses: \(audioFrames) çerçeve")
        var f0 = 0
        var audioDone = false
        /// Sesi `t` saniyesine kadar (yazıcı hazır oldukça) besler.
        func feedAudio(upTo t: Double) {
            guard let aIn, let fmt else { return }
            while f0 < audioFrames, Double(f0) / 48000 < t, aIn.isReadyForMoreMediaData {
                let n = min(4800, audioFrames - f0)
                var bb: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 8, flags: 0, blockBufferOut: &bb)
                guard let bb else { f0 = audioFrames; return }
                rev.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress! + f0 * 8, blockBuffer: bb, offsetIntoDestination: 0, dataLength: n * 8) }
                var sb: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb, formatDescription: fmt, sampleCount: n,
                                                                     presentationTimeStamp: CMTime(value: CMTimeValue(f0), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &sb)
                guard let sb else { f0 = audioFrames; return }
                aIn.append(sb)
                f0 += n
            }
            // Ses bitince hemen bildir: yazıcı yoksa daha fazla ses bekleyip görüntüyü durdurur.
            if f0 >= audioFrames && !audioDone { audioDone = true; aIn.markAsFinished() }
        }

        // Görüntü: sondan başa doğru kısa pencereler halinde oku, her pencereyi ters sırada yaz.
        if let vt = vTrack, let vIn, let adaptor {
            let win = 0.5
            var end = b
            var outIndex = 0
            let frameDur = 1 / fps
            while end > a + 1e-4 {
                try Task.checkCancellation()
                let start = max(a, end - win)
                let r = try AVAssetReader(asset: asset)
                r.timeRange = CMTimeRange(start: cm(max(0, start - frameDur * 0.5)), end: cm(end))
                let o = AVAssetReaderTrackOutput(track: vt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
                o.alwaysCopiesSampleData = false
                r.add(o)
                guard r.startReading() else { throw EditaiError.reader(r.error?.localizedDescription ?? "okuma") }
                var frames: [CVPixelBuffer] = []
                while let sb = o.copyNextSampleBuffer() {
                    let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                    guard pts >= start - frameDur * 0.25, pts < end - frameDur * 0.25, let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
                    // Çözücünün tampon havuzu sınırlı: tutulacak kareleri kopyala, yoksa okuma kilitlenir.
                    if let c = copyBuffer(pb) { frames.append(c) }
                }
                dbg("pencere \(start)-\(end): \(frames.count) kare")
                for pb in frames.reversed() {
                    let t = Double(outIndex) / fps
                    while !vIn.isReadyForMoreMediaData {
                        if writer.status == .failed { throw EditaiError.writer(writer.error?.localizedDescription ?? "görüntü yazılamadı") }
                        feedAudio(upTo: t + 1)
                        try await Task.sleep(nanoseconds: 2_000_000)
                    }
                    adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(outIndex) * 1000, timescale: CMTimeScale((fps * 1000).rounded())))
                    outIndex += 1
                    feedAudio(upTo: t + 0.5)
                }
                end = start
                progress(min(0.98, (b - end) / span))
            }
            vIn.markAsFinished()
        }
        if let aIn, !audioDone {
            while f0 < audioFrames {
                try Task.checkCancellation()
                feedAudio(upTo: .infinity)
                if writer.status == .failed { throw EditaiError.writer(writer.error?.localizedDescription ?? "ses yazılamadı") }
                if f0 < audioFrames { try await Task.sleep(nanoseconds: 2_000_000) }
            }
            if !audioDone { audioDone = true; aIn.markAsFinished() }
        }
        dbg("bitiriliyor")
        await writer.finishWriting()
        guard writer.status == .completed else { throw EditaiError.writer(writer.error?.localizedDescription ?? "ters çevirme yazılamadı") }
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: tmp, to: out)
        progress(1)
        return out
    }

    /// Çok düzlemli piksel tamponunun bağımsız kopyası.
    static func copyBuffer(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        var dst: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(src), CVPixelBufferGetHeight(src), CVPixelBufferGetPixelFormatType(src), attrs as CFDictionary, &dst)
        guard let dst else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly); CVPixelBufferLockBaseAddress(dst, [])
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly); CVPixelBufferUnlockBaseAddress(dst, []) }
        let planes = CVPixelBufferGetPlaneCount(src)
        if planes == 0 {
            if let s = CVPixelBufferGetBaseAddress(src), let d = CVPixelBufferGetBaseAddress(dst) {
                let sb = CVPixelBufferGetBytesPerRow(src), db = CVPixelBufferGetBytesPerRow(dst)
                for y in 0..<CVPixelBufferGetHeight(src) { memcpy(d + y * db, s + y * sb, min(sb, db)) }
            }
        } else {
            for i in 0..<planes {
                guard let s = CVPixelBufferGetBaseAddressOfPlane(src, i), let d = CVPixelBufferGetBaseAddressOfPlane(dst, i) else { continue }
                let sb = CVPixelBufferGetBytesPerRowOfPlane(src, i), db = CVPixelBufferGetBytesPerRowOfPlane(dst, i)
                for y in 0..<CVPixelBufferGetHeightOfPlane(src, i) { memcpy(d + y * db, s + y * sb, min(sb, db)) }
            }
        }
        CVBufferPropagateAttachments(src, dst)
        return dst
    }
}
