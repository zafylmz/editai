import SwiftUI
import EditaiCore

/// Konuşulmayan (sessiz) bölümleri bulur ve klipten çıkarır; ardından boşlukları kapatır.
struct SilenceSettings: Equatable {
    var thresholdDB: Double = -40      // bu düzeyin altı sessizlik sayılır (dBFS)
    var minSilence: Double = 0.5       // bundan kısa duraklamalara dokunma (sn)
    var padding: Double = 0.12         // konuşmanın başında/sonunda bırakılan pay (sn)
    var rippleAll = false              // diğer izleri de kaydır (senkronu korur)
}

extension EditorModel {
    func openSilenceRemoval() {
        guard let c = focused ?? selection.compactMap({ project.clip($0) }).first else { flash("Önce sesi olan bir klip seçin"); return }
        guard silenceSource(c) != nil else { flash("Bu klibin sesi yok"); return }
        silenceClip = c.id
    }

    /// Sessizlik analizinde kullanılacak ses klibi (kendisi ya da bağlantılı eşi).
    func silenceSource(_ c: Clip) -> Clip? {
        if c.kind == .audio { return c }
        guard let l = c.linkID else { return nil }
        return project.audioTracks.flatMap(\.clips).first { $0.linkID == l }
    }

    /// Zaman çizelgesi zamanında kaldırılacak aralıklar.
    func silentRanges(_ a: Clip, loud: [Float], _ s: SilenceSettings) -> [(Double, Double)] {
        let rate = 100.0
        let i0 = max(0, Int(a.inPoint * rate)), i1 = min(loud.count, Int(a.outPoint * rate))
        guard i1 > i0 else { return [] }
        var out: [(Double, Double)] = []
        var runStart: Int?
        func close(_ end: Int) {
            guard let st = runStart else { return }
            var sa = Double(st) / rate, sb = Double(end) / rate
            // Klibin en başı/sonu sessizse pay bırakmadan kes.
            if st > i0 { sa += s.padding }
            if end < i1 { sb -= s.padding }
            if sb - sa >= max(0.05, s.minSilence - 2 * s.padding) && Double(end - st) / rate >= s.minSilence {
                out.append((a.start + (sa - a.inPoint) / a.speed, a.start + (sb - a.inPoint) / a.speed))
            }
            runStart = nil
        }
        for i in i0..<i1 {
            if Double(loud[i]) < s.thresholdDB { if runStart == nil { runStart = i } } else { close(i) }
        }
        close(i1)
        return out.map { (project.frameSnap($0.0), project.frameSnap($0.1)) }.filter { $0.1 - $0.0 > 0.5 / project.fps }
    }

    func applySilenceRemoval(clipID: UUID, ranges: [(Double, Double)], rippleAll: Bool) {
        guard let c = project.clip(clipID), !ranges.isEmpty else { return }
        let group = linked([clipID]).union([clipID])
        let link = c.linkID
        // Gruptaki kliplerin bulunduğu izler
        let homes: [(TrackKind, Int)] = group.compactMap { id in project.location(of: id).map { ($0.kind, $0.track) } }
        let total = ranges.reduce(0) { $0 + $1.1 - $1.0 }
        edit("Sessizlikleri kaldır") { p in
            for (a, b) in ranges.sorted(by: { $0.0 > $1.0 }) {
                if rippleAll { p.rippleRemove(a, b); continue }
                for (k, ti) in homes {
                    p.clearRange(k, ti, a, b)
                    p.withTracks(k) { ts in for i in ts[ti].clips.indices where ts[ti].clips[i].start >= b - 1e-4 { ts[ti].clips[i].start -= (b - a) } }
                }
            }
            // Parçaları yeniden eşle: aynı anda başlayan görüntü+ses parçası birbirine bağlı olsun.
            if let link {
                var byStart: [Int: UUID] = [:]
                for k in [TrackKind.video, .audio] {
                    p.withTracks(k) { ts in
                        for ti in ts.indices {
                            for ci in ts[ti].clips.indices where ts[ti].clips[ci].linkID == link {
                                let key = Int((ts[ti].clips[ci].start * 1000).rounded())
                                let nl = byStart[key] ?? UUID()
                                byStart[key] = nl
                                ts[ti].clips[ci].linkID = nl
                            }
                        }
                    }
                }
            }
        }
        selection = []
        flash(String(format: "%d sessiz bölüm kaldırıldı · %.1f sn kısaldı", ranges.count, total))
    }
}

struct SilenceSheet: View {
    let clipID: UUID
    @State private var model = EditorModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var s = SilenceSettings()
    @State private var loud: [Float]?
    @State private var noiseFloor: Double?

    var body: some View {
        let clip = model.project.clip(clipID)
        let src = clip.flatMap { model.silenceSource($0) }
        let ranges: [(Double, Double)] = (src != nil && loud != nil) ? model.silentRanges(src!, loud: loud!, s) : []
        let total = ranges.reduce(0) { $0 + $1.1 - $1.0 }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "waveform.badge.minus").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading) {
                    Text("Konuşulmayan kısımları kaldır").font(.title3.weight(.semibold))
                    Text(clip?.name ?? "").font(.caption).foregroundStyle(Theme.text2)
                }
            }.padding(16)
            if let loud, let src {
                LoudnessStrip(clip: src, loud: loud, threshold: s.thresholdDB, ranges: ranges).frame(height: 70).padding(.horizontal, 16)
            } else {
                HStack { ProgressView().controlSize(.small); Text("Ses analiz ediliyor…").font(.caption) }.frame(height: 70).frame(maxWidth: .infinity)
            }
            Form {
                HStack {
                    Text("Sessizlik eşiği")
                    Slider(value: $s.thresholdDB, in: -70 ... -15)
                    Text("\(Int(s.thresholdDB)) dB").monospacedDigit().frame(width: 52)
                }
                if let nf = noiseFloor { Text(String(format: "Arka plan gürültüsü yaklaşık %.0f dB; eşik bunun biraz üstünde olmalı.", nf)).font(.caption).foregroundStyle(Theme.text2) }
                HStack {
                    Text("En kısa sessizlik")
                    Slider(value: $s.minSilence, in: 0.2...3)
                    Text(String(format: "%.2f sn", s.minSilence)).monospacedDigit().frame(width: 60)
                }
                HStack {
                    Text("Konuşma payı")
                    Slider(value: $s.padding, in: 0...0.5)
                    Text(String(format: "%.2f sn", s.padding)).monospacedDigit().frame(width: 60)
                }
                Toggle("Diğer izleri de kaydır (müzik, yazı ve üst katmanlar senkron kalsın)", isOn: $s.rippleAll)
            }
            .formStyle(.grouped)
            HStack {
                Text(loud == nil ? " " : ranges.isEmpty ? "Sessiz bölüm bulunamadı — eşiği yükseltmeyi deneyin" : String(format: "%d bölüm bulundu · %.1f sn kaldırılacak", ranges.count, total))
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kaldır ve boşlukları kapat") {
                    model.applySilenceRemoval(clipID: clipID, ranges: ranges, rippleAll: s.rippleAll)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(ranges.isEmpty)
            }.padding(14)
        }
        .frame(width: 620, height: 500)
        .task {
            guard let src, let u = src.mediaURL else { return }
            let l = await MediaProbe.loudness(u, rate: 100)
            // Otomatik eşik: en sessiz %10'luk dilimin üstüne ~10 dB.
            let i0 = max(0, Int(src.inPoint * 100)), i1 = min(l.count, Int(src.outPoint * 100))
            if i1 > i0 {
                let sorted = l[i0..<i1].sorted()
                let floor = Double(sorted[sorted.count / 10])
                noiseFloor = floor
                s.thresholdDB = min(-20, max(-60, floor + 10))
            }
            loud = l
        }
    }
}

/// Ses yüksekliği, eşik çizgisi ve kaldırılacak bölgeler.
struct LoudnessStrip: View {
    let clip: Clip
    let loud: [Float]
    let threshold: Double
    let ranges: [(Double, Double)]
    var body: some View {
        Canvas { ctx, size in
            let i0 = max(0, Int(clip.inPoint * 100)), i1 = min(loud.count, Int(clip.outPoint * 100))
            guard i1 > i0 else { return }
            let n = i1 - i0
            func y(_ db: Double) -> CGFloat { size.height * CGFloat(1 - (min(0, max(-70, db)) + 70) / 70) }
            for (a, b) in ranges {
                let xa = size.width * CGFloat((a - clip.start) / clip.duration), xb = size.width * CGFloat((b - clip.start) / clip.duration)
                ctx.fill(Path(CGRect(x: xa, y: 0, width: max(1, xb - xa), height: size.height)), with: .color(.red.opacity(0.28)))
            }
            var p = Path()
            let step = max(1, n / Int(max(1, size.width)))
            var i = i0
            while i < i1 {
                let m = loud[i..<min(i1, i + step)].max() ?? -100
                let x = size.width * CGFloat(i - i0) / CGFloat(n)
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x, y: y(Double(m))))
                i += step
            }
            ctx.stroke(p, with: .color(Theme.clipColor(.audio)), lineWidth: 1)
            var t = Path(); t.move(to: CGPoint(x: 0, y: y(threshold))); t.addLine(to: CGPoint(x: size.width, y: y(threshold)))
            ctx.stroke(t, with: .color(.yellow), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }
}
