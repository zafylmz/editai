import SwiftUI
import AppKit
import EditaiCore

/// Zaman çizelgesinde çizilen bir geçiş: kesmede (iki klip arasında, ortalanmış) ya da klibin başında/sonunda.
struct TransitionItem: Identifiable {
    let owner: UUID
    let outgoing: Bool
    let cut: Bool
    let start: Double
    let duration: Double
    let type: TransitionType
    /// Kesmede: kesme anı. Kenarda: klibin sabit ucu.
    let anchor: Double
    let maxDuration: Double
    var id: String { "\(owner)-\(outgoing)" }
    var end: Double { start + duration }

    static func items(_ track: Track) -> [TransitionItem] {
        let cs = track.clips
        var out: [TransitionItem] = []
        for (i, c) in cs.enumerated() {
            let prev = i > 0 && abs(cs[i - 1].end - c.start) < 0.002 ? cs[i - 1] : nil
            let next = i + 1 < cs.count && abs(cs[i + 1].start - c.end) < 0.002 ? cs[i + 1] : nil
            if let t = c.transitionIn {
                if let a = prev {
                    out.append(TransitionItem(owner: c.id, outgoing: false, cut: true, start: c.start - t.duration / 2, duration: t.duration, type: t.type,
                                              anchor: c.start, maxDuration: 2 * min(a.duration, c.duration)))
                } else {
                    out.append(TransitionItem(owner: c.id, outgoing: false, cut: false, start: c.start, duration: t.duration, type: t.type,
                                              anchor: c.start, maxDuration: c.duration))
                }
            }
            if let t = c.transitionOut {
                if let b = next {
                    // Sonraki klibin girişi varsa o geçerlidir (oluşturucu da öyle davranır).
                    if b.transitionIn == nil {
                        out.append(TransitionItem(owner: c.id, outgoing: true, cut: true, start: c.end - t.duration / 2, duration: t.duration, type: t.type,
                                                  anchor: c.end, maxDuration: 2 * min(b.duration, c.duration)))
                    }
                } else {
                    out.append(TransitionItem(owner: c.id, outgoing: true, cut: false, start: c.end - t.duration, duration: t.duration, type: t.type,
                                              anchor: c.end, maxDuration: c.duration))
                }
            }
        }
        return out
    }
}

struct TransitionItemView: View {
    let item: TransitionItem
    let row: TLRow
    let locked: Bool
    @State private var model = EditorModel.shared
    @State private var tl = TimelineState.shared
    @State private var hover = false
    @State private var live: Double?

    var body: some View {
        let d = live ?? item.duration
        let start = item.cut ? item.anchor - d / 2 : (item.outgoing ? item.anchor - d : item.anchor)
        let x0 = tl.x(of: start), w = max(10, CGFloat(d * tl.pps))
        let top: CGFloat = 15, h = max(10, row.h - 3 - top - 2)
        let selected = model.focusClip == item.owner && model.selection.contains(item.owner)
        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color.white.opacity(item.cut || !item.outgoing ? 0.42 : 0.12), Color.white.opacity(item.cut || item.outgoing ? 0.42 : 0.12)],
                                     startPoint: .leading, endPoint: .trailing))
            Path { p in
                p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0))
                if item.cut { p.move(to: CGPoint(x: 0, y: 0)); p.addLine(to: CGPoint(x: w, y: h)) }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 1)
            if w > 70 {
                Text(item.type.title).font(.system(size: 9, weight: .semibold)).lineLimit(1).foregroundStyle(.white)
                    .padding(.horizontal, 4).background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 2))
            }
            HStack(spacing: 0) {
                handle(left: true)
                Spacer(minLength: 0)
                handle(left: false)
            }
        }
        .frame(width: w, height: h)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? Theme.accent : Color.white.opacity(0.75), lineWidth: selected ? 2 : 1))
        .overlay(alignment: .top) {
            if let l = live {
                Text(String(format: "%.2f sn", l)).font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4).background(Theme.accent, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                    .fixedSize().offset(y: -16)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.select(item.owner, extend: false); model.focusClip = item.owner }
        .help("\(item.type.title) · \(String(format: "%.2f", item.duration)) sn — kenarlarından çekerek süreyi ayarlayın")
        .contextMenu { menu }
        .offset(x: x0, y: row.y + 1 + top - CGFloat(tl.scrollY))
    }

    func handle(left: Bool) -> some View {
        // Kesmede iki kenar da çalışır (simetrik). Kenar geçişinde yalnızca klibin içine bakan kenar.
        let active = item.cut || (left ? item.outgoing : !item.outgoing)
        return Rectangle()
            .fill(active && (hover || live != nil) ? Color.white.opacity(0.9) : Color.white.opacity(0.001))
            .frame(width: active ? 5 : 0)
            .cursor(.resizeLeftRight)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("lanes"))
                .onChanged { v in
                    guard active, !locked else { return }
                    let t = tl.time(atX: v.location.x)
                    var d: Double
                    if item.cut { d = 2 * abs(t - item.anchor) } else { d = item.outgoing ? item.anchor - t : t - item.anchor }
                    let fr = 1 / model.fps
                    d = (d / fr).rounded() * fr
                    d = min(max(item.cut ? 2 * fr : fr, d), item.maxDuration)
                    live = d
                    set(d, coalesce: true)
                }
                .onEnded { _ in live = nil })
    }

    func set(_ d: Double, coalesce: Bool) {
        let out = item.outgoing
        model.setClip(item.owner, "Geçiş süresi", coalesce: coalesce ? "trdur-\(item.id)" : nil) { c in
            if out { c.transitionOut?.duration = d } else { c.transitionIn?.duration = d }
        }
    }

    @ViewBuilder var menu: some View {
        Menu("Geçiş türü") {
            ForEach(TransitionType.allCases, id: \.self) { tt in
                Button(tt.title) {
                    let out = item.outgoing
                    model.setClip(item.owner, "Geçiş türü") { c in if out { c.transitionOut?.type = tt } else { c.transitionIn?.type = tt } }
                }
            }
        }
        Menu("Süre") {
            ForEach([0.25, 0.5, 0.8, 1.0, 1.5, 2.0], id: \.self) { s in
                Button(String(format: "%.2f sn", s)) { set(min(s, item.maxDuration), coalesce: false) }
            }
        }
        Divider()
        Button("Geçişi kaldır") {
            let out = item.outgoing
            model.setClip(item.owner, "Geçişi kaldır") { c in if out { c.transitionOut = nil } else { c.transitionIn = nil } }
        }
    }
}
