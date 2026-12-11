import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

struct ExportSheet: View {
    var rangeOnly: Bool
    @State private var model = EditorModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var presetID = UserDefaults.standard.string(forKey: "editai.lastPreset") ?? "yt1080"
    @State private var s = ExportSettings()
    @State private var useRange = false
    @State private var custom = false
    @State private var fileName = ""

    var presets: [ExportPreset] { ExportPresets.all(for: model.project) }
    var groups: [String] { var seen: [String] = []; for p in presets where !seen.contains(p.group) { seen.append(p.group) }; return seen }
    var hasRange: Bool { model.project.inPoint != nil || model.project.outPoint != nil }
    var range: (Double, Double) {
        let p = model.project
        return useRange ? (p.inPoint ?? 0, min(p.outPoint ?? p.duration, p.duration)) : (0, p.duration)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "square.and.arrow.up").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading) {
                    Text("Dışa aktar (render)").font(.title3.weight(.semibold))
                    Text("Donanım kodlayıcı (Apple medya motoru) · arka planda çalışır, düzenlemeye devam edebilirsiniz").font(.caption).foregroundStyle(Theme.text2)
                }
                Spacer()
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                presetList.frame(width: 300)
                Divider()
                settingsForm
            }
            Divider()
            footer.padding(14)
        }
        .frame(width: 860, height: 640)
        .onAppear {
            useRange = rangeOnly || false
            if !presets.contains(where: { $0.id == presetID }) { presetID = "yt1080" }
            choose(presetID)
            fileName = model.project.name
        }
    }

    var presetList: some View {
        List(selection: Binding(get: { custom ? nil : presetID }, set: { if let v = $0 { choose(v) } })) {
            ForEach(groups, id: \.self) { g in
                Section(g) {
                    ForEach(presets.filter { $0.group == g }) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.system(size: 12, weight: .medium))
                            Text(p.detail).font(.system(size: 10)).foregroundStyle(Theme.text2).lineLimit(2)
                        }
                        .padding(.vertical, 2)
                        .tag(p.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    func choose(_ id: String) {
        presetID = id; custom = false
        if let p = presets.first(where: { $0.id == id }) { s = p.settings }
    }

    var settingsForm: some View {
        Form {
            Section("Aralık") {
                Picker("Render alanı", selection: $useRange) {
                    Text("Tüm sekans (\(TC.short(model.project.duration)))").tag(false)
                    Text(hasRange ? "Giriş–çıkış aralığı (\(TC.short(range(for: true).1 - range(for: true).0)))" : "Giriş–çıkış aralığı (I / O ile seçin)").tag(true)
                }
                .pickerStyle(.radioGroup)
                .disabled(!hasRange && !useRange)
                if useRange && hasRange {
                    Text("\(TC.format(range.0, fps: model.fps)) → \(TC.format(range.1, fps: model.fps))").font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.text2)
                }
            }
            Section("Video") {
                Picker("Kodek", selection: binding(\.codec)) {
                    ForEach(VideoCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(isOn: Binding(get: { s.hdr ?? false }, set: { v in s.hdr = v; custom = true; if v && (s.codec == .h264 || s.codec == .hevc) { s.codec = .hevc10 } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("HDR (HLG · BT.2020)")
                        Text("HEVC 10-bit veya ProRes gerekir. HDR kaynakların parlak alanları korunur; YouTube HDR olarak tanır.").font(.caption).foregroundStyle(Theme.text2)
                    }
                }
                                Picker("Kap (container)", selection: binding(\.container)) {
                    Text("MP4").tag(Container.mp4).disabled(s.codec.isProRes)
                    Text("MOV (QuickTime)").tag(Container.mov)
                }
                HStack {
                    Text("Çözünürlük")
                    Spacer()
                    Menu("\(s.width)×\(s.height)") {
                        Button("Sekans (\(model.project.width)×\(model.project.height))") { setSize(model.project.width, model.project.height) }
                        Divider()
                        ForEach([(3840, 2160), (2560, 1440), (1920, 1080), (1280, 720), (1080, 1920), (1080, 1350), (1080, 1080)], id: \.0.self) { w, h in
                            Button("\(w)×\(h)") { setSize(w, h) }
                        }
                    }.fixedSize()
                    TextField("G", value: binding(\.width), format: .number).frame(width: 60)
                    Text("×")
                    TextField("Y", value: binding(\.height), format: .number).frame(width: 60)
                }
                Picker("Kare hızı", selection: binding(\.fps)) {
                    ForEach([23.976, 24, 25, 29.97, 30, 50, 59.94, 60], id: \.self) { Text("\($0.formatted()) fps").tag($0) }
                }
                if !s.codec.isProRes {
                    Picker("Bit hızı kontrolü", selection: binding(\.rate)) {
                        ForEach(RateControl.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if s.rate == .quality {
                        HStack {
                            Text("Kalite")
                            Slider(value: binding(\.quality), in: 0.3...1)
                            Text("\(Int(s.quality * 100))").monospacedDigit().frame(width: 30)
                        }
                    } else {
                        HStack {
                            Text("Hedef bit hızı")
                            Spacer()
                            TextField("", value: binding(\.bitrateMbps), format: .number.precision(.fractionLength(0...1))).frame(width: 70)
                            Text("Mb/sn")
                        }
                        if s.rate == .vbr {
                            HStack {
                                Text("Tepe bit hızı")
                                Spacer()
                                TextField("", value: binding(\.maxBitrateMbps), format: .number.precision(.fractionLength(0...1))).frame(width: 70)
                                Text("Mb/sn")
                            }
                        }
                        youtubeHint
                    }
                    Picker("Anahtar kare aralığı", selection: binding(\.keyframeSeconds)) {
                        Text("0,5 sn (YouTube önerisi: yarım GOP)").tag(0.5); Text("1 sn").tag(1.0); Text("2 sn").tag(2.0); Text("5 sn").tag(5.0)
                    }
                }
            }
            Section("Ses") {
                Picker("Biçim", selection: binding(\.audio)) {
                    ForEach(AudioFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if s.audio == .aac {
                    Picker("Bit hızı", selection: binding(\.audioKbps)) {
                        ForEach(AudioLimits.aacStereo48k.filter { $0 >= 96 }, id: \.self) { Text("\($0) kb/sn").tag($0) }
                    }
                    Text("YouTube stereo için 384 kb/sn önerir; Apple'ın AAC kodlayıcısı en fazla 320 kb/sn yazar (fark işitilmez).").font(.caption).foregroundStyle(Theme.text2)
                }
            }
        }
        .formStyle(.grouped)
    }

    func range(for r: Bool) -> (Double, Double) {
        let p = model.project
        return r ? (p.inPoint ?? 0, min(p.outPoint ?? p.duration, p.duration)) : (0, p.duration)
    }

    @ViewBuilder var youtubeHint: some View {
        let h = min(s.width, s.height)
        if let yt = ExportPresets.youtubeSDR.first(where: { abs($0.height - h) <= 60 }) {
            let rec = s.fps > 31 ? yt.high : yt.std
            HStack(spacing: 6) {
                Image(systemName: "play.rectangle.fill").foregroundStyle(.red)
                Text("YouTube \(yt.height)p \(s.fps > 31 ? "48–60" : "24–30") fps önerisi: \(rec.formatted()) Mb/sn")
                Spacer()
                Button("Uygula") { s.bitrateMbps = rec; s.maxBitrateMbps = rec * 1.5; custom = true }.controlSize(.small)
            }
            .font(.caption)
        }
    }

    func setSize(_ w: Int, _ h: Int) { s.width = w; s.height = h; custom = true }

    func binding<T>(_ kp: WritableKeyPath<ExportSettings, T>) -> Binding<T> {
        Binding(get: { s[keyPath: kp] }, set: { v in
            s[keyPath: kp] = v; custom = true
            if s.codec.isProRes { s.container = .mov; if s.audio == .aac { s.audio = .pcm } }
        })
    }

    var footer: some View {
        let dur = max(0, range.1 - range.0)
        let mb = (s.estimatedMbps.map { ($0 + (s.audio == .aac ? Double(s.audioKbps) / 1000 : s.audio == .pcm ? 2.3 : 0)) * dur / 8 })
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.codec.title) · \(s.width)×\(s.height) · \(s.fps.formatted()) fps · \(s.container.rawValue.uppercased())").font(.system(size: 12, weight: .medium))
                Text("Süre \(TC.format(dur, fps: s.fps))" + (mb.map { " · tahmini boyut ≈ \(fileSizeString(Int64($0 * 1_000_000)))" } ?? " · boyut içeriğe bağlı"))
                    .font(.caption).foregroundStyle(Theme.text2)
            }
            Spacer()
            Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Render al…") { start() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(dur <= 0.01 || s.width < 16 || s.height < 16)
        }
    }

    func start() {
        let p = NSSavePanel()
        let ext = s.container.ext
        p.allowedContentTypes = [ext == "mp4" ? .mpeg4Movie : .quickTimeMovie]
        let suffix = useRange ? "_aralik" : ""
        p.nameFieldStringValue = "\(fileName)\(suffix).\(ext)"
        p.directoryURL = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "editai.lastExportDir") ?? (NSHomeDirectory() + "/Movies"))
        guard p.runModal() == .OK, let url = p.url else { return }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "editai.lastExportDir")
        UserDefaults.standard.set(presetID, forKey: "editai.lastPreset")
        var st = s
        // Çözünürlükler çift sayı olmalı (4:2:0).
        st.width -= st.width % 2; st.height -= st.height % 2
        if useRange { st.rangeStart = range.0; st.rangeEnd = range.1 } else { st.rangeStart = nil; st.rangeEnd = nil }
        model.startExport(st, to: url, title: custom ? "Özel" : (presets.first { $0.id == presetID }?.name ?? ""))
        LayoutStore.shared.show(.exports)
        dismiss()
    }
}

// MARK: - Render kuyruğu paneli

struct ExportQueuePanel: View {
    @State private var model = EditorModel.shared
    var body: some View {
        if model.exportJobs.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up.on.square").font(.system(size: 28, weight: .thin))
                Text("Henüz render yok").font(.system(size: 12))
                Button("Dışa aktar…") { model.showExport = true }
            }.foregroundStyle(Theme.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.exportJobs) { j in ExportJobRow(job: j) }
                }.padding(8)
            }
        }
    }
}

struct ExportJobRow: View {
    let job: ExportJob
    @State private var showLog = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Text(job.url.lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if job.state == .running {
                    Button("İptal") { job.engine.cancel() }.controlSize(.small)
                } else if job.state == .done {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([job.url]) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Finder'da göster")
                    Button { NSWorkspace.shared.open(job.url) } label: { Image(systemName: "play.circle") }.buttonStyle(.borderless).help("Oynat")
                }
            }
            if job.state == .running { ProgressView(value: job.progress) }
            Text(statusText).font(.system(size: 10)).foregroundStyle(Theme.text2)
            if let r = job.result {
                DisclosureGroup("Kodlama ayrıntıları", isExpanded: $showLog) {
                    VStack(alignment: .leading, spacing: 2) { ForEach(r.log, id: \.self) { Text($0).font(.system(size: 10, design: .monospaced)) } }
                }.font(.system(size: 10))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
    }
    var icon: String { switch job.state { case .running: return "gearshape.2"; case .done: return "checkmark.circle.fill"; case .failed: return "exclamationmark.triangle.fill"; case .cancelled: return "xmark.circle" } }
    var color: Color { switch job.state { case .running: return Theme.accent; case .done: return .green; case .failed: return .red; case .cancelled: return .gray } }
    var statusText: String {
        switch job.state {
        case .running: return "\(job.title) · %\(Int(job.progress * 100)) · \(job.settings.codec.title) \(job.settings.width)×\(job.settings.height)"
        case .done:
            guard let r = job.result else { return "Bitti" }
            return String(format: "Bitti · %.1f sn'de %.1f sn video (%.1f× gerçek zaman) · %@ · %@", r.seconds, r.mediaDuration, r.realtimeFactor, fileSizeString(r.fileSize), r.hardware ? "donanım" : "yazılım")
        case .failed: return "Hata: \(job.error ?? "bilinmiyor")"
        case .cancelled: return "İptal edildi"
        }
    }
}

// MARK: - Sekans ayarları

struct SequenceSettingsSheet: View {
    @State private var model = EditorModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var w = 1920
    @State private var h = 1080
    @State private var fps = 30.0
    @State private var name = ""
    @State private var bg = Color.black

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sekans ayarları").font(.title3.weight(.semibold)).padding(16)
            Form {
                TextField("Proje adı", text: $name)
                Picker("Hazır boyut", selection: Binding(get: { "\(w)x\(h)" }, set: { v in let p = v.split(separator: "x").compactMap { Int($0) }; if p.count == 2 { w = p[0]; h = p[1] } })) {
                    ForEach(sizes, id: \.0) { s in Text(s.1).tag(s.0) }
                    if !sizes.contains(where: { $0.0 == "\(w)x\(h)" }) { Text("Özel (\(w)×\(h))").tag("\(w)x\(h)") }
                }
                HStack {
                    TextField("Genişlik", value: $w, format: .number)
                    Text("×")
                    TextField("Yükseklik", value: $h, format: .number)
                }
                Picker("Kare hızı", selection: $fps) {
                    ForEach([23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 120], id: \.self) { Text("\($0.formatted()) fps").tag($0) }
                }
                ColorPicker("Arka plan rengi", selection: $bg, supportsOpacity: false)
                Text("Önizleme her zaman bu çözünürlükte (veya seçtiğiniz 1/2–1/8 oranında) çizilir; render ayarları ayrıca seçilir.").font(.caption).foregroundStyle(Theme.text2)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Uygula") {
                    let ww = max(16, w - w % 2), hh = max(16, h - h % 2), f = fps, n = name, b = RGBA(bg)
                    model.edit("Sekans ayarları") { p in p.width = ww; p.height = hh; p.fps = f; p.name = n.isEmpty ? p.name : n; p.background = b }
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding(14)
        }
        .frame(width: 480, height: 470)
        .onAppear { w = model.project.width; h = model.project.height; fps = model.project.fps; name = model.project.name; bg = model.project.background.color }
    }

    let sizes: [(String, String)] = [("3840x2160", "4K UHD 3840×2160"), ("2560x1440", "QHD 2560×1440"), ("1920x1080", "Full HD 1920×1080"), ("1280x720", "HD 1280×720"),
                                     ("1080x1920", "Dikey 1080×1920 (Reels/TikTok/Shorts)"), ("1080x1350", "Instagram 4:5 1080×1350"), ("1080x1080", "Kare 1080×1080"),
                                     ("4096x2160", "DCI 4K 4096×2160")]
}
