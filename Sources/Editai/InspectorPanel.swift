import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EditaiCore

// MARK: - Sürüklenebilir sayı alanı

/// Premiere tarzı: yatay sürükleyerek değiştir, tek tıklayıp yaz.
struct ScrubField: View {
    let value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.01
    var display: Double = 1          // gösterim çarpanı (ör. 0–1 → %)
    var decimals = 1
    var unit = ""
    var animated = false
    let onChange: (Double) -> Void
    @State private var dragStart: Double?
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focus: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced))
                    .focused($focus)
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: focus) { _, f in if !f { commit() } }
            } else {
                Text(String(format: "%.\(decimals)f", value * display) + unit)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(animated ? Color.orange : Theme.accent)
                    .underline(true, pattern: .dot, color: Theme.accent.opacity(0.4))
                    .cursor(.resizeLeftRight)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { v in
                            if dragStart == nil { dragStart = value }
                            let fine = NSEvent.modifierFlags.contains(.option) ? 0.1 : NSEvent.modifierFlags.contains(.shift) ? 10 : 1
                            let nv = (dragStart! + Double(v.translation.width) * step * fine).clamped(range.lowerBound, range.upperBound)
                            onChange(nv)
                        }
                        .onEnded { _ in dragStart = nil })
                    .onTapGesture { text = String(format: "%.\(decimals)f", value * display); editing = true; DispatchQueue.main.async { focus = true; NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } }
            }
        }
        .frame(minWidth: 56, alignment: .leading)
    }

    func commit() {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".").filter { "0123456789.-".contains($0) }) {
            onChange((v / display).clamped(range.lowerBound, range.upperBound))
        }
        editing = false
    }
}

// MARK: - Denetçi

struct InspectorPanel: View {
    @State private var model = EditorModel.shared
    @State private var open: Set<String> = ["motion", "opacity", "text", "effects", "audio", "color", "transitions", "info"]

    var body: some View {
        if let c = model.focused {
            ScrollView {
                let locked = model.unlocked([c.id]).isEmpty
                if locked {
                    Label("Bu klip kilitli bir izde — değiştirmek için iz başlığındaki kilidi açın", systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(.white)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.35))
                }
                VStack(alignment: .leading, spacing: 0) {
                    ClipInfoHeader(clip: c)
                    if c.kind == .text { section("text", "Yazı") { TextInspector(clip: c) } }
                    if c.kind == .color { section("color", "Renk") { ColorClipInspector(clip: c) } }
                    if c.isVisual && c.kind != .adjustment {
                        section("motion", "Hareket", reset: { $0.transform = resetMotion($0.transform) }) { MotionInspector(clip: c) }
                    }
                    if c.isVisual { section("opacity", "Opaklık ve karışım") { OpacityInspector(clip: c) } }
                    if c.isVisual && c.kind != .adjustment { section("crop", "Kırpma", reset: { cl in cl.transform.cropL = Anim(0); cl.transform.cropR = Anim(0); cl.transform.cropT = Anim(0); cl.transform.cropB = Anim(0) }) { CropInspector(clip: c) } }
                    if c.isVisual { section("transitions", "Geçişler") { TransitionInspector(clip: c) } }
                    if c.kind == .audio || c.kind == .video && audioPartner(c) != nil {
                        section("audio", "Ses") { AudioInspector(clip: c.kind == .audio ? c : audioPartner(c)!) }
                    }
                    if c.kind == .video || c.kind == .audio { section("speed", "Hız") { SpeedInspector(clip: c) } }
                    if c.isVisual { section("effects", "Video efektleri  ·  \(c.effects.count)") { EffectsInspector(clip: c) } }
                }
                .disabled(locked)
                .opacity(locked ? 0.55 : 1)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 28, weight: .thin))
                Text("Ayarlarını görmek için zaman çizelgesinde bir klip seçin").font(.system(size: 12)).multilineTextAlignment(.center)
            }
            .foregroundStyle(Theme.text2).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func audioPartner(_ c: Clip) -> Clip? {
        guard let l = c.linkID else { return nil }
        return model.project.audioTracks.flatMap(\.clips).first { $0.linkID == l }
    }

    func resetMotion(_ t: Transform) -> Transform {
        var n = Transform(); n.cropL = t.cropL; n.cropR = t.cropR; n.cropT = t.cropT; n.cropB = t.cropB; n.opacity = t.opacity; n.fit = t.fit
        return n
    }

    @ViewBuilder func section<C: View>(_ key: String, _ title: String, reset: ((inout Clip) -> Void)? = nil, @ViewBuilder _ content: () -> C) -> some View {
        let cid = model.focused?.id
        PanelSectionHeader(title: title, open: Binding(get: { open.contains(key) }, set: { if $0 { open.insert(key) } else { open.remove(key) } }),
                           trailing: reset.map { r in
            AnyView(Button { if let cid { model.edit("\(title) sıfırla") { $0.update(cid, r) } } } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless).help("Sıfırla"))
        })
        if open.contains(key) {
            VStack(alignment: .leading, spacing: 6) { content() }
                .padding(.horizontal, 10).padding(.vertical, 8)
        }
    }
}

struct ClipInfoHeader: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(Theme.clipColor(clip.kind, label: clip.label)).frame(width: 10, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("\(TC.format(clip.start, fps: model.fps)) · süre \(TC.format(clip.duration, fps: model.fps))")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.text2)
            }
            Spacer()
            if model.selection.count > 1 { Text("\(model.selection.count) seçili").font(.system(size: 10)).foregroundStyle(Theme.text2) }
        }
        .padding(10)
    }
}

// MARK: - Canlandırılabilir parametre satırı

struct AnimRow: View {
    let label: String
    let clip: Clip
    let anim: Anim
    var range: ClosedRange<Double>
    var step: Double = 0.01
    var display: Double = 1
    var decimals = 1
    var unit = ""
    /// Sıfırlama düğmesinin döndüğü varsayılan değer.
    var defaultValue: Double? = nil
    let set: (inout Clip, Anim) -> Void
    @State private var model = EditorModel.shared

    var body: some View {
        let lt = (model.transport.time - clip.start).clamped(0, clip.duration)
        let inside = model.transport.time >= clip.start - 1e-6 && model.transport.time <= clip.end + 1e-6
        HStack(spacing: 6) {
            Button { update("Anahtar kare") { a in a.toggleAnimation(at: lt) } } label: {
                Image(systemName: "stopwatch").font(.system(size: 11)).foregroundStyle(anim.isAnimated ? Color.orange : Theme.text2)
            }
            .buttonStyle(.plain).help(anim.isAnimated ? "Canlandırmayı kapat" : "Canlandır (anahtar kare)")
            Text(label).font(.system(size: 11)).frame(width: 92, alignment: .leading).lineLimit(1)
            ScrubField(value: anim.at(lt), range: range, step: step, display: display, decimals: decimals, unit: unit, animated: anim.isAnimated) { v in
                update(label, coalesce: true) { a in a.set(v, at: lt) }
            }
            Spacer(minLength: 0)
            if anim.isAnimated {
                Button { if let k = anim.keys.last(where: { $0.t < lt - 1e-3 }) { model.seek(clip.start + k.t) } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).font(.system(size: 9))
                Button { if inside { update("Anahtar kare") { a in a.toggleKey(at: lt) } } } label: {
                    Image(systemName: anim.hasKey(at: lt) ? "diamond.fill" : "diamond").font(.system(size: 10)).foregroundStyle(Color.orange)
                }.buttonStyle(.plain).help("Anahtar kare ekle/kaldır")
                Button { if let k = anim.keys.first(where: { $0.t > lt + 1e-3 }) { model.seek(clip.start + k.t) } } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain).font(.system(size: 9))
            }
            if let dv = defaultValue {
                ResetButton(isDefault: abs(anim.at(lt) - dv) < 1e-9 && !anim.isAnimated) {
                    update("\(label) sıfırla") { a in if a.isAnimated && inside { a.set(dv, at: lt) } else { a = Anim(dv) } }
                }
            }
        }
    }

    func update(_ name: String, coalesce: Bool = false, _ f: (inout Anim) -> Void) {
        var a = anim
        f(&a)
        let id = clip.id
        let na = a
        model.edit(name, coalesce: coalesce ? "\(id)-\(label)" : nil) { p in p.update(id) { c in set(&c, na) } }
    }
}

/// Basit sayısal satır (canlandırılmaz).
struct NumberRow: View {
    let label: String
    let value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.01
    var display: Double = 1
    var decimals = 1
    var unit = ""
    var defaultValue: Double? = nil
    let onChange: (Double) -> Void
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 14, height: 1)
            Text(label).font(.system(size: 11)).frame(width: 92, alignment: .leading).lineLimit(1)
            ScrubField(value: value, range: range, step: step, display: display, decimals: decimals, unit: unit, onChange: onChange)
            Spacer(minLength: 0)
            if let dv = defaultValue { ResetButton(isDefault: abs(value - dv) < 1e-9) { onChange(dv) } }
        }
    }
}

/// Değeri varsayılana döndüren küçük düğme (varsayılandayken soluk).
struct ResetButton: View {
    let isDefault: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isDefault ? Theme.text2.opacity(0.35) : Theme.accent)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(isDefault).help("Varsayılana döndür")
    }
}

struct LabeledRow<C: View>: View {
    let label: String
    @ViewBuilder var content: () -> C
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 14, height: 1)
            Text(label).font(.system(size: 11)).frame(width: 92, alignment: .leading).lineLimit(1)
            content()
            Spacer(minLength: 0)
        }
    }
}

extension EditorModel {
    func setClip(_ id: UUID, _ name: String, coalesce: String? = nil, _ f: @escaping (inout Clip) -> Void) {
        edit(name, coalesce: coalesce) { $0.update(id, f) }
    }
}

// MARK: - Bölümler

struct MotionInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        let t = clip.transform
        AnimRow(label: "Konum X", clip: clip, anim: t.x, range: -2...3, step: 0.002, display: Double(model.project.width), decimals: 0, unit: " px", defaultValue: 0.5) { $0.transform.x = $1 }
        AnimRow(label: "Konum Y", clip: clip, anim: t.y, range: -2...3, step: 0.002, display: Double(model.project.height), decimals: 0, unit: " px", defaultValue: 0.5) { $0.transform.y = $1 }
        AnimRow(label: "Ölçek", clip: clip, anim: t.scale, range: 0...20, step: 0.005, display: 100, decimals: 1, unit: " %", defaultValue: 1) { $0.transform.scale = $1 }
        AnimRow(label: "Döndürme", clip: clip, anim: t.rotation, range: -3600...3600, step: 0.5, decimals: 1, unit: "°", defaultValue: 0) { $0.transform.rotation = $1 }
        LabeledRow(label: "Sığdırma") {
            Picker("", selection: Binding(get: { clip.transform.fit }, set: { v in model.setClip(clip.id, "Sığdırma") { $0.transform.fit = v } })) {
                Text("Sığdır").tag(FitMode.fit); Text("Doldur").tag(FitMode.fill); Text("Esnet").tag(FitMode.stretch)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
        }
        LabeledRow(label: "Çevir") {
            Toggle("Yatay", isOn: Binding(get: { clip.transform.flipH }, set: { v in model.setClip(clip.id, "Yatay çevir") { $0.transform.flipH = v } })).toggleStyle(.button).controlSize(.small)
            Toggle("Dikey", isOn: Binding(get: { clip.transform.flipV }, set: { v in model.setClip(clip.id, "Dikey çevir") { $0.transform.flipV = v } })).toggleStyle(.button).controlSize(.small)
        }
    }
}

struct OpacityInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        AnimRow(label: "Opaklık", clip: clip, anim: clip.transform.opacity, range: 0...1, step: 0.005, display: 100, decimals: 0, unit: " %", defaultValue: 1) { $0.transform.opacity = $1 }
        LabeledRow(label: "Karışım modu") {
            Picker("", selection: Binding(get: { clip.blend }, set: { v in model.setClip(clip.id, "Karışım modu") { $0.blend = v } })) {
                ForEach(BlendMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().frame(width: 150)
        }
    }
}

struct CropInspector: View {
    let clip: Clip
    var body: some View {
        let t = clip.transform
        AnimRow(label: "Sol", clip: clip, anim: t.cropL, range: 0...1, step: 0.002, display: 100, decimals: 1, unit: " %", defaultValue: 0) { $0.transform.cropL = $1 }
        AnimRow(label: "Sağ", clip: clip, anim: t.cropR, range: 0...1, step: 0.002, display: 100, decimals: 1, unit: " %", defaultValue: 0) { $0.transform.cropR = $1 }
        AnimRow(label: "Üst", clip: clip, anim: t.cropT, range: 0...1, step: 0.002, display: 100, decimals: 1, unit: " %", defaultValue: 0) { $0.transform.cropT = $1 }
        AnimRow(label: "Alt", clip: clip, anim: t.cropB, range: 0...1, step: 0.002, display: 100, decimals: 1, unit: " %", defaultValue: 0) { $0.transform.cropB = $1 }
    }
}

struct TransitionInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        row("Giriş", clip.transitionIn) { c, v in c.transitionIn = v }
        row("Çıkış", clip.transitionOut) { c, v in c.transitionOut = v }
    }
    @ViewBuilder func row(_ label: String, _ spec: TransitionSpec?, _ set: @escaping (inout Clip, TransitionSpec?) -> Void) -> some View {
        LabeledRow(label: label) {
            Picker("", selection: Binding(get: { spec?.type }, set: { v in
                model.setClip(clip.id, "Geçiş") { c in set(&c, v.map { TransitionSpec($0, min(spec?.duration ?? model.defaultTransitionDuration, c.duration / 2)) }) }
            })) {
                Text("Yok").tag(TransitionType?.none)
                ForEach(TransitionType.allCases, id: \.self) { Text($0.title).tag(TransitionType?.some($0)) }
            }.labelsHidden().frame(width: 140)
            if let s = spec {
                ScrubField(value: s.duration, range: 1 / model.fps...max(1 / model.fps, clip.duration / 2), step: 0.01, decimals: 2, unit: " sn") { v in
                    model.setClip(clip.id, "Geçiş süresi", coalesce: "\(clip.id)-tr-\(label)") { c in set(&c, TransitionSpec(s.type, v)) }
                }
            }
        }
    }
}

struct AudioInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        AnimRow(label: "Ses düzeyi", clip: clip, anim: clip.volumeDB, range: -60...20, step: 0.1, decimals: 1, unit: " dB", defaultValue: 0) { $0.volumeDB = $1 }
        NumberRow(label: "Açılış (fade in)", value: clip.audioFadeIn, range: 0...max(0, clip.duration), step: 0.01, decimals: 2, unit: " sn", defaultValue: 0) { v in
            model.setClip(clip.id, "Ses açılışı", coalesce: "\(clip.id)-fi") { $0.audioFadeIn = v }
        }
        NumberRow(label: "Kapanış (fade out)", value: clip.audioFadeOut, range: 0...max(0, clip.duration), step: 0.01, decimals: 2, unit: " sn", defaultValue: 0) { v in
            model.setClip(clip.id, "Ses kapanışı", coalesce: "\(clip.id)-fo") { $0.audioFadeOut = v }
        }
        HStack {
            Button { model.silenceClip = clip.id } label: { Label("Konuşulmayan kısımları kaldır…", systemImage: "waveform.badge.minus") }.controlSize(.small)
            Button { model.captionClip = clip.id } label: { Label("Otomatik altyazı…", systemImage: "captions.bubble") }.controlSize(.small)
        }
        HStack(spacing: 4) {
            Color.clear.frame(width: 112, height: 1)
            ForEach([-6.0, 0, 6, 12], id: \.self) { db in
                Button(db == 0 ? "0 dB" : String(format: "%+.0f dB", db)) { model.setClip(clip.id, "Ses düzeyi") { $0.volumeDB = Anim(db) } }.controlSize(.mini)
            }
        }
    }
}

struct SpeedInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        NumberRow(label: "Hız", value: clip.speed, range: 0.1...16, step: 0.005, display: 100, decimals: 0, unit: " %", defaultValue: 1) { v in
            let ids = model.linked([clip.id])
            model.edit("Hız", coalesce: "\(clip.id)-speed") { p in for id in ids { p.update(id) { $0.speed = v } } }
        }
        HStack(spacing: 4) {
            Color.clear.frame(width: 112, height: 1)
            ForEach([0.5, 1, 2, 4], id: \.self) { s in
                Button("\(Int(s * 100))%") {
                    let ids = model.linked([clip.id])
                    model.edit("Hız") { p in for id in ids { p.update(id) { $0.speed = s } } }
                }.controlSize(.mini)
            }
        }
    }
}

struct ColorClipInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    var body: some View {
        LabeledRow(label: "Renk 1") { colorWell(clip.color1) { $0.color1 = $1 } }
        LabeledRow(label: "Degrade") {
            Toggle("", isOn: Binding(get: { clip.gradient }, set: { v in model.setClip(clip.id, "Degrade") { $0.gradient = v } })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        if clip.gradient { LabeledRow(label: "Renk 2") { colorWell(clip.color2) { $0.color2 = $1 } } }
    }
    func colorWell(_ c: RGBA, _ set: @escaping (inout Clip, RGBA) -> Void) -> some View {
        ColorPicker("", selection: Binding(get: { c.color }, set: { v in model.setClip(clip.id, "Renk", coalesce: "\(clip.id)-color") { set(&$0, RGBA(v)) } }), supportsOpacity: true).labelsHidden()
    }
}

// MARK: - Yazı denetçisi (Google Fonts)

struct TextInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    @State private var draft = ""
    @State private var editingID: UUID?

    var body: some View {
        let st = clip.text ?? TextStyle(text: "")
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: Binding(get: { editingID == clip.id ? draft : st.text }, set: { v in
                draft = v; editingID = clip.id
                model.setClip(clip.id, "Yazı", coalesce: "\(clip.id)-text") { $0.text?.text = v; $0.name = String(v.prefix(30)) }
            }))
            .font(.system(size: 13))
            .frame(height: 64)
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.3)))
            FontPicker(clip: clip, style: st)
            NumberRow(label: "Boyut", value: st.size, range: 0.01...0.6, step: 0.0005, display: Double(model.project.height), decimals: 0, unit: " px") { v in set("Yazı boyutu", "size") { $0.size = v } }
            LabeledRow(label: "Renk") {
                ColorPicker("", selection: Binding(get: { st.color.color }, set: { v in set("Yazı rengi", "color") { $0.color = RGBA(v) } })).labelsHidden()
                Picker("", selection: Binding(get: { st.align }, set: { v in set("Hizalama", nil) { $0.align = v } })) {
                    Image(systemName: "text.alignleft").tag(TextAlign.left); Image(systemName: "text.aligncenter").tag(TextAlign.center); Image(systemName: "text.alignright").tag(TextAlign.right)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 100)
            }
            NumberRow(label: "Harf aralığı", value: st.tracking, range: -50...200, step: 0.5, decimals: 0) { v in set("Harf aralığı", "track") { $0.tracking = v } }
            NumberRow(label: "Satır aralığı", value: st.lineSpacing, range: 0.6...3, step: 0.005, decimals: 2) { v in set("Satır aralığı", "line") { $0.lineSpacing = v } }
            NumberRow(label: "Kontur", value: st.strokeWidth, range: 0...0.5, step: 0.001, display: 100, decimals: 0, unit: " %") { v in set("Kontur", "stroke") { $0.strokeWidth = v } }
            if st.strokeWidth > 0 {
                LabeledRow(label: "Kontur rengi") { ColorPicker("", selection: Binding(get: { st.strokeColor.color }, set: { v in set("Kontur rengi", "sc") { $0.strokeColor = RGBA(v) } })).labelsHidden() }
            }
            LabeledRow(label: "Gölge") {
                Toggle("", isOn: Binding(get: { st.shadow }, set: { v in set("Gölge", nil) { $0.shadow = v } })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                if st.shadow { ColorPicker("", selection: Binding(get: { st.shadowColor.color }, set: { v in set("Gölge rengi", "shc") { $0.shadowColor = RGBA(v) } })).labelsHidden() }
            }
            LabeledRow(label: "Arka kutu") {
                Toggle("", isOn: Binding(get: { st.box }, set: { v in set("Arka kutu", nil) { $0.box = v } })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                if st.box { ColorPicker("", selection: Binding(get: { st.boxColor.color }, set: { v in set("Kutu rengi", "bc") { $0.boxColor = RGBA(v) } }), supportsOpacity: true).labelsHidden() }
            }
            LabeledRow(label: "Giriş animasyonu") { animPicker(st.animIn) { $0.animIn = $1 } }
            LabeledRow(label: "Çıkış animasyonu") { animPicker(st.animOut) { $0.animOut = $1 } }
            NumberRow(label: "Animasyon süresi", value: st.animDuration, range: 0.05...3, step: 0.01, decimals: 2, unit: " sn") { v in set("Animasyon süresi", "ad") { $0.animDuration = v } }
        }
        .onChange(of: clip.id) { _, _ in editingID = nil }
    }

    func set(_ name: String, _ co: String?, _ f: @escaping (inout TextStyle) -> Void) {
        model.setClip(clip.id, name, coalesce: co.map { "\(clip.id)-\($0)" }) { c in
            var s = c.text ?? TextStyle(text: "")
            f(&s); c.text = s
        }
    }

    func animPicker(_ v: TextAnim, _ f: @escaping (inout TextStyle, TextAnim) -> Void) -> some View {
        Picker("", selection: Binding(get: { v }, set: { nv in set("Yazı animasyonu", nil) { f(&$0, nv) } })) {
            ForEach(TextAnim.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().frame(width: 160)
    }
}

struct FontPicker: View {
    let clip: Clip
    let style: TextStyle
    @State private var model = EditorModel.shared
    @State private var showAll = false
    @State private var search = ""

    var body: some View {
        let family = FontLibrary.family(ofPostScript: style.font)
        let faces = FontLibrary.faces(family)
        VStack(alignment: .leading, spacing: 6) {
            LabeledRow(label: "Yazı tipi") {
                Button {
                    showAll = true
                } label: {
                    HStack {
                        Text(family).font(.custom(style.font, size: 13)).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .frame(width: 170)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.3)))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAll, arrowEdge: .leading) { list(current: family) }
            }
            if faces.count > 1 {
                LabeledRow(label: "Stil") {
                    Picker("", selection: Binding(get: { style.font }, set: { v in setFont(v) })) {
                        ForEach(faces, id: \.ps) { f in Text(f.style).tag(f.ps) }
                    }.labelsHidden().frame(width: 170)
                }
            }
        }
    }

    func list(current: String) -> some View {
        let google = model.fontFamilies
        let system = NSFontManager.shared.availableFontFamilies.filter { !google.contains($0) && !$0.hasPrefix(".") }
        let s = search.lowercased()
        return VStack(spacing: 0) {
            SearchField(text: $search, prompt: "Yazı tipi ara").padding(8)
            List {
                Section("Google Fonts (uygulamayla gelir · \(google.count))") {
                    ForEach(google.filter { s.isEmpty || $0.lowercased().contains(s) }, id: \.self) { f in row(f, current: current) }
                }
                Section("Sistem yazı tipleri") {
                    ForEach(system.filter { s.isEmpty || $0.lowercased().contains(s) }, id: \.self) { f in row(f, current: current) }
                }
            }
            .listStyle(.sidebar)
        }
        .frame(width: 300, height: 460)
    }

    func row(_ f: String, current: String) -> some View {
        HStack {
            Text(f).font(.custom(f, size: 15)).lineLimit(1)
            Spacer()
            if f == current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            let faces = FontLibrary.faces(f)
            // Aynı ağırlığa en yakın yüz; yoksa Bold, yoksa ilki.
            let curStyle = FontLibrary.faces(FontLibrary.family(ofPostScript: style.font)).first { $0.ps == style.font }?.style
            let pick = faces.first { $0.style == curStyle } ?? faces.first { $0.style == "Bold" } ?? faces.first
            if let p = pick { setFont(p.ps) }
            showAll = false
        }
    }

    func setFont(_ ps: String) {
        model.setClip(clip.id, "Yazı tipi") { $0.text?.font = ps }
    }
}

// MARK: - Efekt yığını

struct EffectsInspector: View {
    let clip: Clip
    @State private var model = EditorModel.shared
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        if clip.effects.isEmpty {
            Text("Efektler panelinden bir efekti bu klibe sürükleyin ya da çift tıklayın.").font(.system(size: 11)).foregroundStyle(Theme.text2)
        }
        ForEach(Array(clip.effects.enumerated()), id: \.element.id) { i, e in
            if let def = EffectRegistry.def(e.type) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Button { toggleCollapsed(e.id) } label: {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(collapsed.contains(e.id) ? 0 : 90))
                        }.buttonStyle(.plain)
                        Toggle("", isOn: Binding(get: { e.enabled }, set: { v in mutate("Efekt aç/kapat", i) { $0.enabled = v } }))
                            .labelsHidden().toggleStyle(.checkbox).help("Efekti aç/kapat")
                        Text(def.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(e.enabled ? .white : Theme.text2)
                        Spacer()
                        Button { move(i, -1) } label: { Image(systemName: "arrow.up") }.buttonStyle(.borderless).disabled(i == 0).help("Yukarı")
                        Button { move(i, 1) } label: { Image(systemName: "arrow.down") }.buttonStyle(.borderless).disabled(i == clip.effects.count - 1).help("Aşağı")
                        Button { mutate("Efekti sıfırla", i) { inst in var n = EffectRegistry.make(inst.type); n.id = inst.id; n.file = inst.file; inst = n } } label: { Image(systemName: "arrow.counterclockwise") }
                            .buttonStyle(.borderless).help("Sıfırla")
                        Button { remove(i) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Kaldır")
                    }
                    if !collapsed.contains(e.id) {
                        AnimRow(label: "Efekt opaklığı", clip: clip, anim: e.opacity ?? Anim(1), range: 0...1, step: 0.005, display: 100, decimals: 0, unit: " %", defaultValue: 1) { c, a in
                            if i < c.effects.count { c.effects[i].opacity = a }
                        }
                        ForEach(def.params, id: \.key) { pd in paramRow(def, pd, e, i) }
                        ForEach(def.colors, id: \.key) { cd in
                            LabeledRow(label: cd.label) {
                                ColorPicker("", selection: Binding(get: { (e.colors[cd.key] ?? cd.def).color },
                                                                   set: { v in mutate(cd.label, i, coalesce: "\(e.id)-\(cd.key)") { $0.colors[cd.key] = RGBA(v) } }), supportsOpacity: true).labelsHidden()
                            }
                        }
                        if let lk = CineLUTs.look(String(e.type.dropFirst(5))), e.type.hasPrefix("cine.") {
                            Text(lk.detail).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button(".cube olarak kaydet…") { saveCube(lk) }.controlSize(.small)
                                .help("Bu görünümü başka programlarda (Premiere, DaVinci, Final Cut) kullanmak için 33³ .cube LUT olarak kaydeder")
                        }
                        if def.usesFile {
                            LabeledRow(label: "LUT dosyası") {
                                Button(e.file?.lastPathComponent ?? ".cube seç…") { pickLUT(i) }.controlSize(.small)
                            }
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
            }
        }
    }

    @ViewBuilder func paramRow(_ def: EffectDef, _ pd: ParamDef, _ e: EffectInstance, _ i: Int) -> some View {
        let anim = e.params[pd.key] ?? Anim(pd.def)
        if let opts = pd.options {
            LabeledRow(label: pd.label) {
                Picker("", selection: Binding(get: { Int(anim.value.rounded()) }, set: { v in mutate(pd.label, i) { $0.params[pd.key] = Anim(Double(v)) } })) {
                    ForEach(opts.indices, id: \.self) { Text(opts[$0]).tag($0) }
                }.labelsHidden().frame(width: 150)
            }
        } else if pd.isToggle {
            LabeledRow(label: pd.label) {
                Toggle("", isOn: Binding(get: { anim.value >= 0.5 }, set: { v in mutate(pd.label, i) { $0.params[pd.key] = Anim(v ? 1 : 0) } })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
        } else {
            let span = pd.max - pd.min
            let decimals = span >= 100 ? 0 : span >= 10 ? 1 : 2
            AnimRow(label: pd.label, clip: clip, anim: anim, range: pd.min...pd.max, step: span / 300, decimals: decimals, unit: pd.unit.isEmpty ? "" : " \(pd.unit)", defaultValue: pd.def) { c, a in
                if i < c.effects.count { c.effects[i].params[pd.key] = a }
            }
        }
    }

    func toggleCollapsed(_ id: UUID) { if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } }

    func mutate(_ name: String, _ i: Int, coalesce: String? = nil, _ f: @escaping (inout EffectInstance) -> Void) {
        model.setClip(clip.id, name, coalesce: coalesce) { c in if i < c.effects.count { f(&c.effects[i]) } }
    }
    func move(_ i: Int, _ d: Int) {
        model.setClip(clip.id, "Efekt sırası") { c in
            let j = i + d
            guard j >= 0, j < c.effects.count else { return }
            c.effects.swapAt(i, j)
        }
    }
    func remove(_ i: Int) { model.setClip(clip.id, "Efekti kaldır") { c in if i < c.effects.count { c.effects.remove(at: i) } } }

    func saveCube(_ lk: CineLook) {
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        p.nameFieldStringValue = "Editai - \(lk.name).cube"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try CineLUTs.cubeText(lk).write(to: u, atomically: true, encoding: .utf8); EditorModel.shared.flash("LUT kaydedildi: \(u.lastPathComponent)") }
        catch { EditorModel.shared.flash("Kaydedilemedi: \(error.localizedDescription)") }
    }

    func pickLUT(_ i: Int) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        p.message = "3B LUT (.cube) dosyası seçin"
        if p.runModal() == .OK, let u = p.url { mutate("LUT", i) { $0.file = u } }
    }
}
