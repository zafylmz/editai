import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import EditaiCore

struct ProjectFile: Codable {
    var version = 1
    var project: Project
    var media: [MediaInfo]
}

enum EditTool: String { case select, razor }

/// Arka planda çalışan bir dışa aktarma işi.
@MainActor @Observable
final class ExportJob: Identifiable {
    enum State { case running, done, failed, cancelled }
    let id = UUID()
    let url: URL
    let settings: ExportSettings
    let title: String
    var progress = 0.0
    var state: State = .running
    var result: ExportResult?
    var error: String?
    let started = Date()
    @ObservationIgnored let engine = ExportEngine()
    init(url: URL, settings: ExportSettings, title: String) { self.url = url; self.settings = settings; self.title = title }
}

@MainActor @Observable
final class EditorModel {
    static let shared = EditorModel()

    var project = Project() {
        didSet { if project != oldValue { projectDidChange() } }
    }
    var media: [MediaInfo] = [] {
        didSet { ProxyManager.shared.sync(media) }
    }
    var selection: Set<UUID> = []
    /// Denetçide gösterilen klip (bağlantılı seçimde tıklanan klip).
    var focusClip: UUID?
    var selectedMedia: UUID?
    var projectURL: URL?
    var dirty = false
    var tool: EditTool = .select
    var snapping = true
    var linkedSelection = true
    var toast: String?
    var showExport = false
    var exportPresetRange = false
    var showSequenceSettings = false
    /// Sessizlik kaldırma penceresinin hedef klibi.
    var silenceClip: UUID?
    var captionClip: UUID?
    var tasks: [BackgroundTask] = []
    var previewDetached = false
    var previewMaximized = false
    var exportJobs: [ExportJob] = []
    var fontFamilies: [String] = []
    var previewQuality: PreviewQuality = PreviewQuality(rawValue: UserDefaults.standard.string(forKey: "editai.previewQuality") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(previewQuality.rawValue, forKey: "editai.previewQuality"); preview.update(project, quality: previewQuality, force: true) }
    }
    var defaultStillDuration: Double = UserDefaults.standard.object(forKey: "editai.still") as? Double ?? 5 {
        didSet { UserDefaults.standard.set(defaultStillDuration, forKey: "editai.still") }
    }
    var defaultTransitionDuration: Double = UserDefaults.standard.object(forKey: "editai.trans") as? Double ?? 0.8 {
        didSet { UserDefaults.standard.set(defaultTransitionDuration, forKey: "editai.trans") }
    }

    let transport = Transport()
    @ObservationIgnored lazy var preview: PreviewEngine = {
        let e = PreviewEngine(transport: transport)
        e.loopRange = { [weak self] in
            guard let self, let a = self.project.inPoint, let b = self.project.outPoint, b > a else { return nil }
            return (a, b)
        }
        return e
    }()

    // Pencere eylemleri (kök görünüm bağlar).
    @ObservationIgnored var openWindow: ((String) -> Void)?
    @ObservationIgnored var dismissWindow: ((String) -> Void)?
    @ObservationIgnored var openSettings: (() -> Void)?
    @ObservationIgnored var timelineZoom: ((Act) -> Void)?

    // Geri al
    private struct Snapshot { let name: String; let project: Project; let selection: Set<UUID> }
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var lastCoalesce: String?
    @ObservationIgnored private var lastEditTime = Date.distantPast
    @ObservationIgnored private var suppressUndo = false
    @ObservationIgnored private var clipboard: [(TrackKind, Int, Clip)] = []
    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var fps: Double { project.fps }
    var frame: Double { 1 / project.fps }
    var playhead: Double { transport.time }

    init() {}

    private func projectDidChange() {
        dirty = true
        preview.update(project, quality: previewQuality)
    }

    func flash(_ s: String) {
        toast = s
        let cur = s
        Task { try? await Task.sleep(nanoseconds: 3_500_000_000); if toast == cur { toast = nil } }
    }

    // MARK: - Düzenleme ve geri alma

    /// Tüm proje değişiklikleri buradan geçer: geri alma kaydı tutulur. Aynı `coalesce` anahtarıyla art arda gelen değişiklikler tek adımda birleşir (sürgüler).
    func edit(_ name: String, coalesce: String? = nil, _ body: (inout Project) -> Void) {
        var p = project
        body(&p)
        p.removeSlivers()
        guard p != project else { return }
        // Kilitli izler hiçbir işlemle değişmez (taşıma, kesme, efekt, denetçi…): işlemi tümden reddet.
        if let name = p.lockViolation(from: project) {
            flash("\(name) izi kilitli — değişiklik yapılmadı (kilidi iz başlığından açın)")
            NSSound.beep()
            return
        }
        let now = Date()
        if let c = coalesce, c == lastCoalesce, now.timeIntervalSince(lastEditTime) < 1.5 {
            // Aynı sürükleme: önceki geri alma kaydını koru.
        } else {
            undoStack.append(Snapshot(name: name, project: project, selection: selection))
            if undoStack.count > 400 { undoStack.removeFirst(undoStack.count - 400) }
            redoStack.removeAll()
        }
        lastCoalesce = coalesce; lastEditTime = now
        project = p
        let ids = Set(p.allClips.map(\.id))
        selection = selection.filter { ids.contains($0) }
        if let f = focusClip, !ids.contains(f) { focusClip = selection.first }
    }

    func undo() {
        guard let s = undoStack.popLast() else { flash("Geri alınacak bir şey yok"); return }
        redoStack.append(Snapshot(name: s.name, project: project, selection: selection))
        lastCoalesce = nil
        project = s.project; selection = s.selection
        flash("Geri alındı: \(s.name)")
    }
    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(Snapshot(name: s.name, project: project, selection: selection))
        lastCoalesce = nil
        project = s.project; selection = s.selection
        flash("Yinelendi: \(s.name)")
    }

    // MARK: - Seçim

    func linked(_ ids: Set<UUID>) -> Set<UUID> {
        guard linkedSelection else { return ids }
        let links = Set(ids.compactMap { project.clip($0)?.linkID })
        guard !links.isEmpty else { return ids }
        return ids.union(project.allClips.filter { $0.linkID.map(links.contains) ?? false }.map(\.id))
    }

    func select(_ id: UUID, extend: Bool) {
        let group = linked([id])
        if extend {
            if selection.contains(id) { selection.subtract(group) } else { selection.formUnion(group) }
        } else if !selection.contains(id) {
            selection = group
        }
        focusClip = id
    }

    var focused: Clip? {
        if let f = focusClip, selection.contains(f), let c = project.clip(f) { return c }
        if let id = selection.first(where: { project.clip($0)?.isVisual == true }) ?? selection.first { return project.clip(id) }
        return nil
    }

    // MARK: - Taşıma

    func seek(_ t: Double) { preview.seek(max(0, t)) }
    func step(_ frames: Int) { preview.pause(); seek(project.frameSnap(playhead) + Double(frames) * frame) }

    func gotoEdit(next: Bool) {
        let pts = project.editPoints + project.markers.map(\.t)
        let t = playhead
        if next { if let n = pts.filter({ $0 > t + frame / 2 }).min() { seek(n) } }
        else { if let p = pts.filter({ $0 < t - frame / 2 }).max() { seek(p) } }
    }

    // MARK: - Medya

    func importMedia() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .audio, .image, .mpeg4Movie, .quickTimeMovie]
        panel.message = "Video, ses ve görsel dosyalarını seçin"
        if panel.runModal() == .OK { Task { await addMedia(panel.urls) } }
    }

    @discardableResult
    func addMedia(_ urls: [URL]) async -> [MediaInfo] {
        var added: [MediaInfo] = []
        var unsupported: [String] = []
        for u in urls {
            if let existing = media.first(where: { $0.url == u }) { added.append(existing); continue }
            if MediaProbe.convertExts.contains(u.pathExtension.lowercased()) { unsupported.append(u.lastPathComponent); continue }
            do { let m = try await MediaProbe.probe(u); media.append(m); added.append(m) }
            catch { unsupported.append(u.lastPathComponent) }
        }
        if !unsupported.isEmpty { flash("Açılamadı: \(unsupported.joined(separator: ", ")) — MKV/WebM gibi biçimleri önce MP4/MOV'a dönüştürün") }
        else if !added.isEmpty { flash("\(added.count) medya eklendi") }
        if !added.isEmpty { dirty = true }
        return added
    }

    func mediaInfo(_ id: UUID) -> MediaInfo? { media.first { $0.id == id } }

    /// İlk video eklenirken sekansı kaynağa uydurur (çözünürlük ve kare hızı).
    private func matchSequence(to m: MediaInfo) {
        guard project.allClips.isEmpty, m.kind == .video, m.width > 0, m.height > 0 else { return }
        let std: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 120]
        let f = std.min(by: { abs($0 - m.fps) < abs($1 - m.fps) }) ?? 30
        let w = m.width - m.width % 2, h = m.height - m.height % 2
        if project.width != w || project.height != h || abs(project.fps - f) > 0.001 {
            project.width = w; project.height = h; project.fps = m.fps > 0 ? f : project.fps
            flash("Sekans kaynağa uyduruldu: \(w)×\(h) · \(f.formatted()) fps")
        }
    }

    /// Medyayı zaman çizelgesine yerleştirir. `vTrack`/`aTrack` nil ise ilk boş iz seçilir.
    func place(_ m: MediaInfo, at t0: Double, vTrack: Int? = nil, aTrack: Int? = nil, insert: Bool = false) {
        matchSequence(to: m)   // boş sekansta ilk video eklenmeden önce kaynağa uydurulur
        let t = project.frameSnap(max(0, t0))
        var items: [(TrackKind, Int, Clip)] = []
        let link = UUID()
        switch m.kind {
        case .video:
            let d = m.duration
            var v = Clip(kind: .video, name: m.name, mediaURL: m.url, start: t, duration: d, sourceDuration: d)
            if m.hasAudio { v.linkID = link }
            let vt = vTrack ?? (insert ? 0 : project.freeTrack(.video, t, t + d) ?? project.trackCount(.video))
            items.append((.video, vt, v))
            if m.hasAudio {
                var a = Clip(kind: .audio, name: m.name, mediaURL: m.url, start: t, duration: d, sourceDuration: d)
                a.linkID = link
                let at = aTrack ?? (insert ? 0 : project.freeTrack(.audio, t, t + d) ?? project.trackCount(.audio))
                items.append((.audio, at, a))
            }
        case .audio:
            let d = m.duration
            let a = Clip(kind: .audio, name: m.name, mediaURL: m.url, start: t, duration: d, sourceDuration: d)
            let at = aTrack ?? (insert ? 0 : project.freeTrack(.audio, t, t + d) ?? project.trackCount(.audio))
            items.append((.audio, at, a))
        case .image:
            let d = defaultStillDuration
            var c = Clip(kind: .image, name: m.name, mediaURL: m.url, start: t, duration: d)
            c.transform.fit = .fit
            let vt = vTrack ?? (insert ? 0 : project.freeTrack(.video, t, t + d) ?? project.trackCount(.video))
            items.append((.video, vt, c))
        }
        edit(insert ? "Araya ekle" : "Klip ekle") { p in
            p.place(items, insert: insert)
        }
        selection = Set(items.map { $0.2.id }); focusClip = items.first?.2.id
    }

    func editFromBin(insert: Bool) {
        guard let id = selectedMedia, let m = mediaInfo(id) else { flash("Önce Medya panelinde bir dosya seçin"); return }
        place(m, at: playhead, vTrack: insert ? 0 : nil, aTrack: insert ? 0 : nil, insert: insert)
    }

    func appendToEnd(_ m: MediaInfo) {
        let end = project.videoTracks.first.map(\.end) ?? 0
        place(m, at: m.kind == .audio ? (project.audioTracks.first?.end ?? 0) : end, vTrack: 0, aTrack: 0)
    }

    // MARK: - Üreteçler

    private func placeGenerated(_ c: Clip, name: String) {
        var c = c
        c.start = project.frameSnap(playhead)
        let vt = project.freeTrack(.video, from: 1, c.start, c.end) ?? project.trackCount(.video)
        edit(name) { $0.place([(.video, vt, c)], insert: false) }
        selection = [c.id]; focusClip = c.id
    }

    func addText(_ preset: TextPreset? = nil) {
        var st = TextStyle(text: preset?.sample ?? "Yeni yazı")
        preset?.apply(&st)
        var c = Clip(kind: .text, name: "Yazı", start: 0, duration: 5)
        c.text = st
        c.transform.y = Anim(preset?.y ?? 0.5)
        placeGenerated(c, name: "Yazı ekle")
    }

    func addColor() {
        var c = Clip(kind: .color, name: "Renk", start: 0, duration: defaultStillDuration)
        c.gradient = false
        placeGenerated(c, name: "Renk katmanı ekle")
    }

    func addGradient() {
        let c = Clip(kind: .color, name: "Degrade", start: 0, duration: defaultStillDuration)
        placeGenerated(c, name: "Degrade ekle")
    }

    /// Ayar katmanı ekler ve altındaki görüntüyü kaplayacak şekilde boyutlandırır:
    /// - `at` verilmezse ve görüntü klipleri seçiliyse: seçili kliplerin baştan sona aralığı,
    /// - değilse o andaki (kesilmiş parçalar dahil) bitişik klip dizisinin tamamı.
    /// Katman, kapsadığı kliplerin üstündeki ilk boş V izine yerleşir.
    func addAdjustment(at time: Double? = nil, track: Int? = nil, effects: [EffectInstance] = [], name: String = "Ayar katmanı") {
        let vt = project.videoTracks
        func isBase(_ c: Clip) -> Bool { c.isVisual && c.kind != .adjustment }
        let sel = time == nil ? selection.compactMap { id -> (Int, Clip)? in
            guard let l = project.location(of: id), l.kind == .video, let c = project.clip(id), isBase(c) else { return nil }
            return (l.track, c)
        } : []
        var a: Double, b: Double, top: Int
        if !sel.isEmpty {
            a = sel.map(\.1.start).min()!; b = sel.map(\.1.end).max()!; top = sel.map(\.0).max()!
        } else {
            let t = project.frameSnap(time ?? playhead)
            // Tüm V izlerindeki görüntü kliplerini zaman aralıklarına çevir, bitişik/çakışanları birleştir.
            var iv: [(Double, Double)] = vt.flatMap { $0.clips.filter(isBase).map { ($0.start, $0.end) } }.sorted { $0.0 < $1.0 }
            var merged: [(Double, Double)] = []
            for x in iv {
                if let l = merged.last, x.0 <= l.1 + frame * 1.5 { merged[merged.count - 1].1 = max(l.1, x.1) } else { merged.append(x) }
            }
            iv = merged
            if let r = iv.first(where: { t >= $0.0 - eps && t < $0.1 }) { a = r.0; b = r.1 }
            else { a = t; b = t + max(defaultStillDuration, 5) }
            top = vt.indices.filter { i in vt[i].clips.contains { isBase($0) && $0.start < b - eps && $0.end > a + eps } }.max() ?? -1
        }
        var c = Clip(kind: .adjustment, name: name, start: a, duration: max(frame, b - a))
        c.effects = effects
        let from = max(top + 1, track ?? 0)
        let ti = project.freeTrack(.video, from: from, c.start, c.end) ?? max(from, project.trackCount(.video))
        edit(effects.isEmpty ? "Ayar katmanı ekle" : "Ayar katmanı (\(name))") { $0.place([(.video, ti, c)], insert: false) }
        selection = [c.id]; focusClip = c.id
        flash(String(format: "%@ V%d izine eklendi (%.1f sn) — altındaki tüm görüntüye etki eder", name, ti + 1, c.duration))
    }

    /// Sürükle-bırak yükünden efekt örneği üretir: "effect:<id>" ya da "lutfile:<yol>".
    func effectInstance(payload s: String) -> (EffectInstance, String)? {
        if s.hasPrefix("effect:"), let d = EffectRegistry.def(String(s.dropFirst(7))) { return (EffectRegistry.make(d.id), d.name) }
        if s.hasPrefix("lutfile:") {
            let u = URL(fileURLWithPath: String(s.dropFirst(8)))
            var e = EffectRegistry.make("lut"); e.file = u
            return (e, u.deletingPathExtension().lastPathComponent)
        }
        return nil
    }

    func applyEffectInstance(_ e: EffectInstance, name: String, to ids: Set<UUID>? = nil) {
        let all = (ids ?? selection).filter { project.clip($0)?.isVisual == true }
        let targets = unlocked(all)
        guard !targets.isEmpty else {
            flash(all.isEmpty ? "Efekt uygulamak için bir görüntü klibi seçin ya da efekti boş bir V izine bırakıp ayar katmanı oluşturun" : "Seçili klipler kilitli izde — efekt uygulanmadı")
            return
        }
        edit("\(name) efekti") { p in for t in targets { p.update(t) { var n = e; n.id = UUID(); $0.effects.append(n) } } }
        flash("\(name) uygulandı")
    }

    // MARK: - Efektler ve geçişler

    func applyEffect(_ id: String, to ids: Set<UUID>? = nil) {
        guard let def = EffectRegistry.def(id) else { return }
        applyEffectInstance(EffectRegistry.make(id), name: def.name, to: ids)
    }

    /// Geçişi klibin girişine (öncesinde bitişik klip varsa kesmeye) ya da çıkışına uygular.
    func applyTransition(_ type: TransitionType, to id: UUID? = nil, edge: Int = 0) {
        guard let cid = id ?? focused?.id ?? selection.first, let c = project.clip(cid), c.isVisual else {
            flash("Geçiş için bir görüntü klibi seçin"); return
        }
        let d = min(defaultTransitionDuration, c.duration / 2)
        edit("\(type.title) geçişi") { p in
            p.update(cid) { cl in
                if edge > 0 { cl.transitionOut = TransitionSpec(type, d) } else { cl.transitionIn = TransitionSpec(type, d) }
            }
        }
    }

    /// Bırakılan noktaya en yakın kesmeye (iki klibin ortasına) ya da klibin başına/sonuna geçiş koyar.
    func applyTransition(_ type: TransitionType, near t: Double, clip id: UUID) {
        guard let l = project.location(of: id), l.kind == .video, let c = project.clip(id) else { flash("Geçiş için bir görüntü klibi seçin"); return }
        let clips = project.videoTracks[l.track].clips
        let i = l.index
        let prev = i > 0 && abs(clips[i - 1].end - c.start) < 0.002 ? clips[i - 1] : nil
        let next = i + 1 < clips.count && abs(clips[i + 1].start - c.end) < 0.002 ? clips[i + 1] : nil
        let atHead = t < c.start + c.duration / 2
        edit("\(type.title) geçişi") { p in
            if atHead, let a = prev {
                let d = min(self.defaultTransitionDuration, a.duration, c.duration)
                p.update(a.id) { $0.transitionOut = nil }
                p.update(c.id) { $0.transitionIn = TransitionSpec(type, d) }
            } else if !atHead, let b = next {
                let d = min(self.defaultTransitionDuration, b.duration, c.duration)
                p.update(c.id) { $0.transitionOut = nil }
                p.update(b.id) { $0.transitionIn = TransitionSpec(type, d) }
            } else {
                let d = min(self.defaultTransitionDuration, c.duration / 2)
                p.update(c.id) { if atHead { $0.transitionIn = TransitionSpec(type, d) } else { $0.transitionOut = TransitionSpec(type, d) } }
            }
        }
        let owner = (atHead || next == nil) ? c.id : next!.id
        selection = linked([owner]); focusClip = owner
    }

    func addDefaultTransition() {
        let targets = selection.compactMap { project.clip($0) }.filter(\.isVisual)
        guard !targets.isEmpty else { flash("Geçiş için klip seçin"); return }
        edit("Çapraz çözülme") { p in
            for c in targets {
                p.update(c.id) { cl in
                    cl.transitionIn = TransitionSpec(.dissolve, min(self.defaultTransitionDuration, c.duration / 2))
                }
            }
        }
    }

    // MARK: - Kesme ve dalga düzenlemeleri

    /// C: Seçili klipler oynatma kafasındaysa yalnızca onları, değilse kilitsiz tüm izleri keser.
    func splitAtPlayhead(all: Bool = false) {
        let t = project.frameSnap(playhead)
        func spans(_ c: Clip) -> Bool { c.start < t - eps && c.end > t + eps }
        var ids = Set<UUID>()
        if !all { ids = unlocked(linked(selection)).filter { id in project.clip(id).map(spans) ?? false } }
        if ids.isEmpty {
            let tracks: [Track] = (project.videoTracks + project.audioTracks).filter { !$0.locked }
            for tr in tracks { for c in tr.clips where spans(c) { ids.insert(c.id) } }
        }
        guard !ids.isEmpty else { flash("Oynatma kafasında kesilecek klip yok"); return }
        var n = 0
        edit("Kes") { p in n = p.split(ids: Array(ids), at: t) }
        flash("\(n) klip kesildi")
    }

    func split(clip id: UUID, at t0: Double) {
        let t = project.frameSnap(t0)
        let ids = unlocked(linked([id]))
        guard !ids.isEmpty else { flash("Bu iz kilitli — kesilemez"); return }
        edit("Jilet") { p in _ = p.split(ids: Array(ids), at: t) }
    }

    /// Q / W: oynatma kafası ile önceki/sonraki kesme arasını tüm kilitsiz izlerden siler ve boşluğu kapatır.
    func rippleTrim(previous: Bool) {
        let t = project.frameSnap(playhead)
        let unlockedClips = (project.videoTracks + project.audioTracks).filter { !$0.locked }.flatMap(\.clips)
        var pts = Set<Double>([0])
        for c in unlockedClips { pts.insert(c.start); pts.insert(c.end) }
        if previous {
            guard let a = pts.filter({ $0 < t - eps }).max() else { return }
            edit("Dalga kırpma (önceki)") { $0.rippleRemove(a, t) }
            seek(a)
            flash(String(format: "Önceki kesmeden buraya kadar %.1f sn silindi, boşluk kapatıldı", t - a))
        } else {
            guard let b = pts.filter({ $0 > t + eps }).min() else { return }
            edit("Dalga kırpma (sonraki)") { $0.rippleRemove(t, b) }
            seek(t)
            flash(String(format: "Buradan sonraki kesmeye kadar %.1f sn silindi, boşluk kapatıldı", b - t))
        }
    }

    /// Kilitli izlerdeki klipleri ayıklar (kilit, silme/taşıma/kırpmadan korur).
    func unlocked(_ ids: Set<UUID>) -> Set<UUID> {
        ids.filter { id in project.location(of: id).map { !project.tracks($0.kind)[$0.track].locked } ?? false }
    }

    func deleteSelection(ripple: Bool) {
        let ids = unlocked(linked(selection))
        guard !ids.isEmpty else { return }
        edit(ripple ? "Sil ve boşluğu kapat" : "Sil") { p in if ripple { p.rippleDelete(ids: ids) } else { p.remove(ids: ids) } }
        selection = []
    }

    func nudge(_ frames: Int) {
        let ids = linked(selection)
        guard !ids.isEmpty else { return }
        let dt = Double(frames) * frame
        if let minStart = ids.compactMap({ project.clip($0)?.start }).min(), minStart + dt < -eps { return }
        moveClips(ids, dt: dt, dvVideo: 0, dvAudio: 0, duplicate: false, name: "Kaydır")
    }

    /// Klipleri taşır (gerekirse çoğaltır) ve vardıkları yerin üzerine yazar.
    func moveClips(_ ids: Set<UUID>, dt: Double, dvVideo: Int, dvAudio: Int, duplicate: Bool, name: String = "Taşı") {
        let ids = duplicate ? ids : unlocked(ids)
        let moving: [(TrackKind, Int, Clip)] = ids.compactMap { id in
            guard let l = project.location(of: id), let c = project.clip(id) else { return nil }
            return (l.kind, l.track, c)
        }
        guard !moving.isEmpty else { return }
        var newIDs: Set<UUID> = []
        var linkMap: [UUID: UUID] = [:]
        edit(duplicate ? "Çoğalt" : name) { p in
            if !duplicate { p.remove(ids: ids) }
            var placed: [(TrackKind, Int, Clip)] = []
            for (k, ti, c0) in moving {
                var c = duplicate ? c0.copyWithNewID() : c0
                if duplicate, let lk = c0.linkID { let nl = linkMap[lk] ?? UUID(); linkMap[lk] = nl; c.linkID = nl }
                c.start = max(0, p.frameSnap(c.start + dt))
                let nt = max(0, ti + (k == .video ? dvVideo : dvAudio))
                p.ensureTrack(k, nt)
                placed.append((k, nt, c))
                newIDs.insert(c.id)
            }
            for (k, ti, c) in placed where !p.tracks(k)[ti].locked { p.clearRange(k, ti, c.start, c.end, except: newIDs) }
            for (k, ti, c) in placed { p.withTracks(k) { $0[ti].clips.append(c); $0[ti].sortClips() } }
        }
        selection = newIDs
    }

    /// Kenardan kırpma. `head` = baştan; `ripple` = arkadaki klipleri de kaydır.
    func trim(_ ids: Set<UUID>, head: Bool, dt: Double, ripple: Bool) {
        let ids = unlocked(ids)
        guard abs(dt) > eps, !ids.isEmpty else { return }
        edit(ripple ? "Dalga kırpma" : "Kırp") { p in
            for id in ids {
                guard let l = p.location(of: id), let c0 = p.clip(id) else { continue }
                var c = c0
                if head {
                    c.trimHead(to: c0.start + dt)
                    if ripple { c.start = c0.start }
                } else {
                    c.trimTail(to: c0.end + dt)
                }
                let cc = c
                p.withTracks(l.kind) { $0[l.track].clips[l.index] = cc }
                if ripple {
                    let delta = head ? -dt : dt
                    let pivot = c0.end
                    p.withTracks(l.kind) { ts in for i in ts[l.track].clips.indices where ts[l.track].clips[i].id != id && ts[l.track].clips[i].start >= pivot - 1e-4 { ts[l.track].clips[i].start += delta } }
                } else {
                    if head, dt < 0 { p.clearRange(l.kind, l.track, cc.start, c0.start, except: [id]) }
                    if !head, dt > 0 { p.clearRange(l.kind, l.track, c0.end, cc.end, except: [id]) }
                }
            }
        }
    }

    func toggleLink() {
        let ids = selection
        guard !ids.isEmpty else { return }
        let anyLinked = ids.contains { project.clip($0)?.linkID != nil }
        edit(anyLinked ? "Bağlantıyı kopar" : "Bağla") { p in
            let nl = UUID()
            for id in ids { p.update(id) { $0.linkID = anyLinked ? nil : nl } }
        }
        flash(anyLinked ? "Görüntü ve ses ayrıldı" : "Klipler bağlandı")
    }

    // MARK: - Pano

    func copySelection(cut: Bool = false) {
        let ids = linked(selection)
        clipboard = ids.compactMap { id in
            guard let l = project.location(of: id), let c = project.clip(id) else { return nil }
            return (l.kind, l.track, c)
        }
        if cut { deleteSelection(ripple: false) }
        flash("\(clipboard.count) klip \(cut ? "kesildi" : "kopyalandı")")
    }

    func paste() {
        guard let t0 = clipboard.map({ $0.2.start }).min() else { return }
        var linkMap: [UUID: UUID] = [:]
        let t = project.frameSnap(playhead)
        let items: [(TrackKind, Int, Clip)] = clipboard.map { (k, ti, c0) in
            var c = c0.copyWithNewID()
            if let lk = c0.linkID { let nl = linkMap[lk] ?? UUID(); linkMap[lk] = nl; c.linkID = nl }
            c.start = t + (c0.start - t0)
            return (k, ti, c)
        }
        edit("Yapıştır") { $0.place(items, insert: false) }
        selection = Set(items.map { $0.2.id })
        if let e = items.map({ $0.2.end }).max() { seek(e) }
    }

    func duplicateSelection() {
        let ids = linked(selection)
        guard let s = ids.compactMap({ project.clip($0)?.start }).min(), let e = ids.compactMap({ project.clip($0)?.end }).max() else { return }
        moveClips(ids, dt: e - s, dvVideo: 0, dvAudio: 0, duplicate: true)
    }

    // MARK: - İşaretçiler ve aralık

    func addMarker() {
        let t = project.frameSnap(playhead)
        edit("İşaretçi") { p in
            if let i = p.markers.firstIndex(where: { abs($0.t - t) < 0.5 / p.fps }) { p.markers.remove(at: i) }
            else { p.markers.append(Marker(t: t, name: "İşaretçi \(p.markers.count + 1)")); p.markers.sort { $0.t < $1.t } }
        }
    }

    func gotoMarker(next: Bool) {
        let t = playhead
        if next { if let m = project.markers.map(\.t).filter({ $0 > t + frame / 2 }).min() { seek(m) } }
        else { if let m = project.markers.map(\.t).filter({ $0 < t - frame / 2 }).max() { seek(m) } }
    }

    func markIn() {
        let t = project.frameSnap(playhead)
        edit("Giriş noktası") { p in p.inPoint = t; if let o = p.outPoint, o <= t { p.outPoint = nil } }
    }
    func markOut() {
        let t = project.frameSnap(playhead)
        edit("Çıkış noktası") { p in p.outPoint = t; if let i = p.inPoint, i >= t { p.inPoint = nil } }
    }

    // MARK: - İzler

    func addTrack(_ k: TrackKind) {
        edit(k == .video ? "Video izi ekle" : "Ses izi ekle") { p in p.ensureTrack(k, p.trackCount(k)) }
    }
    func removeTrack(_ k: TrackKind, _ i: Int) {
        guard project.trackCount(k) > 1 else { flash("Son iz silinemez"); return }
        edit("İzi sil") { p in
            p.withTracks(k) { ts in
                ts.remove(at: i)
                for j in ts.indices { ts[j].name = (k == .video ? "V" : "A") + "\(j + 1)" }
            }
        }
    }
    func updateTrack(_ k: TrackKind, _ i: Int, _ name: String, _ body: @escaping (inout Track) -> Void) {
        edit(name) { p in p.withTracks(k) { body(&$0[i]) } }
    }

    // MARK: - Komut yönlendirme (kısayollar ve menüler)

    @discardableResult
    func perform(_ a: Act) -> Bool {
        switch a {
        case .playPause: preview.togglePlay()
        case .playForward: preview.shuttleForward()
        case .playReverse: preview.shuttleReverse()
        case .pause: preview.pause()
        case .stepBack: step(-1)
        case .stepForward: step(1)
        case .stepBack10: step(-10)
        case .stepForward10: step(10)
        case .goStart: seek(0)
        case .goEnd: seek(project.duration)
        case .prevEdit: gotoEdit(next: false)
        case .nextEdit: gotoEdit(next: true)
        case .markIn: markIn()
        case .markOut: markOut()
        case .clearInOut: edit("Giriş/çıkışı temizle") { $0.inPoint = nil; $0.outPoint = nil }
        case .goIn: if let i = project.inPoint { seek(i) }
        case .goOut: if let o = project.outPoint { seek(o) }
        case .toggleLoop: transport.loop.toggle(); flash(transport.loop ? "Döngü açık" : "Döngü kapalı")
        case .split: splitAtPlayhead()
        case .splitAll: splitAtPlayhead(all: true)
        case .rippleTrimPrev: rippleTrim(previous: true)
        case .rippleTrimNext: rippleTrim(previous: false)
        case .deleteClip: deleteSelection(ripple: false)
        case .rippleDelete: deleteSelection(ripple: true)
        case .selectTool: tool = .select
        case .razorTool: tool = tool == .razor ? .select : .razor
        case .toggleSnap: snapping.toggle(); flash(snapping ? "Mıknatıs açık" : "Mıknatıs kapalı")
        case .toggleLinked: linkedSelection.toggle(); flash(linkedSelection ? "Bağlantılı seçim açık" : "Bağlantılı seçim kapalı")
        case .linkUnlink: toggleLink()
        case .duplicate: duplicateSelection()
        case .copy: copySelection()
        case .cut: copySelection(cut: true)
        case .paste: paste()
        case .selectAll: selection = Set(project.allClips.map(\.id))
        case .deselect: selection = []
        case .insertEdit: editFromBin(insert: true)
        case .overwriteEdit: editFromBin(insert: false)
        case .nudgeLeft: nudge(-1)
        case .nudgeRight: nudge(1)
        case .addTransition: addDefaultTransition()
        case .addText: addText()
        case .addColor: addColor()
        case .addAdjustment: addAdjustment()
        case .addMarker: addMarker()
        case .nextMarker: gotoMarker(next: true)
        case .prevMarker: gotoMarker(next: false)
        case .zoomIn, .zoomOut, .zoomFit: timelineZoom?(a)
        case .undo: if !textUndo(redo: false) { undo() }
        case .redo: if !textUndo(redo: true) { redo() }
        case .newProject: newProject()
        case .openProject: openProjectPanel()
        case .saveProject: save()
        case .saveProjectAs: save(as: true)
        case .importMedia: importMedia()
        case .exportMedia: exportPresetRange = false; showExport = true
        case .renderInOut:
            guard project.inPoint != nil || project.outPoint != nil else { flash("Önce I ve O ile giriş–çıkış aralığı seçin"); return true }
            exportPresetRange = true; showExport = true
        case .detachPreview: togglePreviewDetached()
        case .fullscreenPreview: fullscreenPreview()
        case .maximizePanel: previewMaximized.toggle()
        case .sequenceSettings: showSequenceSettings = true
        case .shortcuts: openSettings?()
        case .removeSilence: openSilenceRemoval()
        }
        return true
    }

    /// Bir metin alanı düzenleniyorsa ⌘Z / ⇧⌘Z proje yerine o alanın kendi geri almasına gider.
    private func textUndo(redo: Bool) -> Bool {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable, let um = tv.undoManager else { return false }
        if redo { if um.canRedo { um.redo() } } else if um.canUndo { um.undo() }
        return true
    }

    func togglePreviewDetached() {
        if previewDetached { dismissWindow?("preview"); previewDetached = false }
        else { openWindow?("preview"); previewDetached = true }
    }

    func fullscreenPreview() {
        if !previewDetached { openWindow?("preview"); previewDetached = true }
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "preview" || $0.title == "Önizleme" }) {
                w.makeKeyAndOrderFront(nil)
                if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
            }
        }
    }

    // MARK: - Proje dosyası

    static let projectType = UTType(exportedAs: "app.editai.project", conformingTo: .json)

    func newProject() {
        guard confirmDiscard() else { return }
        undoStack.removeAll(); redoStack.removeAll()
        project = Project(); media = []; selection = []; projectURL = nil; dirty = false
        seek(0)
    }

    func confirmDiscard() -> Bool {
        guard dirty, !project.allClips.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "Değişiklikler kaydedilsin mi?"
        a.informativeText = "“\(project.name)” projesinde kaydedilmemiş değişiklikler var."
        a.addButton(withTitle: "Kaydet"); a.addButton(withTitle: "Kaydetme"); a.addButton(withTitle: "Vazgeç")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    @discardableResult
    func save(as saveAs: Bool = false) -> Bool {
        var url = projectURL
        if url == nil || saveAs {
            let p = NSSavePanel()
            p.allowedContentTypes = [Self.projectType]
            p.nameFieldStringValue = project.name + ".editai"
            guard p.runModal() == .OK, let u = p.url else { return false }
            url = u
            project.name = u.deletingPathExtension().lastPathComponent
        }
        guard let url else { return false }
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(ProjectFile(project: project, media: media)).write(to: url, options: .atomic)
            projectURL = url; dirty = false
            UserDefaults.standard.set(url.path, forKey: "editai.lastProject")
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            flash("Kaydedildi: \(url.lastPathComponent)")
            return true
        } catch {
            NSAlert(error: error).runModal(); return false
        }
    }

    func openProjectPanel() {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [Self.projectType, .json]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    func open(_ url: URL) {
        do {
            let f = try JSONDecoder().decode(ProjectFile.self, from: Data(contentsOf: url))
            undoStack.removeAll(); redoStack.removeAll()
            var pr = f.project
            let slivers = pr.removeSlivers(includeLocked: true)
            project = pr; media = f.media; selection = []; projectURL = url; dirty = slivers > 0
            UserDefaults.standard.set(url.path, forKey: "editai.lastProject")
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            let missing = media.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
            flash(missing.isEmpty ? "Açıldı: \(url.lastPathComponent)" : "\(missing.count) medya dosyası bulunamadı")
            seek(0)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Otomatik kayıt: kayıtlı projeyse yerine, değilse kurtarma dosyasına yazar.
    func autosave() {
        guard dirty, !project.allClips.isEmpty else { return }
        let enc = JSONEncoder()
        guard let data = try? enc.encode(ProjectFile(project: project, media: media)) else { return }
        if let u = projectURL { try? data.write(to: u, options: .atomic); dirty = false; return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("Kurtarma.editai"), options: .atomic)
    }

    static var recoveryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Editai/Kurtarma.editai")
    }

    // MARK: - Dışa aktarma

    func startExport(_ settings: ExportSettings, to url: URL, title: String) {
        let job = ExportJob(url: url, settings: settings, title: title)
        exportJobs.insert(job, at: 0)
        let p = project
        Task {
            do {
                let r = try await job.engine.export(project: p, settings: settings, to: url) { pr in
                    Task { @MainActor in if job.state == .running { job.progress = pr } }
                }
                job.result = r; job.progress = 1; job.state = .done
                NSSound(named: "Glass")?.play()
                NSApp.requestUserAttention(.informationalRequest)
                flash(String(format: "Render bitti: %@ (%.1f× gerçek zaman)", url.lastPathComponent, r.realtimeFactor))
            } catch {
                if case EditaiError.cancelled = error { job.state = .cancelled } else { job.state = .failed; job.error = error.localizedDescription }
            }
        }
    }
}

/// Hazır yazı stilleri (Efektler panelindeki yazı şablonları).
struct TextPreset: Identifiable {
    let id: String
    let name: String
    let sample: String
    let font: String
    let size: Double
    let y: Double
    var box = false
    var stroke = 0.0
    var animIn: TextAnim = .fade
    var color = RGBA.white
    var tracking = 0.0

    func apply(_ s: inout TextStyle) {
        s.font = font; s.size = size; s.box = box; s.strokeWidth = stroke; s.animIn = animIn; s.color = color; s.tracking = tracking
        if box { s.shadow = false }
    }

    static let all: [TextPreset] = [
        TextPreset(id: "title", name: "Büyük başlık", sample: "BAŞLIK", font: "Montserrat-ExtraBold", size: 0.12, y: 0.5, animIn: .pop),
        TextPreset(id: "subtitle", name: "Alt yazı", sample: "Alt yazı metni", font: "Inter-SemiBold", size: 0.055, y: 0.86, box: true, animIn: .fade),
        TextPreset(id: "lower", name: "Alt üçte bir", sample: "Ad Soyad\nUnvan", font: "Poppins-SemiBold", size: 0.05, y: 0.8, box: true, animIn: .slideLeft),
        TextPreset(id: "cinema", name: "Sinematik", sample: "B İ R  H İ K Â Y E", font: "Cinzel-Regular", size: 0.07, y: 0.5, animIn: .blur, tracking: 30),
        TextPreset(id: "bebas", name: "Kalın manşet", sample: "MANŞET", font: "BebasNeue-Regular", size: 0.16, y: 0.5, animIn: .zoom),
        TextPreset(id: "vlog", name: "Vlog etiketi", sample: "bugün neler yaptık?", font: "Caveat-Bold", size: 0.09, y: 0.25, animIn: .pop),
        TextPreset(id: "social", name: "Sosyal medya (çizgili)", sample: "BUNU BİLİYOR MUYDUN?", font: "Anton-Regular", size: 0.08, y: 0.3, stroke: 0.12, animIn: .pop),
        TextPreset(id: "typewriter", name: "Daktilo", sample: "Bir zamanlar...", font: "SpaceGrotesk-Medium", size: 0.06, y: 0.5, animIn: .typewriter),
        TextPreset(id: "neon", name: "Retro", sample: "RETRO", font: "Orbitron-Bold", size: 0.1, y: 0.5, animIn: .fade, color: RGBA(1, 0.35, 0.8)),
        TextPreset(id: "script", name: "El yazısı", sample: "Teşekkürler", font: "GreatVibes-Regular", size: 0.12, y: 0.5, animIn: .fade),
    ]
}
