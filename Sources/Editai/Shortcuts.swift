import SwiftUI
import AppKit

/// Uygulamadaki tüm komutlar; her birinin kısayolu ayarlardan değiştirilebilir.
enum Act: String, CaseIterable, Codable, Identifiable {
    // Oynatma
    case playPause, playForward, playReverse, pause, stepBack, stepForward, stepBack10, stepForward10
    case goStart, goEnd, prevEdit, nextEdit, markIn, markOut, clearInOut, goIn, goOut, toggleLoop
    // Düzenleme
    case split, splitAll, rippleTrimPrev, rippleTrimNext, deleteClip, rippleDelete, selectTool, razorTool
    case toggleSnap, toggleLinked, linkUnlink, duplicate, copy, cut, paste, selectAll, deselect
    case insertEdit, overwriteEdit, nudgeLeft, nudgeRight, addTransition, addText, addColor, addAdjustment
    case removeSilence, addMarker, nextMarker, prevMarker, zoomIn, zoomOut, zoomFit, undo, redo
    // Dosya ve görünüm
    case newProject, openProject, saveProject, saveProjectAs, importMedia, exportMedia, renderInOut
    case detachPreview, fullscreenPreview, maximizePanel, sequenceSettings, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: return "Oynat / Duraklat"
        case .playForward: return "İleri oynat (tekrar bas: hızlandır)"
        case .playReverse: return "Geri oynat (tekrar bas: hızlandır)"
        case .pause: return "Durdur"
        case .stepBack: return "Bir kare geri"
        case .stepForward: return "Bir kare ileri"
        case .stepBack10: return "10 kare geri"
        case .stepForward10: return "10 kare ileri"
        case .goStart: return "Başa git"
        case .goEnd: return "Sona git"
        case .prevEdit: return "Önceki kesme noktası"
        case .nextEdit: return "Sonraki kesme noktası"
        case .markIn: return "Giriş noktası (In)"
        case .markOut: return "Çıkış noktası (Out)"
        case .clearInOut: return "Giriş/çıkışı temizle"
        case .goIn: return "Giriş noktasına git"
        case .goOut: return "Çıkış noktasına git"
        case .toggleLoop: return "Döngüde oynat"
        case .split: return "Oynatma kafasında kes"
        case .splitAll: return "Tüm izlerde kes"
        case .rippleTrimPrev: return "Önceki kesmeye kadar sil, boşluğu kapat"
        case .rippleTrimNext: return "Sonraki kesmeye kadar sil, boşluğu kapat"
        case .deleteClip: return "Sil (boşluk bırak)"
        case .rippleDelete: return "Sil ve boşluğu kapat"
        case .selectTool: return "Seçim aracı"
        case .razorTool: return "Jilet aracı"
        case .toggleSnap: return "Mıknatıs (yakalama)"
        case .toggleLinked: return "Bağlantılı seçim"
        case .linkUnlink: return "Görüntü/ses bağla – ayır"
        case .duplicate: return "Çoğalt"
        case .copy: return "Kopyala"
        case .cut: return "Kes (pano)"
        case .paste: return "Yapıştır"
        case .selectAll: return "Tümünü seç"
        case .deselect: return "Seçimi kaldır"
        case .insertEdit: return "Seçili medyayı araya ekle"
        case .overwriteEdit: return "Seçili medyayı üzerine yaz"
        case .nudgeLeft: return "Klibi 1 kare sola"
        case .nudgeRight: return "Klibi 1 kare sağa"
        case .addTransition: return "Varsayılan geçişi uygula"
        case .addText: return "Yazı ekle"
        case .addColor: return "Renk katmanı ekle"
        case .addAdjustment: return "Ayar katmanı ekle"
        case .removeSilence: return "Konuşulmayan kısımları kaldır…"
        case .addMarker: return "İşaretçi ekle"
        case .nextMarker: return "Sonraki işaretçi"
        case .prevMarker: return "Önceki işaretçi"
        case .zoomIn: return "Yakınlaştır"
        case .zoomOut: return "Uzaklaştır"
        case .zoomFit: return "Zaman çizelgesini sığdır"
        case .undo: return "Geri al"
        case .redo: return "Yinele"
        case .newProject: return "Yeni proje"
        case .openProject: return "Proje aç…"
        case .saveProject: return "Kaydet"
        case .saveProjectAs: return "Farklı kaydet…"
        case .importMedia: return "Medya içe aktar…"
        case .exportMedia: return "Dışa aktar (render)…"
        case .renderInOut: return "Giriş–çıkış aralığını render al…"
        case .detachPreview: return "Önizlemeyi ayrı pencereye al / geri getir"
        case .fullscreenPreview: return "Önizleme tam ekran"
        case .maximizePanel: return "Önizlemeyi büyüt / küçült"
        case .sequenceSettings: return "Sekans ayarları…"
        case .shortcuts: return "Klavye kısayolları…"
        }
    }

    var group: String {
        switch self {
        case .playPause, .playForward, .playReverse, .pause, .stepBack, .stepForward, .stepBack10, .stepForward10, .goStart, .goEnd, .prevEdit, .nextEdit,
             .markIn, .markOut, .clearInOut, .goIn, .goOut, .toggleLoop: return "Oynatma ve gezinme"
        case .newProject, .openProject, .saveProject, .saveProjectAs, .importMedia, .exportMedia, .renderInOut: return "Dosya"
        case .detachPreview, .fullscreenPreview, .maximizePanel, .zoomIn, .zoomOut, .zoomFit, .sequenceSettings, .shortcuts: return "Görünüm"
        default: return "Düzenleme"
        }
    }

    var defaultBinding: KeyBinding? {
        switch self {
        case .playPause: return KeyBinding("space")
        case .playForward: return KeyBinding("l")
        case .playReverse: return KeyBinding("j")
        case .pause: return KeyBinding("k")
        case .stepBack: return KeyBinding("left")
        case .stepForward: return KeyBinding("right")
        case .stepBack10: return KeyBinding("left", [.shift])
        case .stepForward10: return KeyBinding("right", [.shift])
        case .goStart: return KeyBinding("home")
        case .goEnd: return KeyBinding("end")
        case .prevEdit: return KeyBinding("up")
        case .nextEdit: return KeyBinding("down")
        case .markIn: return KeyBinding("i")
        case .markOut: return KeyBinding("o")
        case .clearInOut: return KeyBinding("x", [.option])
        case .goIn: return KeyBinding("i", [.shift])
        case .goOut: return KeyBinding("o", [.shift])
        case .toggleLoop: return KeyBinding("l", [.command, .shift])
        case .split: return KeyBinding("c")
        case .splitAll: return KeyBinding("c", [.shift])
        case .rippleTrimPrev: return KeyBinding("q")
        case .rippleTrimNext: return KeyBinding("w")
        case .deleteClip: return KeyBinding("delete")
        case .rippleDelete: return KeyBinding("delete", [.shift])
        case .selectTool: return KeyBinding("v")
        case .razorTool: return KeyBinding("b")
        case .toggleSnap: return KeyBinding("s")
        case .toggleLinked: return KeyBinding("l", [.command, .option])
        case .linkUnlink: return KeyBinding("l", [.command])
        case .duplicate: return KeyBinding("d", [.command])
        case .copy: return KeyBinding("c", [.command])
        case .cut: return KeyBinding("x", [.command])
        case .paste: return KeyBinding("v", [.command])
        case .selectAll: return KeyBinding("a", [.command])
        case .deselect: return KeyBinding("a", [.command, .shift])
        case .insertEdit: return KeyBinding(",")
        case .overwriteEdit: return KeyBinding(".")
        case .nudgeLeft: return KeyBinding("left", [.option])
        case .nudgeRight: return KeyBinding("right", [.option])
        case .addTransition: return KeyBinding("t", [.command])
        case .addText: return KeyBinding("t")
        case .addColor: return nil
        case .addAdjustment: return KeyBinding("a", [.option])
        case .removeSilence: return KeyBinding("s", [.option])
        case .addMarker: return KeyBinding("m")
        case .nextMarker: return KeyBinding("m", [.shift])
        case .prevMarker: return KeyBinding("m", [.option])
        case .zoomIn: return KeyBinding("=")
        case .zoomOut: return KeyBinding("-")
        case .zoomFit: return KeyBinding("\\")
        case .undo: return KeyBinding("z", [.command])
        case .redo: return KeyBinding("z", [.command, .shift])
        case .newProject: return KeyBinding("n", [.command])
        case .openProject: return KeyBinding("o", [.command])
        case .saveProject: return KeyBinding("s", [.command])
        case .saveProjectAs: return KeyBinding("s", [.command, .shift])
        case .importMedia: return KeyBinding("i", [.command])
        case .exportMedia: return KeyBinding("e", [.command])
        case .renderInOut: return KeyBinding("e", [.command, .shift])
        case .detachPreview: return KeyBinding("p", [.command, .shift])
        case .fullscreenPreview: return KeyBinding("f", [.command, .shift])
        case .maximizePanel: return KeyBinding("`")
        case .sequenceSettings: return KeyBinding("k", [.command, .shift])
        case .shortcuts: return KeyBinding("k", [.command, .option])
        }
    }
}

struct KeyBinding: Codable, Hashable {
    struct Mods: OptionSet, Codable, Hashable {
        let rawValue: Int
        static let command = Mods(rawValue: 1), shift = Mods(rawValue: 2), option = Mods(rawValue: 4), control = Mods(rawValue: 8)
    }
    var key: String
    var mods: Mods
    init(_ key: String, _ mods: Mods = []) { self.key = key; self.mods = mods }

    static let specialNames: [UInt16: String] = [123: "left", 124: "right", 125: "down", 126: "up", 49: "space", 51: "delete", 117: "forwarddelete",
                                                 115: "home", 119: "end", 36: "return", 76: "return", 53: "escape", 48: "tab", 116: "pageup", 121: "pagedown",
                                                 122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12"]

    init?(event e: NSEvent) {
        var m: Mods = []
        let f = e.modifierFlags
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.control) { m.insert(.control) }
        if let s = KeyBinding.specialNames[e.keyCode] { key = s }
        else if let c = e.characters(byApplyingModifiers: []), !c.isEmpty { key = c.lowercased() }
        else { return nil }
        mods = m
    }

    var display: String {
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        let names = ["left": "←", "right": "→", "up": "↑", "down": "↓", "space": "Boşluk", "delete": "⌫", "forwarddelete": "⌦", "home": "↖", "end": "↘",
                     "return": "↩", "escape": "Esc", "tab": "⇥", "pageup": "⇞", "pagedown": "⇟"]
        return s + (names[key] ?? key.uppercased())
    }

    /// Menüde göstermek için SwiftUI kısayolu (yalnızca ⌘ içerenler menüye bağlanır).
    var menuShortcut: KeyboardShortcut? {
        guard mods.contains(.command) else { return nil }
        var em: EventModifiers = []
        if mods.contains(.command) { em.insert(.command) }
        if mods.contains(.shift) { em.insert(.shift) }
        if mods.contains(.option) { em.insert(.option) }
        if mods.contains(.control) { em.insert(.control) }
        let k: KeyEquivalent
        switch key {
        case "left": k = .leftArrow; case "right": k = .rightArrow; case "up": k = .upArrow; case "down": k = .downArrow
        case "space": k = .space; case "delete": k = .delete; case "return": k = .return; case "escape": k = .escape; case "tab": k = .tab
        case "home": k = .home; case "end": k = .end; case "pageup": k = .pageUp; case "pagedown": k = .pageDown
        default:
            guard key.count == 1, let ch = key.first else { return nil }
            k = KeyEquivalent(ch)
        }
        return KeyboardShortcut(k, modifiers: em)
    }
}

/// Kısayol eşlemeleri: UserDefaults'ta saklanır, NSEvent izleyicisiyle uygulanır.
@MainActor @Observable
final class ShortcutStore {
    static let shared = ShortcutStore()
    private(set) var bindings: [Act: KeyBinding] = [:]
    /// Kayıt modunda olan eylem (ayarlar penceresinde bir sonraki tuş vuruşu buna atanır).
    var recording: Act?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored var handler: ((Act) -> Bool)?

    private let key = "editai.shortcuts.v1"

    init() { load() }

    func binding(_ a: Act) -> KeyBinding? { bindings[a] }

    func load() {
        var b: [Act: KeyBinding] = [:]
        for a in Act.allCases { if let d = a.defaultBinding { b[a] = d } }
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([String: KeyBinding?].self, from: data) {
            for (k, v) in saved { if let a = Act(rawValue: k) { b[a] = v } }
        }
        bindings = b
    }

    private func save() {
        var out: [String: KeyBinding?] = [:]
        for a in Act.allCases where bindings[a] != a.defaultBinding { out[a.rawValue] = .some(bindings[a]) }
        if let d = try? JSONEncoder().encode(out) { UserDefaults.standard.set(d, forKey: key) }
    }

    func set(_ a: Act, _ kb: KeyBinding?) {
        if let kb { for (o, v) in bindings where v == kb && o != a { bindings[o] = nil } }
        bindings[a] = kb
        save()
    }
    func reset(_ a: Act) { set(a, a.defaultBinding) }
    func resetAll() { UserDefaults.standard.removeObject(forKey: key); load() }

    func conflict(_ kb: KeyBinding, except a: Act) -> Act? { bindings.first { $0.value == kb && $0.key != a }?.key }

    func action(for kb: KeyBinding) -> Act? { bindings.first { $0.value == kb }?.key }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return MainActor.assumeIsolated { self.handle(e) }
        }
        // Metin alanı dışına (zaman çizelgesi, önizleme…) tıklanınca odağı bırak; yoksa Space gibi kısayollar arama kutusuna yazı olarak gider.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { e in
            MainActor.assumeIsolated {
                guard let w = e.window, let tv = w.firstResponder as? NSTextView, tv.isFieldEditor || tv.isEditable else { return }
                let p = tv.convert(e.locationInWindow, from: nil)
                if !tv.bounds.contains(p) { w.makeFirstResponder(nil) }
            }
            return e
        }
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        if let r = recording {
            if e.keyCode == 53 { recording = nil; return nil }          // Esc: iptal
            if let kb = KeyBinding(event: e) { set(r, kb) }
            recording = nil
            return nil
        }
        // Metin alanında yazılırken kısayolları devre dışı bırak.
        if let fr = e.window?.firstResponder, fr is NSTextView || fr is NSTextField { return e }
        // Sayfa (sheet), açma/kaydetme paneli ve modal pencerelerde çalışma: Boşluk/Sil arkadaki zaman çizelgesini etkilemesin.
        if let w = e.window, w.isSheet || w is NSPanel || (NSApp.modalWindow != nil && NSApp.modalWindow === w) { return e }
        // Ayarlar gibi yardımcı pencerelerde (önizleme penceresi hariç) çalışma.
        if let w = e.window, w.identifier?.rawValue.contains("Settings") == true || w.title.contains("Ayarlar") { return e }
        guard let kb = KeyBinding(event: e), let a = action(for: kb) else { return e }
        return handler?(a) == true ? nil : e
    }
}

// MARK: - Ayarlar penceresi: kısayol düzenleyici

struct ShortcutsSettingsView: View {
    @State private var store = ShortcutStore.shared
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Komut ara", text: $search).textFieldStyle(.plain)
                Spacer()
                Button("Tümünü varsayılana döndür") { store.resetAll() }
            }
            .padding(10)
            Divider()
            List {
                ForEach(groups, id: \.self) { g in
                    Section(g) {
                        ForEach(filtered.filter { $0.group == g }) { a in row(a) }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            Text("Bir kısayolu değiştirmek için kutuya tıklayın ve yeni tuş birleşimine basın. Esc iptal eder. Aynı tuş başka bir komuttaysa oradan kaldırılır.")
                .font(.caption).foregroundStyle(.secondary).padding(8)
        }
    }

    var filtered: [Act] {
        let s = search.lowercased()
        return Act.allCases.filter { s.isEmpty || $0.title.lowercased().contains(s) || ($0.defaultBinding?.display.lowercased().contains(s) ?? false) }
    }
    var groups: [String] { ["Oynatma ve gezinme", "Düzenleme", "Dosya", "Görünüm"].filter { g in filtered.contains { $0.group == g } } }

    @ViewBuilder func row(_ a: Act) -> some View {
        HStack {
            Text(a.title)
            Spacer()
            Button {
                store.recording = store.recording == a ? nil : a
            } label: {
                Text(store.recording == a ? "Tuşa basın…" : (store.binding(a)?.display ?? "—"))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 90)
                    .padding(.vertical, 3).padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 5).fill(store.recording == a ? Theme.accent.opacity(0.35) : Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            Button { store.reset(a) } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless).help("Varsayılan: \(a.defaultBinding?.display ?? "yok")")
                .opacity(store.binding(a) == a.defaultBinding ? 0.25 : 1)
            Button { store.set(a, nil) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless).help("Kısayolu kaldır")
        }
    }
}
