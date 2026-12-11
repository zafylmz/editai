import Foundation
import AVFoundation
import EditaiCore

/// Sansür "BİP" sesi: önbellekte üretilen uzun bir sinüs dosyası; klip ortasından başlar ki iki yönden de uzatılabilsin.
enum BeepTone {
    static let length = 600.0      // sn
    static let frequency = 1000.0  // Hz

    static var url: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai/Generated", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("bip-1kHz.m4a")
    }

    /// Dosya yoksa üretir (AAC, mono 48 kHz, -12 dBFS). Birkaç yüz KB.
    static func ensure() throws -> URL {
        let u = url
        if FileManager.default.fileExists(atPath: u.path) { return u }
        let tmp = u.deletingLastPathComponent().appendingPathComponent("bip-\(UUID().uuidString).m4a")
        let sr = 48000.0
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        let file = try AVAudioFile(forWriting: tmp, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sr, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 48000
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
        buf.frameLength = chunk
        let amp = Float(pow(10, -12.0 / 20))
        let total = Int(length * sr)
        var n = 0
        // 1 sn'lik tam periyot sayısı (1000 Hz) olduğundan her parça aynıdır.
        let ch = buf.floatChannelData![0]
        for i in 0..<Int(chunk) { ch[i] = amp * Float(sin(2 * .pi * frequency * Double(i) / sr)) }
        while n < total { try file.write(from: buf); n += Int(chunk) }
        try FileManager.default.moveItem(at: tmp, to: u)
        return u
    }
}

extension EditorModel {
    /// BİP klibini ses izine yerleştirir; alttaki sesi bölerek üzerine yazar.
    func addBeep(at t0: Double? = nil, audioTrack: Int? = nil, duration: Double = 1) {
        let tt = t0 ?? playhead
        Task {
            // İlk kullanımda dosya üretilir (~2 sn); arayüzü kilitlememek için arka planda.
            do {
                let url = try await Task.detached { try BeepTone.ensure() }.value
                self.placeBeep(url, at: tt, audioTrack: audioTrack, duration: duration)
            } catch { flash("BİP sesi oluşturulamadı: \(error.localizedDescription)") }
        }
    }

    private func placeBeep(_ url: URL, at t0: Double, audioTrack: Int?, duration: Double) {
        let t = project.frameSnap(t0)
        let mid = BeepTone.length / 2
        var c = Clip(kind: .audio, name: "BİP", mediaURL: url, start: t, duration: mid + duration, sourceDuration: BeepTone.length)
        c.inPoint = mid
        c.label = 1
        let ti = audioTrack ?? project.freeTrack(.audio, t, t + duration) ?? 0
        let cc = c
        edit("BİP sesi") { p in p.place([(.audio, ti, cc)], insert: false) }
        selection = [c.id]; focusClip = c.id
        flash("BİP eklendi — kenarlarından çekerek uzatın")
    }
}
