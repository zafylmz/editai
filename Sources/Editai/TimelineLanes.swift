import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

struct LanesView: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    @State private var marqueeStart: CGPoint?

    var body: some View {
        let p = model.project
        let rows = tl.rows(p)
        ZStack(alignment: .topLeading) {
            // İz zeminleri + boş alanda seçim dörtgeni
            ForEach(rows) { r in
                Rectangle().fill(r.index % 2 == 0 ? Theme.lane : Theme.laneAlt)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1) }
                    .frame(height: r.h).frame(maxWidth: .infinity)
                    .offset(y: r.y - CGFloat(tl.scrollY))
            }
            .allowsHitTesting(false)
            Color.clear.contentShape(Rectangle()).gesture(backgroundGesture)

            inOutShade(p)
            markerLines(p)

            // Klipler (yalnızca görünenler)
            ForEach(rows) { r in
                let tr = p.tracks(r.kind)
                if r.index < tr.count {
                    let track = tr[r.index]
                    ForEach(track.clips.filter { visible($0) }) { c in
                        clipView(c, row: r, track: track)
                    }
                }
            }

            // Geçişler: kesmenin ortasında, kenarlarından sürüklenerek süre ayarlanır.
            ForEach(rows.filter { $0.kind == .video }) { r in
                if r.index < p.videoTracks.count {
                    let track = p.videoTracks[r.index]
                    ForEach(TransitionItem.items(track).filter { tl.x(of: $0.end) >= -20 && tl.x(of: $0.start) <= tl.viewW + 20 }) { it in
                        TransitionItemView(item: it, row: r, locked: track.locked)
                    }
                }
            }

            ghosts(p, rows: rows)

            // Finder'dan bırakılan dosyalar çözümlenirken yer tutucu
            ForEach(tl.pendingDrops) { d in
                if let r = rows.first(where: { $0.id == d.rowID }) ?? rows.first(where: { $0.kind == .video }) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Yükleniyor…").font(.system(size: 10, weight: .semibold))
                            Text(d.name).font(.system(size: 9)).lineLimit(1).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(width: 170, height: r.h - 3, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.accent.opacity(0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                    .offset(x: tl.x(of: d.t), y: r.y + 1 - CGFloat(tl.scrollY))
                    .allowsHitTesting(false)
                }
            }

            if let m = tl.marquee {
                Rectangle().fill(Theme.accent.opacity(0.12)).overlay(Rectangle().stroke(Theme.accent, lineWidth: 1))
                    .frame(width: m.width, height: m.height).offset(x: m.minX, y: m.minY).allowsHitTesting(false)
            }
            if let d = tl.dropHint {
                // Bırakma yeri: yalnızca ince bir ekleme çizgisi (sürükleme bitince kaybolur).
                Capsule().fill(Color.white).frame(width: 2, height: d.height).offset(x: d.minX - 1, y: d.minY).allowsHitTesting(false)
            }
            if model.tool == .razor, let m = tl.mouse {
                Rectangle().fill(Color.white.opacity(0.8)).frame(width: 1).frame(maxHeight: .infinity).offset(x: m.x).allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: "lanes")
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase { case .active(let pt): tl.mouse = pt; case .ended: tl.mouse = nil }
        }
        .onDrop(of: [.utf8PlainText, .plainText, .fileURL], delegate: LaneDropDelegate())
        .gesture(MagnifyGesture().onChanged { v in tl.zoom(by: v.magnification > 1 ? 1.03 : 0.97, anchor: tl.mouse?.x, model.project) })
    }

    func visible(_ c: Clip) -> Bool {
        let x0 = tl.x(of: c.start), x1 = tl.x(of: c.end)
        return x1 >= -20 && x0 <= tl.viewW + 20
    }

    @ViewBuilder func clipView(_ c: Clip, row r: TLRow, track: Track) -> some View {
        let x0 = tl.x(of: c.start), x1 = tl.x(of: c.end)
        let vx0 = max(x0, -40), vx1 = min(x1, tl.viewW + 40)
        let dragging = tl.drag.map { $0.ids.contains(c.id) && $0.moved && !$0.duplicate && $0.kind == .move } ?? false
        ClipView(clip: c, segStart: vx0 - x0, segWidth: max(1, vx1 - vx0), fullWidth: x1 - x0, height: r.h - 3,
                 selected: model.selection.contains(c.id), locked: track.locked, pps: tl.pps, fps: model.fps)
            .frame(width: max(1, vx1 - vx0), height: r.h - 3)
            .opacity(dragging ? 0.35 : (track.hidden || track.muted ? 0.5 : 1))
            .offset(x: vx0, y: r.y + 1 - CGFloat(tl.scrollY))
            .gesture(clipGesture(c, row: r, locked: track.locked))
            .contextMenu { ClipContextMenu(clip: c) }
    }

    // MARK: Klip sürükleme / kırpma

    func clipGesture(_ c: Clip, row: TLRow, locked: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("lanes"))
            .onChanged { v in
                guard !locked else { return }
                if model.tool == .razor { return }
                if tl.drag == nil { beginDrag(c, v) }
                tl.lastClipDrag = v
                updateDrag(v)
                if tl.drag?.moved == true {
                    tl.autoScroll(x: v.location.x) { if let lv = tl.lastClipDrag { updateDrag(lv) } }
                }
            }
            .onEnded { v in
                tl.stopAutoScroll(); tl.lastClipDrag = nil
                guard !locked else { return }
                if model.tool == .razor {
                    var t = tl.time(atX: v.location.x)
                    if model.snapping, let s = tl.snap(t, points: model.project.snapPoints(except: [c.id]), playhead: model.playhead, enabled: true) { t = s }
                    model.split(clip: c.id, at: t)
                    return
                }
                endDrag(c, v)
            }
    }

    private func beginDrag(_ c: Clip, _ v: DragGesture.Value) {
        let flags = NSEvent.modifierFlags
        let extend = flags.contains(.shift) || flags.contains(.command)
        model.select(c.id, extend: extend)
        let x0 = tl.x(of: c.start), w = tl.x(of: c.end) - x0
        let lx = v.startLocation.x - x0
        let edge: CGFloat = min(8, w / 4)
        var kind: TLDrag.Kind = .move
        if lx < edge { kind = .trimHead } else if lx > w - edge { kind = .trimTail }
        var ids = model.selection.contains(c.id) ? model.selection : model.linked([c.id])
        if kind != .move { ids = model.linked([c.id]).intersection(model.selection.union([c.id])) }
        tl.drag = TLDrag(kind: kind, ids: ids, anchor: c.id, scrollStart: tl.scrollX, duplicate: flags.contains(.option) && kind == .move, ripple: flags.contains(.command) && kind != .move)
    }

    private func updateDrag(_ v: DragGesture.Value) {
        guard var d = tl.drag else { return }
        let p = model.project
        if abs(v.translation.width) > 2 || abs(v.translation.height) > 4 { d.moved = true }
        guard d.moved else { tl.drag = d; return }
        var dt = (Double(v.translation.width) + (tl.scrollX - d.scrollStart)) / tl.pps
        let clips = d.ids.compactMap { p.clip($0) }
        let pts = p.snapPoints(except: d.ids)
        tl.snapTime = nil
        switch d.kind {
        case .move:
            let minStart = clips.map(\.start).min() ?? 0
            dt = max(dt, -minStart)
            if let a = p.clip(d.anchor) {
                let cands = [a.start + dt, a.end + dt]
                var bestAdj: Double?, bestT: Double?
                for ct in cands {
                    if let s = tl.snap(ct, points: pts, playhead: model.playhead, enabled: model.snapping) {
                        let adj = s - ct
                        if bestAdj == nil || abs(adj) < abs(bestAdj!) { bestAdj = adj; bestT = s }
                    }
                }
                if let adj = bestAdj { dt += adj; tl.snapTime = bestT }
            }
            dt = max(dt, -minStart)
            // İz değişimi
            if let anchorLoc = p.location(of: d.anchor), let r = tl.row(atY: v.location.y, p), r.kind == anchorLoc.kind {
                let dv = r.index - anchorLoc.track
                if anchorLoc.kind == .video { d.dvVideo = dv; d.dvAudio = 0 } else { d.dvAudio = dv; d.dvVideo = 0 }
                // Negatif iz dizinine gitmesin
                let minTrack = clips.compactMap { c -> Int? in
                    guard let l = p.location(of: c.id), l.kind == anchorLoc.kind else { return nil }
                    return l.track
                }.min() ?? 0
                if minTrack + dv < 0 { if anchorLoc.kind == .video { d.dvVideo = -minTrack } else { d.dvAudio = -minTrack } }
            }
        case .trimHead:
            let lo = -(clips.map(\.maxHeadExtend).min() ?? 0)
            let hi = (clips.map(\.duration).min() ?? 0) - 1 / p.fps
            if let a = p.clip(d.anchor), let s = tl.snap(a.start + dt, points: pts, playhead: model.playhead, enabled: model.snapping) { dt = s - a.start; tl.snapTime = s }
            dt = min(max(dt, lo), hi)
        case .trimTail:
            let hi = clips.map(\.maxTailExtend).min() ?? 0
            let lo = -((clips.map(\.duration).min() ?? 0) - 1 / p.fps)
            if let a = p.clip(d.anchor), let s = tl.snap(a.end + dt, points: pts, playhead: model.playhead, enabled: model.snapping) { dt = s - a.end; tl.snapTime = s }
            dt = min(max(dt, lo), hi)
        }
        d.dt = p.frameSnap(dt)
        tl.drag = d
    }

    private func endDrag(_ c: Clip, _ v: DragGesture.Value) {
        defer { tl.drag = nil; tl.snapTime = nil }
        guard let d = tl.drag else { return }
        if !d.moved {
            // Basit tıklama: çoklu seçimde yalnızca bu klibi seç.
            let flags = NSEvent.modifierFlags
            if !flags.contains(.shift) && !flags.contains(.command) { model.selection = model.linked([c.id]); model.focusClip = c.id }
            return
        }
        switch d.kind {
        case .move:
            if abs(d.dt) < 1e-9 && d.dvVideo == 0 && d.dvAudio == 0 && !d.duplicate { return }
            model.moveClips(d.ids, dt: d.dt, dvVideo: d.dvVideo, dvAudio: d.dvAudio, duplicate: d.duplicate)
        case .trimHead: model.trim(d.ids, head: true, dt: d.dt, ripple: d.ripple)
        case .trimTail: model.trim(d.ids, head: false, dt: d.dt, ripple: d.ripple)
        }
    }

    // Sürüklenen kliplerin hayaletleri
    @ViewBuilder func ghosts(_ p: Project, rows: [TLRow]) -> some View {
        if let d = tl.drag, d.moved {
            ForEach(Array(d.ids), id: \.self) { id in
                if let c = p.clip(id), let l = p.location(of: id) {
                    let ti = l.track + (l.kind == .video ? d.dvVideo : d.dvAudio)
                    let r = rows.first { $0.kind == l.kind && $0.index == ti } ?? rows.first { $0.kind == l.kind && $0.index == l.track }
                    if let r {
                        let (s, e): (Double, Double) = {
                            switch d.kind {
                            case .move: return (c.start + d.dt, c.end + d.dt)
                            case .trimHead: return (c.start + d.dt, d.ripple ? c.end : c.end)
                            case .trimTail: return (c.start, c.end + d.dt)
                            }
                        }()
                        let x0 = tl.x(of: s), x1 = tl.x(of: e)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Theme.clipColor(c.kind, label: c.label).opacity(0.55))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white, lineWidth: 1.5))
                            .overlay(alignment: .topLeading) {
                                Text(d.kind == .move ? "\(d.dt >= 0 ? "+" : "−")\(TC.format(abs(d.dt), fps: p.fps))" : TC.format(e - s, fps: p.fps))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).padding(3)
                                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3)).padding(3)
                            }
                            .frame(width: max(2, x1 - x0), height: r.h - 3)
                            .offset(x: x0, y: r.y + 1 - CGFloat(tl.scrollY))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    // MARK: Boş alan: seçim dörtgeni

    var backgroundGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("lanes"))
            .onChanged { v in
                if marqueeStart == nil {
                    marqueeStart = v.startLocation
                    if !NSEvent.modifierFlags.contains(.shift) { model.selection = [] }
                }
                let r = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                               width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y))
                tl.marquee = r.width > 3 || r.height > 3 ? r : nil
            }
            .onEnded { v in
                defer { marqueeStart = nil; tl.marquee = nil }
                guard let m = tl.marquee else {
                    // Boş alana tıklama: oynatma kafasını oraya taşı
                    if model.tool == .select { model.seek(model.project.frameSnap(tl.time(atX: v.location.x))) }
                    return
                }
                let p = model.project
                var ids = Set<UUID>()
                for r in tl.rows(p) {
                    let ry = r.y - CGFloat(tl.scrollY)
                    guard ry + r.h > m.minY, ry < m.maxY, r.index < p.tracks(r.kind).count else { continue }
                    for c in p.tracks(r.kind)[r.index].clips where tl.x(of: c.end) > m.minX && tl.x(of: c.start) < m.maxX { ids.insert(c.id) }
                }
                model.selection.formUnion(model.linked(ids))
            }
    }

    @ViewBuilder func inOutShade(_ p: Project) -> some View {
        if p.inPoint != nil || p.outPoint != nil {
            let a = tl.x(of: p.inPoint ?? 0), b = tl.x(of: p.outPoint ?? p.duration)
            Rectangle().fill(Theme.inOut).frame(width: max(1, b - a)).frame(maxHeight: .infinity).offset(x: a).allowsHitTesting(false)
        }
    }

    @ViewBuilder func markerLines(_ p: Project) -> some View {
        ForEach(p.markers) { m in
            Rectangle().fill(Color.yellow.opacity(0.35)).frame(width: 1).frame(maxHeight: .infinity).offset(x: tl.x(of: m.t)).allowsHitTesting(false)
        }
    }
}

// MARK: - Bırakma (medya, efekt, geçiş, yazı şablonu, Finder dosyaları)

struct LaneDropDelegate: DropDelegate {
    @MainActor var model: EditorModel { EditorModel.shared }
    @MainActor var tl: TimelineState { TimelineState.shared }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated {
            let p = model.project
            if let r = tl.row(atY: info.location.y, p) {
                let x = info.location.x
                tl.dropHint = CGRect(x: x, y: r.y + 1 - CGFloat(tl.scrollY), width: 2, height: r.h - 3)
                // Güncelleme gelmezse (bırakma/çıkış bildirimi kaçsa bile) ipucunu kaldır.
                tl.dropGen += 1
                let g = tl.dropGen
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if TimelineState.shared.dropGen == g { TimelineState.shared.dropHint = nil }
                }
            }
        }
        return DropProposal(operation: .copy)
    }
    func dropExited(info: DropInfo) { MainActor.assumeIsolated { tl.dropHint = nil } }
    func validateDrop(info: DropInfo) -> Bool { true }

    func performDrop(info: DropInfo) -> Bool {
        let loc = info.location
        let insert = NSEvent.modifierFlags.contains(.command)
        MainActor.assumeIsolated { tl.dropHint = nil; tl.dropGen += 1 }
        var offset: CGFloat = 0
        for prov in info.itemProviders(for: [.fileURL]) {
            let ploc = CGPoint(x: loc.x + offset, y: loc.y)
            offset += 4
            _ = prov.loadObject(ofClass: NSURL.self) { obj, _ in
                guard let u = obj as? URL else { return }
                Task { @MainActor in
                    let tl = TimelineState.shared
                    let pd = PendingDrop(name: u.lastPathComponent, t: tl.time(atX: ploc.x), rowID: tl.row(atY: ploc.y, EditorModel.shared.project)?.id)
                    tl.pendingDrops.append(pd)
                    let added = await EditorModel.shared.addMedia([u])
                    tl.pendingDrops.removeAll { $0.id == pd.id }
                    if let m = added.first { handleMedia(m, ploc, insert: insert) }
                }
            }
        }
        for prov in info.itemProviders(for: [.utf8PlainText, .plainText]) where !prov.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = prov.loadObject(ofClass: NSString.self) { obj, _ in
                guard let s = obj as? String else { return }
                Task { @MainActor in handlePayload(s, loc, insert: insert) }
            }
        }
        return true
    }

    @MainActor private func handleMedia(_ m: MediaInfo, _ loc: CGPoint, insert: Bool) {
        let p = model.project
        let t = p.frameSnap(tl.time(atX: loc.x))
        var vt: Int? = nil, at: Int? = nil
        if let r = tl.row(atY: loc.y, p) {
            if r.kind == .video { vt = r.index } else { at = r.index }
            if m.kind == .audio && r.kind == .video { vt = nil; at = nil }
            if m.kind != .audio && r.kind == .audio { at = r.index; vt = 0 }
        }
        model.place(m, at: t, vTrack: vt ?? 0, aTrack: at ?? 0, insert: insert)
    }

    @MainActor private func clipAt(_ loc: CGPoint) -> Clip? {
        let p = model.project
        guard let r = tl.row(atY: loc.y, p), r.index < p.tracks(r.kind).count else { return nil }
        let t = tl.time(atX: loc.x)
        return p.tracks(r.kind)[r.index].clips.first { $0.start <= t && $0.end >= t }
    }

    @MainActor private func handlePayload(_ s: String, _ loc: CGPoint, insert: Bool) {
        if s.hasPrefix("media:"), let id = UUID(uuidString: String(s.dropFirst(6))), let m = model.mediaInfo(id) {
            handleMedia(m, loc, insert: insert)
        } else if s.hasPrefix("effect:") || s.hasPrefix("lutfile:") {
            guard let (e, name) = model.effectInstance(payload: s) else { return }
            if let c = clipAt(loc), c.kind != .audio {
                model.applyEffectInstance(e, name: name, to: [c.id]); model.selection = model.linked([c.id]); model.focusClip = c.id
            } else if let r = tl.row(atY: loc.y, model.project), r.kind == .video {
                // Boş V izine bırakıldı: altındaki parçaların hepsini kaplayan bir ayar katmanı oluştur.
                model.addAdjustment(at: tl.time(atX: loc.x), track: r.index, effects: [e], name: name)
            } else { model.applyEffectInstance(e, name: name) }
        } else if s.hasPrefix("transition:"), let tt = TransitionType(rawValue: String(s.dropFirst(11))) {
            guard let c = clipAt(loc) else { model.flash("Geçişi iki klibin arasına ya da bir klibin başına/sonuna bırakın"); return }
            model.applyTransition(tt, near: tl.time(atX: loc.x), clip: c.id)
        } else if s.hasPrefix("text:") {
            let pid = String(s.dropFirst(5))
            model.seek(model.project.frameSnap(tl.time(atX: loc.x)))
            model.addText(TextPreset.all.first { $0.id == pid })
        } else if s.hasPrefix("gen:") {
            model.seek(model.project.frameSnap(tl.time(atX: loc.x)))
            switch s.dropFirst(4) {
            case "beep":
                let r = tl.row(atY: loc.y, model.project)
                model.addBeep(at: tl.time(atX: loc.x), audioTrack: r?.kind == .audio ? r?.index : nil)
            case "color": model.addColor()
            case "gradient": model.addGradient()
            default:
                let r = tl.row(atY: loc.y, model.project)
                model.addAdjustment(at: tl.time(atX: loc.x), track: r?.kind == .video ? r?.index : nil)
            }
        }
    }
}

// MARK: - Klip görünümü

struct ClipView: View {
    let clip: Clip
    /// Görünen parçanın klip başından uzaklığı (piksel).
    let segStart: CGFloat
    let segWidth: CGFloat
    let fullWidth: CGFloat
    let height: CGFloat
    let selected: Bool
    let locked: Bool
    let pps: Double
    let fps: Double

    var body: some View {
        let color = Theme.clipColor(clip.kind, label: clip.label)
        let leftEdge = segStart <= 0.5, rightEdge = segStart + segWidth >= fullWidth - 0.5
        let shape = UnevenRoundedRectangle(topLeadingRadius: leftEdge ? 4 : 0, bottomLeadingRadius: leftEdge ? 4 : 0,
                                           bottomTrailingRadius: rightEdge ? 4 : 0, topTrailingRadius: rightEdge ? 4 : 0)
        ZStack(alignment: .topLeading) {
            shape.fill(color.opacity(0.9))
            content.clipShape(shape)
            header
        }
        .overlay(shape.stroke(selected ? Color.white : Color.black.opacity(0.45), lineWidth: selected ? 2 : 1))
        .overlay { if locked { shape.fill(Color.black.opacity(0.25)) } }
        .overlay(alignment: .bottomLeading) { ClipLoadingBar(clip: clip, segWidth: segWidth) }
        .overlay(alignment: .leading) { if leftEdge && fullWidth > 24 { edgeHandle } }
        .overlay(alignment: .trailing) { if rightEdge && fullWidth > 24 { edgeHandle } }
    }

    var edgeHandle: some View {
        Rectangle().fill(Color.white.opacity(0.001)).frame(width: 7).cursor(.resizeLeftRight)
    }

    var header: some View {
        HStack(spacing: 4) {
            if !clip.effects.isEmpty {
                Text("fx").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 3).background(Color.purple.opacity(0.9), in: RoundedRectangle(cornerRadius: 2))
            }
            if clip.reversedFrom != nil { Image(systemName: "backward.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.yellow).help("Ters çevrilmiş") }
            if clip.speed != 1 { Text("\(Int((clip.speed * 100).rounded()))%").font(.system(size: 9, weight: .bold)).foregroundStyle(.yellow) }
            if clip.kind == .audio && clip.volumeDB.value != 0 && !clip.volumeDB.isAnimated {
                Text(String(format: "%+.1f dB", clip.volumeDB.value)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
            Text(clip.kind == .text ? (clip.text?.text.components(separatedBy: "\n").first ?? clip.name) : clip.name)
                .font(.system(size: 10, weight: .medium)).lineLimit(1)
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 1)
        }
        .padding(.horizontal, 5).padding(.top, 2)
        .offset(x: max(0, -segStart) )
        .frame(maxWidth: max(0, segWidth), alignment: .leading)
        .allowsHitTesting(false)
    }

    @ViewBuilder var content: some View {
        switch clip.kind {
        case .video, .image:
            if let u = clip.mediaURL { FilmStrip(clip: clip, url: u, segStart: segStart, segWidth: segWidth, height: height, pps: pps).padding(.top, 15) }
        case .audio:
            if let u = clip.mediaURL { Waveform(clip: clip, url: u, segStart: segStart, segWidth: segWidth, height: height, pps: pps) }
        case .color:
            LinearGradient(colors: [clip.color1.color, (clip.gradient ? clip.color2 : clip.color1).color], startPoint: .leading, endPoint: .trailing)
                .opacity(0.75).padding(.top, 15)
        case .text:
            HStack { Image(systemName: "textformat").font(.system(size: 14)).opacity(0.6); Spacer() }.padding(.leading, 6).padding(.top, 18)
        case .adjustment:
            HStack { Image(systemName: "slider.horizontal.3").font(.system(size: 13)).opacity(0.6); Spacer() }.padding(.leading, 6).padding(.top, 18)
        }
    }

    @ViewBuilder var transitions: some View {
        if let t = clip.transitionIn {
            let w = CGFloat(t.duration * pps)
            TransitionMark(title: t.type.title).frame(width: max(6, w), height: height).offset(x: -segStart)
        }
        if let t = clip.transitionOut {
            let w = CGFloat(t.duration * pps)
            TransitionMark(title: t.type.title, outgoing: true).frame(width: max(6, w), height: height).offset(x: fullWidth - w - segStart)
        }
    }
}

struct TransitionMark: View {
    let title: String
    var outgoing = false
    var body: some View {
        ZStack {
            LinearGradient(colors: outgoing ? [.clear, .white.opacity(0.35)] : [.white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
            Path { p in
                p.move(to: .zero); p.addLine(to: CGPoint(x: 1, y: 1))
            }
        }
        .overlay(alignment: outgoing ? .trailing : .leading) { Rectangle().fill(Color.white.opacity(0.7)).frame(width: 2) }
        .help(title)
        .allowsHitTesting(false)
    }
}

struct FilmStrip: View {
    let clip: Clip
    let url: URL
    let segStart: CGFloat, segWidth: CGFloat, height: CGFloat
    let pps: Double
    @State private var cache = ThumbCache.shared

    var body: some View {
        let strip = cache.strip(url, duration: clip.sourceDuration > 0 ? clip.sourceDuration : 1, isImage: clip.kind == .image)
        Canvas { ctx, size in
            guard let strip, let first = strip.images.first else { return }
            let th = size.height
            let tw = max(16, th * CGFloat(first.width) / CGFloat(max(1, first.height)))
            var x = (segStart / tw).rounded(.down) * tw
            while x < segStart + segWidth {
                let localT = Double(x + tw / 2) / pps
                let src = clip.inPoint + localT * clip.speed
                let idx = min(strip.images.count - 1, max(0, Int(src / strip.step)))
                ctx.draw(Image(decorative: strip.images[idx], scale: 1), in: CGRect(x: x - segStart, y: 0, width: tw, height: th))
                x += tw
            }
        }
        .opacity(0.85)
    }
}

struct Waveform: View {
    let clip: Clip
    let url: URL
    let segStart: CGFloat, segWidth: CGFloat, height: CGFloat
    let pps: Double
    @State private var cache = WaveCache.shared

    var body: some View {
        let wave = cache.wave(url)
        let gain = pow(10, clip.volumeDB.value / 20)
        Canvas { ctx, size in
            guard let wave, !wave.isEmpty else { return }
            let mid = size.height * 0.58
            let amp = size.height * 0.4
            var path = Path()
            let rate = Double(WaveCache.rate)
            var px: CGFloat = 0
            while px < size.width {
                let t0 = clip.inPoint + Double(segStart + px) / pps * clip.speed
                let t1 = clip.inPoint + Double(segStart + px + 2) / pps * clip.speed
                let i0 = max(0, Int(t0 * rate)), i1 = min(wave.count, max(i0 + 1, Int(t1 * rate)))
                var m: Float = 0
                if i0 < wave.count { for i in i0..<i1 { m = max(m, wave[i]) } }
                let h = CGFloat(min(1, Double(m) * gain)) * amp
                path.move(to: CGPoint(x: px, y: mid - h)); path.addLine(to: CGPoint(x: px, y: mid + h))
                px += 2
            }
            ctx.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: 1.2)
        }
    }
}

// MARK: - Klip bağlam menüsü

struct ClipContextMenu: View {
    let clip: Clip
    @State private var model = EditorModel.shared

    var body: some View {
        Button("Oynatma kafasında kes") { model.selection = model.linked([clip.id]); model.splitAtPlayhead() }
        Button("Sil") { ensureSelected(); model.deleteSelection(ripple: false) }
        Button("Sil ve boşluğu kapat") { ensureSelected(); model.deleteSelection(ripple: true) }
        Button("Çoğalt") { ensureSelected(); model.duplicateSelection() }
        Button(clip.linkID == nil ? "Bağla (seçili kliplerle)" : "Görüntü ve sesi ayır") { ensureSelected(); model.toggleLink() }
        if clip.hasSource {
            Button(clip.reversedFrom == nil ? "Ters çevir (geriye oynat)" : "Ters çevirmeyi kaldır") { model.reverseClip(clip.id) }
        }
        if clip.hasSource {
            Button("Otomatik altyazı oluştur…") { model.select(clip.id, extend: false); model.captionClip = clip.id }
        }
        if clip.kind == .audio || clip.linkID != nil {
            Button("Konuşulmayan kısımları kaldır…") { model.selection = model.linked([clip.id]); model.focusClip = clip.id; model.openSilenceRemoval() }
        }
        Divider()
        Menu("Hız") {
            ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4, 8], id: \.self) { s in
                Button("\(Int(s * 100))%") { setSpeed(s) }
            }
        }
        if clip.isVisual {
            Menu("Geçiş ekle (başa)") { ForEach(TransitionType.allCases, id: \.self) { t in Button(t.title) { model.applyTransition(t, to: clip.id, edge: 0) } } }
            Menu("Geçiş ekle (sona)") { ForEach(TransitionType.allCases, id: \.self) { t in Button(t.title) { model.applyTransition(t, to: clip.id, edge: 1) } } }
            if clip.transitionIn != nil || clip.transitionOut != nil {
                Button("Geçişleri kaldır") { model.edit("Geçişleri kaldır") { $0.update(clip.id) { $0.transitionIn = nil; $0.transitionOut = nil } } }
            }
            if clip.kind != .adjustment {
                Button("Üstüne ayar katmanı ekle") { ensureSelected(); model.addAdjustment() }
            }
            if !clip.effects.isEmpty {
                Button("Tüm efektleri kaldır") { model.edit("Efektleri kaldır") { $0.update(clip.id) { $0.effects = [] } } }
            }
        }
        Menu("Etiket rengi") {
            Button("Varsayılan") { setLabel(0) }
            ForEach(Theme.labelNames.indices, id: \.self) { i in Button(Theme.labelNames[i]) { setLabel(i + 1) } }
        }
        if let u = clip.mediaURL {
            Divider()
            Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }

    func ensureSelected() { if !model.selection.contains(clip.id) { model.selection = model.linked([clip.id]) } }

    func setSpeed(_ s: Double) {
        let ids = model.linked([clip.id])
        model.edit("Hız \(Int(s * 100))%") { p in
            for id in ids {
                guard let c = p.clip(id), let l = p.location(of: id) else { continue }
                var n = c
                n.speed = s
                // Kaynak sınırını aşmasın
                if n.sourceDuration > 0 { n.outPoint = min(n.outPoint, n.sourceDuration) }
                let nn = n
                p.withTracks(l.kind) { $0[l.track].clips[l.index] = nn }
                if nn.end > c.end { p.clearRange(l.kind, l.track, c.end, nn.end, except: [id]) }
            }
        }
    }

    func setLabel(_ i: Int) {
        let ids = model.selection.contains(clip.id) ? model.selection : [clip.id]
        model.edit("Etiket") { p in for id in ids { p.update(id) { $0.label = i } } }
    }
}

/// Klip üzerinde yükleme durumu: küçük resim / dalga formu hazırlanıyor ya da proxy oluşturuluyor.
struct ClipLoadingBar: View {
    let clip: Clip
    let segWidth: CGFloat
    @State private var thumbs = ThumbCache.shared
    @State private var waves = WaveCache.shared
    @State private var proxies = ProxyManager.shared

    var body: some View {
        let url = clip.mediaURL
        let loadingThumbs = (clip.kind == .video || clip.kind == .image) && url.map { thumbs.strips[$0] == nil } ?? false
        let loadingWave = clip.kind == .audio && url.map { waves.waves[$0] == nil } ?? false
        let proxy = proxies.progress(url)
        VStack(alignment: .leading, spacing: 2) {
            if loadingThumbs || loadingWave {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    if segWidth > 90 { Text(loadingWave ? "Dalga formu yükleniyor" : "Yükleniyor").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8)) }
                }
                .padding(.leading, 6)
            }
            if let p = proxy {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.black.opacity(0.5))
                    Rectangle().fill(Color.green.opacity(0.85)).frame(width: max(2, segWidth * CGFloat(p)))
                    if segWidth > 80 {
                        Text("Proxy %\(Int(p * 100))").font(.system(size: 8, weight: .bold)).foregroundStyle(.white).padding(.leading, 4)
                    }
                }
                .frame(height: 10)
            }
        }
        .padding(.bottom, 2)
        .allowsHitTesting(false)
    }
}
