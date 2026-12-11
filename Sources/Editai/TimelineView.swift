import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

struct TimelineView: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared

    var body: some View {
        VStack(spacing: 0) {
            TimelineToolbar()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TimecodeCorner().frame(height: tl.rulerH)
                    TrackHeaders()
                }
                .frame(width: tl.headerW)
                .background(Theme.panelHeader)
                Rectangle().fill(Color.black.opacity(0.6)).frame(width: 1)
                GeometryReader { g in
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            RulerView().frame(height: tl.rulerH)
                            LanesView()
                        }
                        PlayheadOverlay(height: g.size.height)
                    }
                    .onAppear { tl.viewW = g.size.width; tl.viewH = g.size.height - tl.rulerH }
                    .onChange(of: g.size) { _, s in tl.viewW = s.width; tl.viewH = s.height - tl.rulerH; tl.clampScroll(model.project) }
                }
                .clipped()
            }
            ScrollIndicator()
        }
        .background(Theme.bg)
        .onContinuousHover { phase in
            switch phase { case .active: tl.hovering = true; case .ended: tl.hovering = false }
        }
        .onAppear {
            tl.installMonitor()
            model.timelineZoom = { a in
                let p = EditorModel.shared.project
                let ph = tl.x(of: EditorModel.shared.playhead)
                let anchor: CGFloat? = (ph >= 0 && ph <= tl.viewW) ? ph : nil
                switch a {
                case .zoomIn: tl.zoom(by: 1.5, anchor: anchor, p)
                case .zoomOut: tl.zoom(by: 1 / 1.5, anchor: anchor, p)
                default: tl.zoomFit(p)
                }
            }
        }
    }
}

// MARK: - Araç çubuğu

struct TimelineToolbar: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    @State private var keys = ShortcutStore.shared

    var body: some View {
        HStack(spacing: 4) {
            toolButton("cursorarrow", .select, "Seçim aracı", .selectTool)
            toolButton("scissors", .razor, "Jilet aracı", .razorTool)
            Divider().frame(height: 16).padding(.horizontal, 4)
            iconButton("scissors.badge.ellipsis", "Oynatma kafasında kes", .split) { model.perform(.split) }
            iconButton("arrow.left.to.line.compact", "Önceki kesmeye kadar sil ve kapat", .rippleTrimPrev) { model.perform(.rippleTrimPrev) }
            iconButton("arrow.right.to.line.compact", "Sonraki kesmeye kadar sil ve kapat", .rippleTrimNext) { model.perform(.rippleTrimNext) }
            iconButton("trash", "Sil ve boşluğu kapat", .rippleDelete) { model.perform(.rippleDelete) }
            Divider().frame(height: 16).padding(.horizontal, 4)
            toggle("magnet", model.snapping, "Mıknatıs", .toggleSnap) { model.snapping.toggle() }
            toggle("link", model.linkedSelection, "Bağlantılı seçim", .toggleLinked) { model.linkedSelection.toggle() }
            iconButton("bookmark", "İşaretçi ekle", .addMarker) { model.addMarker() }
            Divider().frame(height: 16).padding(.horizontal, 4)
            iconButton("textformat", "Yazı ekle", .addText) { model.addText() }
            Menu {
                Button("Video izi ekle") { model.addTrack(.video) }
                Button("Ses izi ekle") { model.addTrack(.audio) }
                Divider()
                Button("İz yüksekliği: küçük") { tl.videoH = 40; tl.audioH = 34 }
                Button("İz yüksekliği: orta") { tl.videoH = 60; tl.audioH = 48 }
                Button("İz yüksekliği: büyük") { tl.videoH = 92; tl.audioH = 72 }
            } label: { Image(systemName: "rectangle.stack.badge.plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28).help("İzler")
            Spacer()
            inOutInfo
            Divider().frame(height: 16).padding(.horizontal, 4)
            Button { tl.zoom(by: 1 / 1.5, anchor: nil, model.project) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.borderless)
            Slider(value: Binding(get: { log(tl.pps) }, set: { tl.zoom(by: exp($0) / tl.pps, anchor: tl.x(of: model.playhead).clamped(0, tl.viewW), model.project) }),
                   in: log(0.3)...log(model.project.fps * 80))
                .frame(width: 120).controlSize(.mini)
            Button { tl.zoom(by: 1.5, anchor: nil, model.project) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.borderless)
            Button { tl.zoomFit(model.project) } label: { Image(systemName: "arrow.left.and.right.square") }.buttonStyle(.borderless).help("Sığdır (\\)")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Theme.panelHeader)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
    }

    func hint(_ s: String, _ a: Act) -> String { keys.binding(a).map { "\(s) (\($0.display))" } ?? s }

    func toolButton(_ icon: String, _ t: EditTool, _ help: String, _ a: Act) -> some View {
        Button { model.tool = t } label: {
            Image(systemName: icon).frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 4).fill(model.tool == t ? Theme.accent.opacity(0.45) : .clear))
        }.buttonStyle(.plain).help(hint(help, a))
    }
    func iconButton(_ icon: String, _ help: String, _ a: Act, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 24, height: 22) }.buttonStyle(.plain).help(hint(help, a))
    }
    func toggle(_ icon: String, _ on: Bool, _ help: String, _ a: Act, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 24, height: 22).foregroundStyle(on ? Theme.accent : Theme.text2)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.accent.opacity(0.15) : .clear))
        }.buttonStyle(.plain).help(hint(help, a))
    }

    @ViewBuilder var inOutInfo: some View {
        let p = model.project
        if p.inPoint != nil || p.outPoint != nil {
            let a = p.inPoint ?? 0, b = p.outPoint ?? p.duration
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.and.right").foregroundStyle(Theme.accent)
                Text("\(TC.format(a, fps: p.fps)) – \(TC.format(b, fps: p.fps))  (\(TC.short(b - a)))").monospacedDigit()
                Button("Aralığı render al") { model.perform(.renderInOut) }.controlSize(.small)
                Button { model.perform(.clearInOut) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).help("Aralığı temizle (⌥X)")
            }
            .font(.system(size: 11))
        }
    }
}

extension Comparable {
    func clamped(_ a: Self, _ b: Self) -> Self { min(max(self, a), b) }
}

// MARK: - Zaman kodu köşesi

struct TimecodeCorner: View {
    @State private var model = EditorModel.shared
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focus: Bool
    var body: some View {
        ZStack {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .focused($focus)
                    .onSubmit {
                        if let t = TC.parse(text, fps: model.fps) { model.seek(t) }
                        editing = false
                    }
                    .onExitCommand { editing = false }
                    .onChange(of: focus) { _, f in if !f { editing = false } }
            } else {
                Text(TC.format(model.transport.time, fps: model.fps))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.accent)
                    .onTapGesture { text = TC.format(model.playhead, fps: model.fps); editing = true; DispatchQueue.main.async { focus = true } }
                    .help("Zaman koduna gitmek için tıklayın")
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
    }
}

// MARK: - İz başlıkları

struct TrackHeaders: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    var body: some View {
        let rows = tl.rows(model.project)
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(rows) { r in
                TrackHeader(row: r)
                    .frame(width: tl.headerW, height: r.h)
                    .offset(y: r.y - CGFloat(tl.scrollY))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }
}

struct TrackHeader: View {
    let row: TLRow
    @State private var model = EditorModel.shared

    var body: some View {
        let tracks = model.project.tracks(row.kind)
        if row.index < tracks.count {
            let t = tracks[row.index]
            HStack(spacing: 4) {
                Text(t.name).font(.system(size: 12, weight: .bold, design: .rounded))
                    .frame(width: 30, height: 22)
                    .background(RoundedRectangle(cornerRadius: 4).fill(row.kind == .video ? Theme.clipColor(.video).opacity(0.6) : Theme.clipColor(.audio).opacity(0.6)))
                Spacer(minLength: 2)
                if row.kind == .video {
                    btn(t.hidden ? "eye.slash" : "eye", !t.hidden, "Görünürlük") { $0.hidden.toggle() }
                } else {
                    btn("speaker.slash.fill", t.muted, "Sessiz (M)", tint: .orange) { $0.muted.toggle() }
                    btn("s.circle.fill", t.solo, "Solo", tint: .yellow) { $0.solo.toggle() }
                }
                btn(t.locked ? "lock.fill" : "lock.open", t.locked, "Kilit", tint: .red) { $0.locked.toggle() }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(row.index % 2 == 0 ? Theme.panelHeader : Theme.panelHeader.opacity(0.85))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1) }
            .contextMenu {
                Button(row.kind == .video ? "Video izi ekle" : "Ses izi ekle") { model.addTrack(row.kind) }
                Button("Bu izdeki boşlukları kapat") { model.edit("Boşlukları kapat") { $0.closeGaps(row.kind, row.index) } }
                Button("İzdeki tüm klipleri seç") { model.selection = Set(t.clips.map(\.id)) }
                Divider()
                Button("İzi sil", role: .destructive) { model.removeTrack(row.kind, row.index) }
            }
        }
    }

    func btn(_ icon: String, _ on: Bool, _ help: String, tint: Color = .white, _ body: @escaping (inout Track) -> Void) -> some View {
        Button { model.updateTrack(row.kind, row.index, help, body) } label: {
            Image(systemName: icon).font(.system(size: 11)).frame(width: 22, height: 20)
                .foregroundStyle(on ? tint : Theme.text2)
        }
        .buttonStyle(.plain).help(help)
    }
}

// MARK: - Cetvel

struct RulerView: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    @State private var wasPlaying = false

    func scrub(_ x: CGFloat) {
        var t = tl.time(atX: min(max(0, x), tl.viewW))
        if model.snapping, let s = tl.snap(t, points: model.project.snapPoints(except: []), playhead: -1000, enabled: true) { t = s }
        model.seek(model.project.frameSnap(t))
    }

    var body: some View {
        let p = model.project
        Canvas { ctx, size in
            let pps = tl.pps
            let steps: [Double] = [1 / p.fps, 2 / p.fps, 5 / p.fps, 10 / p.fps, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
            let major = steps.first { $0 * pps >= 90 } ?? 3600
            let minor = major / (major * pps >= 200 ? 10 : 5)
            let t0 = tl.scrollX / pps, t1 = t0 + Double(size.width) / pps
            // giriş-çıkış bandı
            if p.inPoint != nil || p.outPoint != nil {
                let a = tl.x(of: p.inPoint ?? 0), b = tl.x(of: p.outPoint ?? p.duration)
                ctx.fill(Path(CGRect(x: a, y: 0, width: max(1, b - a), height: size.height)), with: .color(Theme.accent.opacity(0.28)))
                ctx.fill(Path(CGRect(x: a, y: size.height - 4, width: max(1, b - a), height: 4)), with: .color(Theme.accent))
            }
            var t = (t0 / minor).rounded(.down) * minor
            var lines = Path()
            var majorLines = Path()
            while t <= t1 + minor {
                let x = CGFloat(t * pps - tl.scrollX)
                let isMajor = abs((t / major).rounded() * major - t) < minor * 0.01
                if isMajor {
                    majorLines.move(to: CGPoint(x: x, y: size.height * 0.35)); majorLines.addLine(to: CGPoint(x: x, y: size.height))
                    let full = TC.format(t, fps: p.fps); let label = major < 1 ? full : String(full.dropLast(3))
                    ctx.draw(Text(String(label)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.6)), at: CGPoint(x: x + 3, y: 2), anchor: .topLeading)
                } else {
                    lines.move(to: CGPoint(x: x, y: size.height * 0.7)); lines.addLine(to: CGPoint(x: x, y: size.height))
                }
                t += minor
            }
            ctx.stroke(lines, with: .color(.white.opacity(0.22)), lineWidth: 1)
            ctx.stroke(majorLines, with: .color(.white.opacity(0.45)), lineWidth: 1)
            // işaretçiler
            for m in p.markers {
                let x = tl.x(of: m.t)
                guard x > -10, x < size.width + 10 else { continue }
                var tri = Path()
                tri.move(to: CGPoint(x: x - 5, y: size.height - 12)); tri.addLine(to: CGPoint(x: x + 5, y: size.height - 12)); tri.addLine(to: CGPoint(x: x, y: size.height - 4)); tri.closeSubpath()
                ctx.fill(tri, with: .color(.yellow))
            }
        }
        .background(Theme.panelHeader)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if model.transport.playing { model.preview.pause() }
                let x = v.location.x
                scrub(x)
                // Kenara çekince alttaki zaman çizelgesi de kaysın.
                tl.autoScroll(x: x) { scrub(x) }
            }
            .onEnded { _ in tl.stopAutoScroll() })
        .contextMenu {
            Button("Giriş noktası koy") { model.markIn() }
            Button("Çıkış noktası koy") { model.markOut() }
            Button("İşaretçi ekle / kaldır") { model.addMarker() }
            Button("Giriş/çıkışı temizle") { model.perform(.clearInOut) }
        }
    }
}

// MARK: - Oynatma kafası

struct PlayheadOverlay: View {
    let height: CGFloat
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    var body: some View {
        let x = tl.x(of: model.transport.time)
        ZStack(alignment: .topLeading) {
            if x >= -8 && x <= tl.viewW + 8 {
                Rectangle().fill(Theme.playhead).frame(width: 1.5, height: height).offset(x: x - 0.75)
                PlayheadHandle().fill(Theme.playhead).frame(width: 13, height: 14).offset(x: x - 6.5, y: tl.rulerH - 14)
            }
            if let s = tl.snapTime {
                Rectangle().fill(Color.yellow.opacity(0.9)).frame(width: 1, height: height).offset(x: tl.x(of: s))
            }
        }
        .allowsHitTesting(false)
        .onChange(of: model.transport.time) { _, t in
            // Oynatırken oynatma kafasını görünür tut.
            guard model.transport.playing else { return }
            let px = tl.x(of: t)
            if px > tl.viewW - 30 || px < 0 { tl.scrollX = max(0, t * tl.pps - Double(tl.viewW) * 0.1) }
        }
    }
}

struct PlayheadHandle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY * 0.55)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY * 0.55))
        p.closeSubpath()
        return p
    }
}

struct ScrollIndicator: View {
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    var body: some View {
        GeometryReader { g in
            let cw = max(1, tl.contentWidth(model.project))
            let w = max(30, g.size.width * min(1, tl.viewW / cw))
            let x = (g.size.width - w) * CGFloat(tl.scrollX / max(1, Double(cw - tl.viewW * 0.5)))
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.panelHeader)
                Capsule().fill(Color.white.opacity(0.22)).frame(width: w, height: 6).offset(x: min(max(0, x), g.size.width - w))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = Double((v.location.x - w / 2) / max(1, g.size.width - w))
                tl.scrollX = f * Double(cw - tl.viewW * 0.5)
                tl.clampScroll(model.project)
            })
        }
        .frame(height: 10)
        .padding(.leading, tl.headerW + 1)
        .background(Theme.panelHeader)
    }
}
