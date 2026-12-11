import SwiftUI
import AppKit
import EditaiCore

struct MediaPanel: View {
    @State private var model = EditorModel.shared
    @State private var search = ""
    @State private var grid = true
    @State private var dropping = false

    var items: [MediaInfo] {
        model.media.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { model.importMedia() } label: { Label("İçe aktar", systemImage: "plus") }.controlSize(.small)
                SearchField(text: $search, prompt: "Medya ara")
                Picker("", selection: $grid) {
                    Image(systemName: "square.grid.2x2").tag(true)
                    Image(systemName: "list.bullet").tag(false)
                }.pickerStyle(.segmented).frame(width: 64).labelsHidden()
            }
            .padding(6)
            Divider()
            if model.media.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 30, weight: .thin))
                    Text("Dosyaları buraya sürükleyin").font(.system(size: 12))
                    Text("MP4, MOV, HEVC, ProRes, AV1, MP3, WAV, JPG, PNG, HEIC…").font(.system(size: 10)).foregroundStyle(Theme.text2)
                }
                .foregroundStyle(Theme.text2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 200), spacing: 8)], spacing: 8) {
                        ForEach(items) { m in MediaTile(m: m) }
                    }
                    .padding(8)
                }
            } else {
                List(items, selection: Binding(get: { model.selectedMedia }, set: { model.selectedMedia = $0 })) { m in
                    MediaRow(m: m).tag(m.id)
                }
                .listStyle(.plain)
            }
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 4).stroke(Theme.accent, lineWidth: 2).padding(2) } }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await model.addMedia(urls) }
            return true
        } isTargeted: { dropping = $0 }
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.text2)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 12))
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless) }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.3)))
    }
}

struct MediaThumb: View {
    let m: MediaInfo
    @State private var cache = ThumbCache.shared
    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.4))
            if m.kind == .audio {
                Image(systemName: "waveform").font(.system(size: 26)).foregroundStyle(Theme.clipColor(.audio))
            } else if let s = cache.strip(m.url, duration: max(1, m.duration), isImage: m.kind == .image), let img = s.images[safe: min(s.images.count - 1, 1)] ?? s.images.first {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

struct MediaTile: View {
    let m: MediaInfo
    @State private var model = EditorModel.shared
    var body: some View {
        let sel = model.selectedMedia == m.id
        let missing = !FileManager.default.fileExists(atPath: m.url.path)
        VStack(alignment: .leading, spacing: 3) {
            MediaThumb(m: m)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .bottomTrailing) {
                    if m.kind != .image {
                        Text(TC.short(m.duration)).font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 4).padding(.vertical, 1).background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3)).padding(3)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if m.isHDR { Text("HDR").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 3).background(Color.orange, in: RoundedRectangle(cornerRadius: 2)).padding(3) }
                }
                .overlay { if missing { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
                .overlay(alignment: .bottomLeading) { ProxyBadge(url: m.url).padding(3) }
            Text(m.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
            Text(m.summary).font(.system(size: 9)).foregroundStyle(Theme.text2).lineLimit(1)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6).fill(sel ? Theme.accent.opacity(0.3) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.selectedMedia = m.id; model.place(m, at: model.playhead) }
        .onTapGesture { model.selectedMedia = m.id }
        .onDrag { model.selectedMedia = m.id; return NSItemProvider(object: "media:\(m.id.uuidString)" as NSString) }
        .contextMenu { MediaMenu(m: m) }
        .help("Çift tıkla: oynatma kafasına ekle · Sürükle: zaman çizelgesine bırak (⌘ ile araya ekle)")
    }
}

struct MediaRow: View {
    let m: MediaInfo
    @State private var model = EditorModel.shared
    var body: some View {
        HStack(spacing: 8) {
            MediaThumb(m: m).frame(width: 54, height: 30).clipShape(RoundedRectangle(cornerRadius: 3))
            VStack(alignment: .leading, spacing: 1) {
                Text(m.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text(m.summary).font(.system(size: 9)).foregroundStyle(Theme.text2).lineLimit(1)
            }
            Spacer()
            if m.kind != .image { Text(TC.short(m.duration)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.text2) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.place(m, at: model.playhead) }
        .onDrag { NSItemProvider(object: "media:\(m.id.uuidString)" as NSString) }
        .contextMenu { MediaMenu(m: m) }
    }
}

struct MediaMenu: View {
    let m: MediaInfo
    @State private var model = EditorModel.shared
    var body: some View {
        Button("Oynatma kafasına ekle") { model.place(m, at: model.playhead) }
        Button("Araya ekle (V1/A1)") { model.place(m, at: model.playhead, vTrack: 0, aTrack: 0, insert: true) }
        Button("Zaman çizelgesinin sonuna ekle") { model.appendToEnd(m) }
        if m.kind == .video {
            Divider()
            if ProxyManager.shared.hasProxy(m.url) {
                Button("Proxy'yi sil") { ProxyManager.shared.delete(m) }
            } else if ProxyManager.shared.progress(m.url) == nil {
                Button("Proxy oluştur (720p)") { ProxyManager.shared.create(m) }
            }
        }
        Divider()
        Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([m.url]) }
        Button("Projeden kaldır") {
            if model.project.allClips.contains(where: { $0.mediaURL == m.url }) { model.flash("Bu medya zaman çizelgesinde kullanılıyor") }
            else { model.media.removeAll { $0.id == m.id } }
        }
    }
}

// MARK: - Proje bilgisi paneli

struct ProjectInfoPanel: View {
    @State private var model = EditorModel.shared
    var body: some View {
        let p = model.project
        Form {
            Section("Sekans") {
                LabeledContent("Ad", value: p.name)
                LabeledContent("Çözünürlük", value: "\(p.width)×\(p.height)")
                LabeledContent("Kare hızı", value: "\(p.fps.formatted()) fps")
                LabeledContent("Süre", value: TC.format(p.duration, fps: p.fps))
                LabeledContent("Klipler", value: "\(p.allClips.count)  (\(p.videoTracks.count) video, \(p.audioTracks.count) ses izi)")
                Button("Sekans ayarları…") { model.showSequenceSettings = true }
            }
            Section("İşaretçiler") {
                if p.markers.isEmpty { Text("İşaretçi yok — M tuşu ile ekleyin").foregroundStyle(Theme.text2) }
                ForEach(p.markers) { m in
                    HStack {
                        Image(systemName: "bookmark.fill").foregroundStyle(.yellow)
                        Text(m.name)
                        Spacer()
                        Text(TC.format(m.t, fps: p.fps)).font(.system(.caption, design: .monospaced))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.seek(m.t) }
                }
            }
            Section("Geri alma") {
                LabeledContent("Son işlem", value: model.undoName ?? "—")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

/// Medya kutusunda proxy durumu: hazırsa "P", oluşturuluyorsa ilerleme.
struct ProxyBadge: View {
    let url: URL
    @State private var proxies = ProxyManager.shared
    var body: some View {
        if let p = proxies.progress(url) {
            HStack(spacing: 3) {
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini)
                Text("Proxy %\(Int(p * 100))").font(.system(size: 8, weight: .bold))
            }
            .padding(.horizontal, 4).padding(.vertical, 1).background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
            .help("Önizleme için hafif kopya oluşturuluyor")
        } else if proxies.hasProxy(url) {
            Text("P").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 3)
                .background(proxies.enabled ? Color.green : Color.gray, in: RoundedRectangle(cornerRadius: 2))
                .help(proxies.enabled ? "Önizlemede proxy kullanılıyor (render özgün dosyadan)" : "Proxy var, kapalı")
        }
    }
}
