import SwiftUI
import AVFoundation
import Speech
import EditaiCore

/// Konuşmadan otomatik altyazı: cihaz üzerinde konuşma tanıma, kelime zamanlarından satırlar, en üst izde yazı klipleri.
struct CaptionWord { let text: String; let start: Double; let end: Double }

struct CaptionSettings {
    var locale = "tr-TR"
    var maxChars = 42.0
    var maxDuration = 4.0
    var size = 0.055
    var position = 0.86
    var box = true
    var uppercase = false
}

enum CaptionEngine {
    static let locales: [(String, String)] = [("tr-TR", "Türkçe"), ("en-US", "İngilizce (ABD)"), ("en-GB", "İngilizce (BK)"), ("de-DE", "Almanca"), ("fr-FR", "Fransızca"), ("es-ES", "İspanyolca"), ("it-IT", "İtalyanca"), ("ar-SA", "Arapça"), ("ru-RU", "Rusça")]

    static func authorize() async -> Bool {
        let st = SFSpeechRecognizer.authorizationStatus()
        if st == .authorized { return true }
        if st == .denied || st == .restricted { return false }
        return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }

    /// Kaynak aralığının sesini geçici bir m4a dosyasına çıkarır.
    static func extractAudio(_ url: URL, from a: Double, to b: Double) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("editai-altyazi-\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: url)
        guard let s = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw EditaiError.reader("ses çıkarılamadı") }
        s.timeRange = CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 600), end: CMTime(seconds: b, preferredTimescale: 600))
        try await s.export(to: out, as: .m4a)
        return out
    }

    /// Bir ses dosyasını tanır; kelimeleri dosya başına göre zamanlarıyla döndürür.
    static func recognize(_ file: URL, locale: String, offset: Double) async throws -> [CaptionWord] {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)), rec.isAvailable else {
            throw EditaiError.reader("Bu dil için konuşma tanıma kullanılamıyor (\(locale))")
        }
        let req = SFSpeechURLRecognitionRequest(url: file)
        req.shouldReportPartialResults = false
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        return try await withCheckedThrowingContinuation { cont in
            var done = false
            _ = rec.recognitionTask(with: req) { result, error in
                if done { return }
                if let error { done = true; cont.resume(throwing: error); return }
                guard let result, result.isFinal else { return }
                done = true
                let words = result.bestTranscription.segments.map {
                    CaptionWord(text: $0.substring, start: offset + $0.timestamp, end: offset + $0.timestamp + $0.duration)
                }
                cont.resume(returning: words)
            }
        }
    }

    /// Kelimeleri okunabilir altyazı satırlarına böler.
    static func lines(_ words: [CaptionWord], _ s: CaptionSettings) -> [(String, Double, Double)] {
        var out: [(String, Double, Double)] = []
        var cur: [CaptionWord] = []
        func flush() {
            guard let f = cur.first, let l = cur.last else { return }
            var text = cur.map(\.text).joined(separator: " ")
            if s.uppercase { text = text.uppercased(with: Locale(identifier: s.locale)) }
            out.append((text, f.start, max(l.end, f.start + 0.6)))
            cur.removeAll()
        }
        for w in words {
            if let f = cur.first, let l = cur.last {
                let len = cur.map(\.text).joined(separator: " ").count + 1 + w.text.count
                let endsSentence = l.text.last.map { ".?!".contains($0) } ?? false
                if Double(len) > s.maxChars || w.end - f.start > s.maxDuration || w.start - l.end > 0.7 || endsSentence { flush() }
            }
            cur.append(w)
        }
        flush()
        // Üst üste binmesin; kısa boşlukları kapat.
        for i in out.indices where i + 1 < out.count {
            if out[i].2 > out[i + 1].1 { out[i].2 = out[i + 1].1 }
            else if out[i + 1].1 - out[i].2 < 0.25 { out[i].2 = out[i + 1].1 }
        }
        return out
    }
}

extension EditorModel {
    /// Altyazı için ses kaynağı: ses klibi ya da videonun bağlı ses eşi.
    func captionSource(_ id: UUID) -> Clip? {
        guard let c = project.clip(id) else { return nil }
        if c.kind == .audio || c.kind == .video { return c }
        return nil
    }

    func placeCaptions(_ lines: [(String, Double, Double)], _ s: CaptionSettings) {
        guard !lines.isEmpty else { flash("Konuşma bulunamadı"); return }
        edit("Otomatik altyazı") { p in
            let ti = p.videoTracks.count
            p.ensureTrack(.video, ti)
            p.videoTracks[ti].name = "Altyazı"
            for (text, a, b) in lines {
                var st = TextStyle(text: text)
                st.font = "Inter-Bold"; st.size = s.size; st.box = s.box; st.shadow = !s.box
                st.boxColor = RGBA(0, 0, 0, 0.6); st.animIn = .none; st.animOut = .none; st.animDuration = 0.1
                var c = Clip(kind: .text, name: "Altyazı", start: a, duration: max(0.2, b - a))
                c.text = st
                c.transform.y = Anim(s.position)
                p.videoTracks[ti].clips.append(c)
            }
            p.videoTracks[ti].sortClips()
        }
        flash("\(lines.count) altyazı satırı eklendi (en üst iz: Altyazı)")
    }
}

struct CaptionSheet: View {
    let clipID: UUID
    @State private var model = EditorModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var s = CaptionSettings()
    @State private var running = false
    @State private var status: String?
    @State private var preview: [(String, Double, Double)] = []
    @State private var words: [CaptionWord] = []

    var body: some View {
        let clip = model.project.clip(clipID)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "captions.bubble").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading) {
                    Text("Otomatik altyazı").font(.title3.weight(.semibold))
                    Text(clip?.name ?? "").font(.caption).foregroundStyle(Theme.text2)
                }
            }.padding(16)
            Form {
                Picker("Konuşma dili", selection: $s.locale) {
                    ForEach(CaptionEngine.locales, id: \.0) { Text($0.1).tag($0.0) }
                }
                HStack { Text("Satır uzunluğu"); Slider(value: $s.maxChars, in: 16...70); Text("\(Int(s.maxChars)) harf").monospacedDigit().frame(width: 64) }
                HStack { Text("En uzun süre"); Slider(value: $s.maxDuration, in: 1...7); Text(String(format: "%.1f sn", s.maxDuration)).monospacedDigit().frame(width: 64) }
                HStack { Text("Yazı boyutu"); Slider(value: $s.size, in: 0.03...0.1); Text("\(Int(s.size * 1000))").monospacedDigit().frame(width: 64) }
                HStack { Text("Dikey konum"); Slider(value: $s.position, in: 0.1...0.95); Text("%\(Int(s.position * 100))").monospacedDigit().frame(width: 64) }
                Toggle("Arka plan kutusu", isOn: $s.box)
                Toggle("BÜYÜK HARF", isOn: $s.uppercase)
                if !words.isEmpty {
                    Section("Önizleme · \(preview.count) satır") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(preview.prefix(200).enumerated()), id: \.offset) { _, l in
                                    HStack(alignment: .top) {
                                        Text(TC.format(l.1, fps: model.fps)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.text2)
                                        Text(l.0).font(.system(size: 11))
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 140)
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: s.maxChars) { _, _ in regroup() }
            .onChange(of: s.maxDuration) { _, _ in regroup() }
            .onChange(of: s.uppercase) { _, _ in regroup() }
            HStack {
                if running { ProgressView().controlSize(.small) }
                if let status { Text(status).font(.caption).foregroundStyle(Theme.text2).lineLimit(2) }
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                if words.isEmpty {
                    Button("Konuşmayı tanı") { run() }.keyboardShortcut(.defaultAction).disabled(running || clip == nil)
                } else {
                    Button("Yeniden tanı") { run() }.disabled(running)
                    Button("Zaman çizelgesine ekle") { model.placeCaptions(preview, s); dismiss() }.keyboardShortcut(.defaultAction)
                }
            }.padding(16)
        }
        .frame(width: 520)
    }

    func regroup() { preview = CaptionEngine.lines(words, s) }

    func run() {
        guard let c = model.captionSource(clipID), let url = c.mediaURL else { return }
        running = true; status = "İzin isteniyor…"
        let st = s
        Task {
            defer { running = false }
            guard await CaptionEngine.authorize() else {
                status = "Konuşma tanıma izni yok — Sistem Ayarları › Gizlilik ve Güvenlik › Konuşma Tanıma'dan Editai'ye izin verin."
                return
            }
            do {
                status = "Ses hazırlanıyor…"
                let a = c.inPoint, b = c.outPoint
                let file = try await CaptionEngine.extractAudio(url, from: a, to: b)
                defer { try? FileManager.default.removeItem(at: file) }
                status = "Konuşma tanınıyor (cihaz üzerinde)…"
                let w = try await CaptionEngine.recognize(file, locale: st.locale, offset: 0)
                // Kaynak zamanından zaman çizelgesine (hız dahil).
                words = w.map { CaptionWord(text: $0.text, start: c.start + $0.start / c.speed, end: c.start + $0.end / c.speed) }
                regroup()
                status = w.isEmpty ? "Konuşma bulunamadı" : "\(w.count) kelime tanındı"
            } catch {
                status = "Tanıma başarısız: \(error.localizedDescription)"
            }
        }
    }
}
