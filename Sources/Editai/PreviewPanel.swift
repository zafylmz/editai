import SwiftUI
import AppKit
import AVFoundation
import EditaiCore

/// AVPlayerLayer taşıyan görünüm (aynı oynatıcı birden fazla pencerede gösterilebilir).
final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PlayerNSView { let v = PlayerNSView(); v.playerLayer.player = player; return v }
    func updateNSView(_ v: PlayerNSView, context: Context) { if v.playerLayer.player !== player { v.playerLayer.player = player } }
}

struct PreviewPanel: View {
    var detached = false
    var showHeader = true
    @State private var model = EditorModel.shared
    @State private var showSafe = false
    @State private var hoverControls = true

    var body: some View {
        VStack(spacing: 0) {
            if !detached && showHeader { header }
            ZStack {
                Color.black
                GeometryReader { g in
                    let fit = fitRect(g.size)
                    ZStack(alignment: .topLeading) {
                        PlayerSurface(player: model.preview.player)
                        if showSafe { SafeMargins().frame(width: fit.width, height: fit.height).offset(x: fit.minX, y: fit.minY).allowsHitTesting(false) }
                        PreviewTransformOverlay(fit: fit)
                    }
                }
                if model.project.allClips.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack").font(.system(size: 42, weight: .thin))
                        Text("Medya içe aktarın ve zaman çizelgesine sürükleyin").font(.system(size: 13))
                        Button("Medya içe aktar…") { model.importMedia() }
                    }
                    .foregroundStyle(Theme.text2)
                }
                if model.transport.building {
                    ProgressView().controlSize(.small).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                if let e = model.transport.lastError {
                    Text(e).font(.caption).padding(6).background(Color.red.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(8)
                }
            }
            if !detached || hoverControls { TransportBar(detached: detached, showSafe: $showSafe) }
        }
        .background(Color.black)
        .onContinuousHover { phase in
            guard detached else { return }
            switch phase { case .active: hoverControls = true; case .ended: hoverControls = false }
        }
    }

    func fitRect(_ s: CGSize) -> CGRect {
        let a = Double(model.project.width) / Double(max(1, model.project.height))
        var w = s.width, h = s.width / a
        if h > s.height { h = s.height; w = h * a }
        return CGRect(x: (s.width - w) / 2, y: (s.height - h) / 2, width: w, height: h)
    }

    var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.rectangle").foregroundStyle(Theme.text2)
            Text("Program").font(.system(size: 11, weight: .semibold))
            Text("\(model.project.width)×\(model.project.height)").font(.system(size: 10)).foregroundStyle(Theme.text2)
            Spacer()
            Button { model.previewMaximized.toggle() } label: { Image(systemName: model.previewMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderless).help("Önizlemeyi büyüt / küçült (`)")
            Button { model.togglePreviewDetached() } label: { Image(systemName: "rectangle.portrait.and.arrow.right") }
                .buttonStyle(.borderless).help("Ayrı pencereye al: başka monitöre sürükleyip tam ekran yapabilirsiniz (⇧⌘P)")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.panelHeader)
    }
}

struct SafeMargins: View {
    var body: some View {
        GeometryReader { g in
            ZStack {
                Rectangle().stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(width: g.size.width * 0.93, height: g.size.height * 0.93)
                Rectangle().stroke(Color.white.opacity(0.5), lineWidth: 1)
                    .frame(width: g.size.width * 0.9, height: g.size.height * 0.9)
                Path { p in
                    p.move(to: CGPoint(x: g.size.width / 2 - 10, y: g.size.height / 2)); p.addLine(to: CGPoint(x: g.size.width / 2 + 10, y: g.size.height / 2))
                    p.move(to: CGPoint(x: g.size.width / 2, y: g.size.height / 2 - 10)); p.addLine(to: CGPoint(x: g.size.width / 2, y: g.size.height / 2 + 10))
                }.stroke(Color.white.opacity(0.5))
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

struct TransportBar: View {
    let detached: Bool
    @Binding var showSafe: Bool
    @State private var model = EditorModel.shared

    var body: some View {
        let tr = model.transport
        VStack(spacing: 4) {
            MiniScrubber()
            HStack(spacing: 10) {
                Text(TC.format(tr.time, fps: model.fps)).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.accent)
                    .frame(minWidth: 96, alignment: .leading)
                Spacer(minLength: 4)
                Group {
                    b("arrow.right.to.line", "Giriş noktası (I)") { model.markIn() }.rotationEffect(.degrees(180))
                    b("backward.end.fill", "Önceki kesme (↑)") { model.gotoEdit(next: false) }
                    b("backward.frame.fill", "Bir kare geri (←)") { model.step(-1) }
                    Button { model.preview.togglePlay() } label: {
                        Image(systemName: tr.playing ? "pause.fill" : "play.fill").font(.system(size: 17)).frame(width: 34, height: 26)
                    }.buttonStyle(.plain).help("Oynat / Duraklat (Boşluk)")
                    b("forward.frame.fill", "Bir kare ileri (→)") { model.step(1) }
                    b("forward.end.fill", "Sonraki kesme (↓)") { model.gotoEdit(next: true) }
                    b("arrow.right.to.line", "Çıkış noktası (O)") { model.markOut() }
                }
                Spacer(minLength: 4)
                Button { tr.loop.toggle() } label: { Image(systemName: "repeat").foregroundStyle(tr.loop ? Theme.accent : Theme.text2) }
                    .buttonStyle(.borderless).help("Döngü (giriş–çıkış varsa o aralıkta)")
                Button { showSafe.toggle() } label: { Image(systemName: "viewfinder").foregroundStyle(showSafe ? Theme.accent : Theme.text2) }
                    .buttonStyle(.borderless).help("Güvenli alan kılavuzları")
                Menu {
                    Picker("Önizleme kalitesi", selection: Binding(get: { model.previewQuality }, set: { model.previewQuality = $0 })) {
                        ForEach(PreviewQuality.allCases) { q in Text(q == .auto ? "Otomatik (4K'da 1/2)" : q.title).tag(q) }
                    }.pickerStyle(.inline)
                    Divider()
                    Toggle("Proxy kullan (hafif önizleme kopyaları)", isOn: Binding(get: { ProxyManager.shared.enabled }, set: { ProxyManager.shared.enabled = $0 }))
                    Toggle("1080p üstü videolara otomatik proxy", isOn: Binding(get: { ProxyManager.shared.auto }, set: { ProxyManager.shared.auto = $0 }))
                } label: { Text(model.previewQuality.title + (ProxyManager.shared.enabled && !ProxyManager.shared.ready.isEmpty ? " · P" : "")).font(.system(size: 11, weight: .semibold)) }
                    .menuStyle(.borderlessButton).fixedSize().help("Önizleme çözünürlüğü: yüksek çözünürlüklü videolarda 1/2, 1/4 akıcı oynatır. Render her zaman tam kalitededir.")
                if detached {
                    Button { model.fullscreenPreview() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(.borderless).help("Tam ekran")
                    Button { model.togglePreviewDetached() } label: { Image(systemName: "rectangle.portrait.and.arrow.forward") }.buttonStyle(.borderless).help("Ana pencereye geri al")
                }
                Text(TC.format(model.project.duration, fps: model.fps)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text2)
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 6).padding(.top, 2)
        .background(detached ? Color.black.opacity(0.75) : Theme.panelHeader)
    }

    func b(_ icon: String, _ help: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Image(systemName: icon).font(.system(size: 12)).frame(width: 22, height: 22) }.buttonStyle(.plain).help(help)
    }
}

/// Önizleme altındaki ince sürgü.
struct MiniScrubber: View {
    @State private var model = EditorModel.shared
    var body: some View {
        GeometryReader { g in
            let d = max(0.001, model.project.duration)
            let x = g.size.width * CGFloat(min(1, model.transport.time / d))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 4)
                if let a = model.project.inPoint ?? (model.project.outPoint != nil ? 0 : nil) {
                    let b = model.project.outPoint ?? d
                    Capsule().fill(Theme.accent.opacity(0.45)).frame(width: max(2, g.size.width * CGFloat((b - a) / d)), height: 4).offset(x: g.size.width * CGFloat(a / d))
                }
                Capsule().fill(Theme.accent).frame(width: max(0, x), height: 4)
                Circle().fill(Color.white).frame(width: 10, height: 10).offset(x: x - 5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if model.transport.playing { model.preview.pause() }
                model.seek(model.project.frameSnap(Double(max(0, min(1, v.location.x / g.size.width))) * d))
            })
        }
        .frame(height: 14)
    }
}

/// Ayrı pencere: başka monitöre taşınabilir, tam ekran olabilir.
struct DetachedPreviewWindow: View {
    @State private var model = EditorModel.shared
    var body: some View {
        PreviewPanel(detached: true)
            .frame(minWidth: 320, minHeight: 200)
            .background(WindowAccessor { w in
                w.identifier = NSUserInterfaceItemIdentifier("preview")
                w.collectionBehavior.insert(.fullScreenPrimary)
                w.backgroundColor = .black
                w.titlebarAppearsTransparent = true
            })
            .onAppear { model.previewDetached = true }
            .onDisappear { model.previewDetached = false }
    }
}
