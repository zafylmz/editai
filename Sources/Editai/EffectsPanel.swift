import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

struct EffectsPanel: View {
    @State private var model = EditorModel.shared
    @State private var search = ""
    @State private var userLUTs = UserLUTs.list()
    @State private var open: Set<String> = ["Geçişler", "Yazı şablonları", "Ses", "Üreteçler", EffectCategory.color.rawValue, EffectCategory.lut.rawValue, "Kendi LUT'larım"]

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $search, prompt: "Efekt, geçiş veya şablon ara").padding(6)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    section("Geçişler", count: transitions.count) {
                        ForEach(transitions, id: \.self) { t in
                            EffectItem(title: t.title, icon: "rectangle.righthalf.inset.filled.arrow.right", tint: .cyan, payload: "transition:\(t.rawValue)",
                                       help: "Bir klibin başına/sonuna sürükleyin; çift tıklayınca seçili klibin başına uygulanır") {
                                model.applyTransition(t)
                            }
                        }
                    }
                    section("Yazı şablonları", count: textPresets.count) {
                        ForEach(textPresets) { tp in
                            EffectItem(title: tp.name, icon: "textformat", tint: .pink, payload: "text:\(tp.id)", fontPreview: tp.font,
                                       help: "Çift tıkla: oynatma kafasına ekle") {
                                model.addText(tp)
                            }
                        }
                    }
                    section("Ses", count: 1) {
                        EffectItem(title: "BİP sesi (sansür)", icon: "speaker.wave.2.fill", tint: .green, payload: "gen:beep",
                                   help: "Ses izine sürükleyin: alttaki sesi bölerek yerleşir; kenarlarından çekerek uzatın. Çift tıkla: oynatma kafasına ekle") { model.addBeep() }
                    }
                    section("Üreteçler", count: 3) {
                        EffectItem(title: "Ayar katmanı", icon: "slider.horizontal.3", tint: .gray, payload: "gen:adjustment",
                                   help: "Altındaki tüm izlere efekt uygular") { model.addAdjustment() }
                        EffectItem(title: "Düz renk", icon: "square.fill", tint: .orange, payload: "gen:color", help: "Renk katmanı") { model.addColor() }
                        EffectItem(title: "Degrade", icon: "square.fill.on.square.fill", tint: .orange, payload: "gen:gradient", help: "İki renkli degrade") { model.addGradient() }
                    }
                    ForEach(EffectCategory.allCases, id: \.self) { cat in
                        let list = effects(cat)
                        if !list.isEmpty {
                            section(cat.rawValue, count: list.count) {
                                ForEach(list, id: \.id) { d in
                                    EffectItem(title: d.name, icon: icon(cat), tint: cat == .lut ? .orange : .purple, payload: "effect:\(d.id)",
                                               help: cat == .lut
                                                ? "\(CineLUTs.look(String(d.id.dropFirst(5)))?.detail ?? "")\nKlibe sürükleyin ya da boş bir V izine bırakıp altındaki tüm parçalara uygulayın (ayar katmanı)"
                                                : "Bir klibin üzerine sürükleyin veya seçili kliplere çift tıklayarak uygulayın") {
                                        model.applyEffect(d.id)
                                    }
                                }
                            }
                            if cat == .lut { userLUTSection }
                        }
                    }
                }
            }
            Divider()
            Text("Sürükleyip klibin üzerine bırakın · Çift tıkla: seçili kliplere uygula")
                .font(.system(size: 10)).foregroundStyle(Theme.text2).padding(5)
        }
    }

    @ViewBuilder var userLUTSection: some View {
        let list = userLUTs.filter { s.isEmpty || $0.deletingPathExtension().lastPathComponent.lowercased().contains(s) || "lut".contains(s) }
        section("Kendi LUT'larım", count: list.count) {
            ForEach(list, id: \.self) { u in
                EffectItem(title: u.deletingPathExtension().lastPathComponent, icon: "cube", tint: .yellow, payload: "lutfile:\(u.path)",
                           help: "\(u.lastPathComponent)\nKlibe sürükleyin ya da boş bir V izine bırakıp ayar katmanı oluşturun") {
                    if let (e, n) = model.effectInstance(payload: "lutfile:\(u.path)") { model.applyEffectInstance(e, name: n) }
                }
                .contextMenu {
                    Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                    Button("Listeden kaldır (çöpe at)") { try? FileManager.default.trashItem(at: u, resultingItemURL: nil); userLUTs = UserLUTs.list() }
                }
            }
        }
        if open.contains("Kendi LUT'larım") || !s.isEmpty {
            HStack(spacing: 6) {
                Button(".cube ekle…") { UserLUTs.importFiles(); userLUTs = UserLUTs.list() }
                Button("Klasörü aç") { NSWorkspace.shared.open(UserLUTs.folder) }
                Button { userLUTs = UserLUTs.list() } label: { Image(systemName: "arrow.clockwise") }.help("Yenile")
            }
            .controlSize(.small).padding(.horizontal, 6).padding(.bottom, 6)
        }
    }

    var s: String { search.lowercased() }
    var transitions: [TransitionType] { TransitionType.allCases.filter { s.isEmpty || $0.title.lowercased().contains(s) } }
    var textPresets: [TextPreset] { TextPreset.all.filter { s.isEmpty || $0.name.lowercased().contains(s) } }
    func effects(_ c: EffectCategory) -> [EffectDef] { EffectRegistry.all.filter { $0.category == c && (s.isEmpty || $0.name.lowercased().contains(s) || c.rawValue.lowercased().contains(s)) } }

    func icon(_ c: EffectCategory) -> String {
        switch c {
        case .color: return "paintpalette"; case .lut: return "camera.filters"; case .blur: return "drop"; case .stylize: return "wand.and.stars"; case .light: return "sun.max"
        case .distort: return "tornado"; case .keying: return "person.crop.rectangle"; case .overlay: return "rectangle.on.rectangle"; case .ai: return "brain"
        }
    }

    @ViewBuilder func section<C: View>(_ title: String, count: Int, @ViewBuilder _ content: () -> C) -> some View {
        let isOpen = !s.isEmpty || open.contains(title)
        PanelSectionHeader(title: "\(title)  ·  \(count)", open: Binding(get: { isOpen }, set: { v in if v { open.insert(title) } else { open.remove(title) } }))
        if isOpen && count > 0 {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 4)], spacing: 4) { content() }
                .padding(6)
        }
    }
}

struct EffectItem: View {
    let title: String
    let icon: String
    let tint: Color
    let payload: String
    var fontPreview: String? = nil
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(tint).frame(width: 16)
            Text(title).font(fontPreview.map { .custom($0, size: 12) } ?? .system(size: 11)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.white.opacity(0.1) : Color.white.opacity(0.04)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2, perform: action)
        .onDrag { NSItemProvider(object: payload as NSString) }
        .help(help)
    }
}

/// Kullanıcının kendi .cube LUT kitaplığı (~/Library/Application Support/Editai/LUTs).
enum UserLUTs {
    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai/LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func list() -> [URL] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "cube" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    @MainActor static func importFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        p.message = "Kitaplığa eklenecek 3B LUT (.cube) dosyalarını seçin (örn. DJI D-Log M → Rec.709)"
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            let d = folder.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.copyItem(at: u, to: d)
        }
    }
}
