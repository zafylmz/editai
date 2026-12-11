import SwiftUI
import AppKit
import EditaiCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            NSWindow.allowsAutomaticWindowTabbing = false
            let model = EditorModel.shared
            model.fontFamilies = FontLibrary.registerFonts(in: Self.fontsDirectory())
            ShortcutStore.shared.handler = { a in EditorModel.shared.perform(a) }
            ShortcutStore.shared.install()
            // Son projeyi ya da kurtarma dosyasını aç.
            if let last = UserDefaults.standard.string(forKey: "editai.lastProject"), FileManager.default.fileExists(atPath: last) {
                model.open(URL(fileURLWithPath: last))
            } else if FileManager.default.fileExists(atPath: EditorModel.recoveryURL.path) {
                model.open(EditorModel.recoveryURL)
                model.projectURL = nil
                model.flash("Kaydedilmemiş son çalışmanız kurtarıldı")
            }
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { EditorModel.shared.autosave() } }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let m = EditorModel.shared
            if m.exportJobs.contains(where: { $0.state == .running }) {
                let a = NSAlert()
                a.messageText = "Render devam ediyor"
                a.informativeText = "Çıkarsanız render iptal edilir."
                a.addButton(withTitle: "Bekle"); a.addButton(withTitle: "İptal et ve çık")
                if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            }
            if m.confirmDiscard() {
                if m.projectURL != nil { try? FileManager.default.removeItem(at: EditorModel.recoveryURL) }
                return .terminateNow
            }
            return .terminateCancel
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let m = EditorModel.shared
            let projects = urls.filter { $0.pathExtension == "editai" }
            if let p = projects.first, m.confirmDiscard() { m.open(p) }
            let mediaURLs = urls.filter { $0.pathExtension != "editai" }
            if !mediaURLs.isEmpty { Task { await m.addMedia(mediaURLs) } }
        }
    }

    /// Paket içindeki Google Fonts klasörü (geliştirme sırasında kaynak ağacındaki).
    static func fontsDirectory() -> URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Fonts"), FileManager.default.fileExists(atPath: r.path) { return r }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Fonts")
        return src
    }
}

@main
struct EditaiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = EditorModel.shared
    @State private var keys = ShortcutStore.shared

    var body: some Scene {
        Window("Editai", id: "main") {
            MainWindow()
                .frame(minWidth: 1100, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1680, height: 1000)
        .commands { commands }

        Window("Önizleme", id: "preview") {
            DetachedPreviewWindow().preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 760)
        .commandsRemoved()

        Settings {
            SettingsView().preferredColorScheme(.dark)
        }
    }

    @CommandsBuilder var commands: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newProject)
            item(.openProject)
            Divider()
            item(.saveProject)
            item(.saveProjectAs)
            Divider()
            item(.importMedia)
            item(.exportMedia)
            item(.renderInOut)
        }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .undoRedo) {
            item(.undo, title: model.undoName.map { "Geri al: \($0)" })
            item(.redo, title: model.redoName.map { "Yinele: \($0)" })
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            item(.duplicate)
            item(.deleteClip)
            item(.rippleDelete)
            item(.deselect)
        }
        CommandMenu("Klip") {
            item(.split)
            item(.splitAll)
            item(.rippleTrimPrev)
            item(.rippleTrimNext)
            Divider()
            item(.nudgeLeft)
            item(.nudgeRight)
            item(.linkUnlink)
            Divider()
            item(.addTransition)
            item(.addText)
            item(.addColor)
            item(.addAdjustment)
            Divider()
            item(.removeSilence)
            Divider()
            item(.insertEdit)
            item(.overwriteEdit)
        }
        CommandMenu("Sekans") {
            item(.sequenceSettings)
            Button("Video izi ekle") { model.addTrack(.video) }
            Button("Ses izi ekle") { model.addTrack(.audio) }
            Divider()
            item(.markIn)
            item(.markOut)
            item(.clearInOut)
            item(.goIn)
            item(.goOut)
            Divider()
            item(.addMarker)
            item(.nextMarker)
            item(.prevMarker)
            Divider()
            item(.toggleSnap, title: model.snapping ? "Mıknatısı kapat" : "Mıknatısı aç")
            item(.toggleLinked, title: model.linkedSelection ? "Bağlantılı seçimi kapat" : "Bağlantılı seçimi aç")
        }
        CommandMenu("Oynatma") {
            item(.playPause)
            item(.playForward)
            item(.playReverse)
            item(.pause)
            Divider()
            item(.stepBack)
            item(.stepForward)
            item(.prevEdit)
            item(.nextEdit)
            item(.goStart)
            item(.goEnd)
            Divider()
            item(.toggleLoop)
            Picker("Önizleme kalitesi", selection: Binding(get: { model.previewQuality }, set: { model.previewQuality = $0 })) {
                ForEach(PreviewQuality.allCases) { Text($0.title).tag($0) }
            }
        }
        CommandGroup(before: .windowArrangement) {
            item(.detachPreview)
            item(.fullscreenPreview)
            item(.maximizePanel)
            Divider()
            item(.zoomIn)
            item(.zoomOut)
            item(.zoomFit)
            Divider()
            Menu("Paneller") {
                ForEach(PanelID.allCases) { p in Button(p.title) { LayoutStore.shared.show(p) } }
            }
            Button("Önizleme sağda") { LayoutStore.shared.movePreviewToSide(left: false) }
            Button("Önizleme solda") { LayoutStore.shared.movePreviewToSide(left: true) }
            Button("Varsayılan düzene dön") { LayoutStore.shared.reset() }
            Divider()
        }
        CommandGroup(after: .appSettings) {
            item(.shortcuts)
        }
    }

    /// Menü öğesi: ⌘ içeren kısayollar menüde gösterilir; diğerleri (C, Q, I, O…) başlığa eklenir.
    @ViewBuilder func item(_ a: Act, title: String? = nil) -> some View {
        let kb = keys.binding(a)
        let t = title ?? a.title
        if let sc = kb?.menuShortcut, a != .copy, a != .paste, a != .cut, a != .selectAll {
            Button(t) { model.perform(a) }.keyboardShortcut(sc)
        } else if let kb {
            Button("\(t)  [\(kb.display)]") { model.perform(a) }
        } else {
            Button(t) { model.perform(a) }
        }
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Genel", systemImage: "gearshape") }
            ShortcutsSettingsView().tabItem { Label("Klavye kısayolları", systemImage: "keyboard") }
            AboutSettings().tabItem { Label("Donanım", systemImage: "cpu") }
        }
        .frame(width: 680, height: 560)
    }
}

struct GeneralSettings: View {
    @State private var model = EditorModel.shared
    var body: some View {
        Form {
            Section("Zaman çizelgesi") {
                HStack {
                    Text("Görsel ve yazı varsayılan süresi")
                    Spacer()
                    TextField("", value: Binding(get: { model.defaultStillDuration }, set: { model.defaultStillDuration = max(0.1, $0) }), format: .number).frame(width: 60)
                    Text("sn")
                }
                HStack {
                    Text("Varsayılan geçiş süresi")
                    Spacer()
                    TextField("", value: Binding(get: { model.defaultTransitionDuration }, set: { model.defaultTransitionDuration = max(0.04, $0) }), format: .number).frame(width: 60)
                    Text("sn")
                }
            }
            Section("Önizleme") {
                Picker("Önizleme kalitesi", selection: Binding(get: { model.previewQuality }, set: { model.previewQuality = $0 })) {
                    ForEach(PreviewQuality.allCases) { Text($0 == .auto ? "Otomatik (4K'da 1/2, 8K'da 1/4)" : $0.title).tag($0) }
                }
                Text("Önizleme kalitesi yalnızca oynatmayı etkiler; render her zaman tam çözünürlükte ve 10-bit kodeklerde 16-bit kayan nokta boru hattıyla yapılır.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Kayıt") {
                Text("Proje her dakika otomatik kaydedilir. Hiç kaydedilmemiş projeler kurtarma dosyasına yazılır ve sonraki açılışta geri yüklenir.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutSettings: View {
    let caps = CodecCapabilities.probe()
    var body: some View {
        Form {
            Section("Bu Mac'teki medya motoru") {
                LabeledContent("Donanım kodlayıcılar", value: caps.hardwareEncoders.joined(separator: ", "))
                LabeledContent("Donanım çözücüler", value: caps.hardwareDecoders.joined(separator: ", "))
                LabeledContent("GPU", value: FrameRenderer.device.name)
            }
            Section("Editai") {
                LabeledContent("Sürüm", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "geliştirme")
                Text("Yazı tipleri SIL Open Font License / Apache lisansı altında Google Fonts'tan gelir (lisanslar uygulama paketinde).").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
