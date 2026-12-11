import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

/// Yerleştirilebilir paneller (önizleme ve zaman çizelgesi dahil hepsi taşınabilir).
enum PanelID: String, Codable, CaseIterable, Identifiable {
    case preview, timeline, media, effects, inspector, scopes, history, exports
    var id: String { rawValue }
    var title: String {
        switch self {
        case .preview: return "Program"; case .timeline: return "Zaman çizelgesi"
        case .media: return "Medya"; case .effects: return "Efektler"; case .inspector: return "Efekt Kontrolleri"
        case .scopes: return "Skoplar"; case .history: return "Proje"; case .exports: return "Render kuyruğu"
        }
    }
    var icon: String {
        switch self {
        case .preview: return "play.rectangle"; case .timeline: return "timeline.selection"
        case .media: return "photo.on.rectangle"; case .effects: return "sparkles"; case .inspector: return "slider.horizontal.3"
        case .scopes: return "waveform.path.ecg.rectangle"; case .history: return "info.circle"; case .exports: return "square.and.arrow.up.on.square"
        }
    }
}

enum DockAxis: String, Codable { case horizontal, vertical }
enum DockZone { case left, right, top, bottom, center }

/// Düzen ağacı: yatay/dikey bölmeler ve sekmeli yapraklar.
indirect enum DockNode: Codable, Equatable {
    case split(id: UUID, axis: DockAxis, children: [DockNode], weights: [Double])
    case leaf(id: UUID, tabs: [PanelID], selected: PanelID)

    var id: UUID { switch self { case .split(let i, _, _, _): return i; case .leaf(let i, _, _): return i } }
    var panels: [PanelID] {
        switch self {
        case .leaf(_, let t, _): return t
        case .split(_, _, let c, _): return c.flatMap(\.panels)
        }
    }

    static func leaf(_ tabs: [PanelID], _ sel: PanelID? = nil) -> DockNode { .leaf(id: UUID(), tabs: tabs, selected: sel ?? tabs[0]) }
    static func split(_ axis: DockAxis, _ children: [DockNode], _ weights: [Double]) -> DockNode { .split(id: UUID(), axis: axis, children: children, weights: weights) }

    /// Varsayılan: solda üstte paneller + altta yarı yükseklik zaman çizelgesi, sağda tam yükseklik önizleme.
    static var standard: DockNode {
        .split(.horizontal, [
            .split(.vertical, [
                .split(.horizontal, [.leaf([.media, .effects]), .leaf([.inspector, .scopes, .history, .exports])], [1, 1]),
                .leaf([.timeline]),
            ], [0.5, 0.5]),
            .leaf([.preview]),
        ], [0.6, 0.4])
    }

    /// Paneli ağaçtan çıkarır; boş yaprakları ve tek çocuklu bölmeleri toplar.
    func removing(_ p: PanelID) -> DockNode? {
        switch self {
        case .leaf(let id, var tabs, let sel):
            tabs.removeAll { $0 == p }
            if tabs.isEmpty { return nil }
            return .leaf(id: id, tabs: tabs, selected: tabs.contains(sel) ? sel : tabs[0])
        case .split(let id, let axis, let children, let weights):
            var nc: [DockNode] = [], nw: [Double] = []
            for (c, w) in zip(children, weights) { if let r = c.removing(p) { nc.append(r); nw.append(w) } }
            if nc.isEmpty { return nil }
            if nc.count == 1 { return nc[0] }
            return .split(id: id, axis: axis, children: nc, weights: nw)
        }
    }

    /// Paneli hedef yaprağın bir kenarına (yeni bölme) veya ortasına (sekme) yerleştirir.
    func inserting(_ p: PanelID, at target: UUID, zone: DockZone) -> DockNode {
        switch self {
        case .leaf(let id, let tabs, _) where id == target:
            if zone == .center { return .leaf(id: id, tabs: tabs + [p], selected: p) }
            let axis: DockAxis = (zone == .left || zone == .right) ? .horizontal : .vertical
            let new = DockNode.leaf([p])
            let first = zone == .left || zone == .top
            return .split(axis, first ? [new, self] : [self, new], [0.5, 0.5])
        case .leaf:
            return self
        case .split(let id, let axis, let children, let weights):
            if zone != .center, let i = children.firstIndex(where: { $0.id == target }), case .leaf = children[i] {
                let zAxis: DockAxis = (zone == .left || zone == .right) ? .horizontal : .vertical
                if zAxis == axis {
                    var nc = children, nw = weights
                    let half = nw[i] / 2
                    nw[i] = half
                    let at = (zone == .left || zone == .top) ? i : i + 1
                    nc.insert(.leaf([p]), at: at); nw.insert(half, at: at)
                    return .split(id: id, axis: axis, children: nc, weights: nw)
                }
            }
            return .split(id: id, axis: axis, children: children.map { $0.inserting(p, at: target, zone: zone) }, weights: weights)
        }
    }

    func mapNode(_ id: UUID, _ f: (DockNode) -> DockNode) -> DockNode {
        if self.id == id { return f(self) }
        if case .split(let i, let a, let c, let w) = self { return .split(id: i, axis: a, children: c.map { $0.mapNode(id, f) }, weights: w) }
        return self
    }

    func contains(node id: UUID) -> Bool {
        if self.id == id { return true }
        if case .split(_, _, let c, _) = self { return c.contains { $0.contains(node: id) } }
        return false
    }

    var firstLeafID: UUID {
        switch self { case .leaf(let id, _, _): return id; case .split(_, _, let c, _): return c[0].firstLeafID }
    }
    func leafID(containing p: PanelID) -> UUID? {
        switch self {
        case .leaf(let id, let t, _): return t.contains(p) ? id : nil
        case .split(_, _, let c, _): return c.lazy.compactMap { $0.leafID(containing: p) }.first
        }
    }
}

@MainActor @Observable
final class LayoutStore {
    static let shared = LayoutStore()
    private static let key = "editai.dock.v2"
    var root: DockNode = LayoutStore.loadRoot() {
        didSet { if root != oldValue, let d = try? JSONEncoder().encode(root) { UserDefaults.standard.set(d, forKey: Self.key) } }
    }
    /// Sürüklenmekte olan panel (bırakma bölgelerini göstermek için).
    var draggingPanel: PanelID?
    @ObservationIgnored private var dragWatch: Timer?

    private static func loadRoot() -> DockNode {
        if let d = UserDefaults.standard.data(forKey: key), let n = try? JSONDecoder().decode(DockNode.self, from: d),
           n.panels.contains(.preview), n.panels.contains(.timeline) { return n }
        return .standard
    }

    func reset() { root = .standard }

    func move(_ p: PanelID, to target: UUID, zone: DockZone) {
        if let leaf = root.leafID(containing: p), leaf == target, zone == .center { select(p, in: target); return }
        guard let without = root.removing(p) else { return }
        if without.contains(node: target) { root = without.inserting(p, at: target, zone: zone) }
        else { root = insertAtRoot(without, p, zone) }
    }

    func insertAtRoot(_ base: DockNode, _ p: PanelID, _ zone: DockZone) -> DockNode {
        switch zone {
        case .left: return .split(.horizontal, [.leaf([p]), base], [0.35, 0.65])
        case .right, .center: return .split(.horizontal, [base, .leaf([p])], [0.65, 0.35])
        case .top: return .split(.vertical, [.leaf([p]), base], [0.35, 0.65])
        case .bottom: return .split(.vertical, [base, .leaf([p])], [0.65, 0.35])
        }
    }

    func moveToRoot(_ p: PanelID, _ z: DockZone) {
        guard let without = root.removing(p) else { return }
        root = insertAtRoot(without, p, z)
    }

    func movePreviewToSide(left: Bool) {
        guard let without = root.removing(.preview) else { return }
        root = .split(.horizontal, left ? [.leaf([.preview]), without] : [without, .leaf([.preview])], left ? [0.4, 0.6] : [0.6, 0.4])
    }

    func show(_ p: PanelID) {
        if let id = root.leafID(containing: p) { select(p, in: id); return }
        let target = root.leafID(containing: .inspector) ?? root.leafID(containing: .media) ?? root.firstLeafID
        root = root.inserting(p, at: target, zone: .center)
    }

    func close(_ p: PanelID) {
        guard root.panels.count > 1, let r = root.removing(p) else { return }
        root = r
    }

    func select(_ p: PanelID, in leaf: UUID) {
        root = root.mapNode(leaf) { n in
            if case .leaf(let id, let t, _) = n { return .leaf(id: id, tabs: t, selected: p) }
            return n
        }
    }

    func setWeights(_ split: UUID, _ w: [Double]) {
        root = root.mapNode(split) { n in
            if case .split(let id, let a, let c, _) = n { return .split(id: id, axis: a, children: c, weights: w) }
            return n
        }
    }

    /// Panel sürüklemesi başladı: fare bırakılınca durumu temizle (iptal edilen sürüklemeler dahil).
    func beginPanelDrag(_ p: PanelID) {
        draggingPanel = p
        dragWatch?.invalidate()
        dragWatch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    t.invalidate(); self.dragWatch = nil
                    Task { @MainActor in try? await Task.sleep(nanoseconds: 300_000_000); self.draggingPanel = nil }
                }
            }
        }
    }
}

// MARK: - Ağacı çizen görünümler

struct DockNodeView: View {
    let node: DockNode
    var body: some View {
        switch node {
        case .leaf(let id, let tabs, let sel):
            DockLeafView(leafID: id, tabs: tabs, selected: sel)
        case .split(let id, let axis, let children, let weights):
            DockSplitView(splitID: id, axis: axis, children: children, weights: weights)
        }
    }
}

struct DockSplitView: View {
    let splitID: UUID
    let axis: DockAxis
    let children: [DockNode]
    let weights: [Double]
    @State private var store = LayoutStore.shared
    @State private var dragStart: [Double]?
    let d: CGFloat = 5

    var body: some View {
        GeometryReader { g in
            let total = (axis == .horizontal ? g.size.width : g.size.height) - d * CGFloat(children.count - 1)
            let sum = max(0.0001, weights.reduce(0, +))
            let sizes = weights.map { max(60, total * CGFloat($0 / sum)) }
            let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ForEach(Array(children.enumerated()), id: \.element.id) { i, c in
                    DockNodeView(node: c)
                        .frame(width: axis == .horizontal ? sizes[i] : nil, height: axis == .vertical ? sizes[i] : nil)
                    if i < children.count - 1 { divider(i, total: total) }
                }
            }
        }
    }

    func divider(_ i: Int, total: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.65))
            Rectangle().fill(Color.white.opacity(0.06)).frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
        }
        .frame(width: axis == .horizontal ? d : nil, height: axis == .vertical ? d : nil)
        .contentShape(Rectangle())
        .cursor(axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in
                if dragStart == nil { dragStart = weights }
                guard let w0 = dragStart, i + 1 < w0.count else { return }
                let sum = w0.reduce(0, +)
                let delta = Double((axis == .horizontal ? v.translation.width : v.translation.height) / max(1, total)) * sum
                let minW = sum * Double(80 / max(80, total))
                var w = w0
                let pair = w0[i] + w0[i + 1]
                w[i] = min(max(minW, w0[i] + delta), pair - minW)
                w[i + 1] = pair - w[i]
                store.setWeights(splitID, w)
            }
            .onEnded { _ in dragStart = nil })
    }
}

struct DockLeafView: View {
    let leafID: UUID
    let tabs: [PanelID]
    let selected: PanelID
    @State private var store = LayoutStore.shared
    @State private var model = EditorModel.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            DockPanelContent(panel: selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected == .preview ? Color.black : Theme.panel)
        }
        .clipped()
        .overlay {
            if let p = store.draggingPanel, tabs != [p] {
                DockDropOverlay(leafID: leafID)
            }
        }
    }

    var header: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { p in tab(p) }
            Spacer(minLength: 0)
            if selected == .preview {
                Button { model.previewMaximized.toggle() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless).help("Önizlemeyi büyüt (`)").padding(.horizontal, 4)
                Button { model.togglePreviewDetached() } label: { Image(systemName: "rectangle.portrait.and.arrow.right") }
                    .buttonStyle(.borderless).help("Ayrı pencereye al: başka monitöre sürükleyip tam ekran yapabilirsiniz (⇧⌘P)").padding(.horizontal, 4)
            }
            Menu {
                ForEach(PanelID.allCases) { p in
                    Button { store.move(p, to: leafID, zone: .center) } label: { Label("\(p.title) panelini buraya al", systemImage: p.icon) }
                }
                Divider()
                Button("Varsayılan düzene dön") { store.reset() }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26).padding(.trailing, 4)
        }
        .frame(height: 28)
        .background(Theme.panelHeader)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    func tab(_ p: PanelID) -> some View {
        let sel = selected == p
        return HStack(spacing: 5) {
            Image(systemName: p.icon).font(.system(size: 10))
            Text(p.title).font(.system(size: 11, weight: sel ? .semibold : .regular)).lineLimit(1)
        }
        .padding(.horizontal, 10).frame(height: 28)
        .foregroundStyle(sel ? Color.white : Theme.text2)
        .background(sel ? Theme.panel : Color.clear)
        .overlay(alignment: .top) { if sel { Rectangle().fill(Theme.accent).frame(height: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { store.select(p, in: leafID) }
        .onDrag {
            store.beginPanelDrag(p)
            return NSItemProvider(object: "panel:\(p.rawValue)" as NSString)
        } preview: {
            Label(p.title, systemImage: p.icon).font(.system(size: 12, weight: .semibold)).padding(8)
                .background(Theme.accent.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
        }
        .help("Başlıktan tutup başka bir panelin kenarına veya ortasına sürükleyin")
        .contextMenu {
            Menu("Şuraya taşı") {
                Button("Pencerenin soluna") { store.moveToRoot(p, .left) }
                Button("Pencerenin sağına") { store.moveToRoot(p, .right) }
                Button("Pencerenin üstüne") { store.moveToRoot(p, .top) }
                Button("Pencerenin altına") { store.moveToRoot(p, .bottom) }
            }
            Button("Ayrı bölmede aç (sağa)") { store.move(p, to: leafID, zone: .right) }
            Divider()
            Button("Paneli kapat") { store.close(p) }
        }
    }
}

/// Sürükleme sırasında panelin dört kenarında ve ortasında bırakma bölgeleri.
struct DockDropOverlay: View {
    let leafID: UUID
    @State private var zone: DockZone?

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black.opacity(zone == nil ? 0.08 : 0.15)
                ForEach(Array([DockZone.left, .right, .top, .bottom, .center].enumerated()), id: \.offset) { _, z in
                    let r = indicator(z, g.size)
                    RoundedRectangle(cornerRadius: 5)
                        .fill(zone == z ? Theme.accent : Color.white.opacity(0.18))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.6), lineWidth: 1))
                        .overlay(Image(systemName: icon(z)).font(.system(size: 11, weight: .bold)).foregroundStyle(.white))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }
                if let z = zone {
                    let r = previewRect(z, g.size)
                    RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.28))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                        .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
                }
            }
            .contentShape(Rectangle())
            .onDrop(of: [.utf8PlainText, .plainText], delegate: DockDropDelegate(leafID: leafID, size: g.size, zone: $zone))
        }
    }

    func icon(_ z: DockZone) -> String {
        switch z { case .left: return "arrow.left"; case .right: return "arrow.right"; case .top: return "arrow.up"; case .bottom: return "arrow.down"; case .center: return "square.on.square" }
    }

    func indicator(_ z: DockZone, _ s: CGSize) -> CGRect {
        let c = CGPoint(x: s.width / 2, y: s.height / 2), k: CGFloat = 30, gap: CGFloat = 38
        switch z {
        case .left: return CGRect(x: c.x - gap - k / 2, y: c.y - k / 2, width: k, height: k)
        case .right: return CGRect(x: c.x + gap - k / 2, y: c.y - k / 2, width: k, height: k)
        case .top: return CGRect(x: c.x - k / 2, y: c.y - gap - k / 2, width: k, height: k)
        case .bottom: return CGRect(x: c.x - k / 2, y: c.y + gap - k / 2, width: k, height: k)
        case .center: return CGRect(x: c.x - k / 2, y: c.y - k / 2, width: k, height: k)
        }
    }

    func previewRect(_ z: DockZone, _ s: CGSize) -> CGRect {
        let i: CGFloat = 4
        switch z {
        case .left: return CGRect(x: i, y: i, width: s.width / 2 - i, height: s.height - 2 * i)
        case .right: return CGRect(x: s.width / 2, y: i, width: s.width / 2 - i, height: s.height - 2 * i)
        case .top: return CGRect(x: i, y: i, width: s.width - 2 * i, height: s.height / 2 - i)
        case .bottom: return CGRect(x: i, y: s.height / 2, width: s.width - 2 * i, height: s.height / 2 - i)
        case .center: return CGRect(x: i, y: i, width: s.width - 2 * i, height: s.height - 2 * i)
        }
    }
}

struct DockDropDelegate: DropDelegate {
    let leafID: UUID
    let size: CGSize
    @Binding var zone: DockZone?

    static func zone(at p: CGPoint, in s: CGSize) -> DockZone {
        let fx = p.x / max(1, s.width), fy = p.y / max(1, s.height)
        let d: [(DockZone, CGFloat)] = [(.left, fx), (.right, 1 - fx), (.top, fy), (.bottom, 1 - fy)]
        let m = d.min { $0.1 < $1.1 }!
        return m.1 < 0.3 ? m.0 : .center
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        zone = Self.zone(at: info.location, in: size)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { zone = nil }
    func performDrop(info: DropInfo) -> Bool {
        let z = Self.zone(at: info.location, in: size)
        zone = nil
        MainActor.assumeIsolated {
            let store = LayoutStore.shared
            if let p = store.draggingPanel { store.move(p, to: leafID, zone: z) }
            store.draggingPanel = nil
        }
        return true
    }
}

struct DockPanelContent: View {
    let panel: PanelID
    @State private var model = EditorModel.shared
    var body: some View {
        switch panel {
        case .preview:
            if model.previewDetached {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.portrait.and.arrow.right").font(.system(size: 26, weight: .thin))
                    Text("Önizleme ayrı pencerede").font(.system(size: 12))
                    Button("Geri getir") { model.togglePreviewDetached() }
                }.foregroundStyle(Theme.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { PreviewPanel(showHeader: false) }
        case .timeline: TimelineView()
        case .media: MediaPanel()
        case .effects: EffectsPanel()
        case .inspector: InspectorPanel()
        case .scopes: ScopesPanel()
        case .history: ProjectInfoPanel()
        case .exports: ExportQueuePanel()
        }
    }
}

// MARK: - Ana pencere

struct MainWindow: View {
    @State private var model = EditorModel.shared
    @State private var store = LayoutStore.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            content
            StatusBar()
        }
        .background(Theme.bg)
        .onAppear {
            model.openWindow = { openWindow(id: $0) }
            model.dismissWindow = { dismissWindow(id: $0) }
            model.openSettings = { openSettings() }
        }
        .sheet(isPresented: $model.showExport) { ExportSheet(rangeOnly: model.exportPresetRange) }
        .sheet(isPresented: $model.showSequenceSettings) { SequenceSettingsSheet() }
        .sheet(isPresented: Binding(get: { model.silenceClip != nil }, set: { if !$0 { model.silenceClip = nil } })) {
            if let id = model.silenceClip { SilenceSheet(clipID: id) }
        }
        .sheet(isPresented: Binding(get: { model.captionClip != nil }, set: { if !$0 { model.captionClip = nil } })) {
            if let id = model.captionClip { CaptionSheet(clipID: id) }
        }
        .navigationTitle(model.project.name + (model.dirty ? " — düzenlendi" : ""))
        .toolbar { MainToolbar() }
    }

    @ViewBuilder var content: some View {
        if model.previewMaximized && !model.previewDetached {
            VStack(spacing: 0) {
                HStack {
                    Text("Program").font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button { model.previewMaximized = false } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }.buttonStyle(.borderless)
                }.padding(.horizontal, 10).frame(height: 28).background(Theme.panelHeader)
                PreviewPanel(showHeader: false)
            }
        } else if model.previewDetached, let r = store.root.removing(.preview) {
            DockNodeView(node: r)
        } else {
            DockNodeView(node: store.root)
        }
    }
}

struct MainToolbar: ToolbarContent {
    @State private var model = EditorModel.shared
    @State private var store = LayoutStore.shared
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.importMedia() } label: { Label("İçe aktar", systemImage: "plus.rectangle.on.folder") }.help("Medya içe aktar")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.undo() } label: { Label("Geri al", systemImage: "arrow.uturn.backward") }.disabled(!model.canUndo).help(model.undoName.map { "Geri al: \($0)" } ?? "Geri al")
            Button { model.redo() } label: { Label("Yinele", systemImage: "arrow.uturn.forward") }.disabled(!model.canRedo)
            Menu {
                Button("Önizleme sağda (tam yükseklik)") { store.movePreviewToSide(left: false) }
                Button("Önizleme solda (tam yükseklik)") { store.movePreviewToSide(left: true) }
                Button(model.previewDetached ? "Önizlemeyi geri getir" : "Önizlemeyi ayrı pencereye al") { model.togglePreviewDetached() }
                Divider()
                ForEach(PanelID.allCases) { p in Button("\(p.title) panelini göster") { store.show(p) } }
                Divider()
                Button("Varsayılan düzene dön") { store.reset() }
            } label: { Label("Düzen", systemImage: "rectangle.3.group") }.help("Çalışma alanı düzeni — panelleri başlıklarından sürükleyerek de taşıyabilirsiniz")
            Button { model.showExport = true } label: { Label("Dışa aktar", systemImage: "square.and.arrow.up") }
                .help("Render / dışa aktar (⌘E)")
                .buttonStyle(.borderedProminent)
        }
    }
}

struct StatusBar: View {
    @State private var model = EditorModel.shared
    @State private var proxies = ProxyManager.shared
    var body: some View {
        HStack(spacing: 12) {
            if let t = model.toast {
                Label(t, systemImage: "info.circle").lineLimit(1).transition(.opacity)
            } else {
                Text("Hazır").foregroundStyle(Theme.text2)
            }
            Spacer()
            if let s = proxies.activeSummary {
                HStack(spacing: 6) {
                    ProgressView(value: s.progress).frame(width: 90).controlSize(.small)
                    Text("Proxy oluşturuluyor (\(s.count))").lineLimit(1)
                }
            }
            ForEach(model.tasks) { job in
                HStack(spacing: 6) {
                    ProgressView(value: job.progress).frame(width: 90).controlSize(.small)
                    Text(job.title).lineLimit(1)
                }
            }
            if let job = model.exportJobs.first(where: { $0.state == .running }) {
                HStack(spacing: 6) {
                    ProgressView(value: job.progress).frame(width: 140).controlSize(.small)
                    Text("Render %\(Int(job.progress * 100)) · \(job.url.lastPathComponent)").lineLimit(1)
                    Button { job.engine.cancel() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).help("İptal")
                }
            }
            Text("\(model.project.width)×\(model.project.height) · \(model.project.fps.formatted()) fps")
                .foregroundStyle(Theme.text2)
                .onTapGesture { model.showSequenceSettings = true }
            Text("Önizleme: \(model.previewQuality.title)\(proxies.enabled ? " · Proxy" : "")").foregroundStyle(Theme.text2)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Theme.panelHeader)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }
}
