import SwiftUI
import AppKit
import EditaiCore

/// Bir klibin kare içindeki görünür kutusu (proje pikseli, sol üst köşe orijin).
struct ClipBox {
    let clip: Clip
    var cx: Double, cy: Double, w: Double, h: Double
    var rotation: Double
    /// Kutu merkezinin transform.x/y konumuna göre kayması (kırpmadan gelir), piksel.
    var ox: Double, oy: Double

    func contains(_ p: CGPoint) -> Bool {
        // Noktayı klibin dönüşünün tersine çevir.
        let a = -rotation * .pi / 180
        let dx = p.x - cx, dy = p.y - cy
        let rx = dx * cos(a) - dy * sin(a), ry = dx * sin(a) + dy * cos(a)
        return abs(rx) <= w / 2 && abs(ry) <= h / 2
    }
    func coversFrame(_ W: Double, _ H: Double) -> Bool {
        abs(rotation.truncatingRemainder(dividingBy: 360)) < 0.5 && cx - w / 2 <= 1 && cy - h / 2 <= 1 && cx + w / 2 >= W - 1 && cy + h / 2 >= H - 1
    }
}

extension EditorModel {
    /// Klibin `t` anındaki görünür kutusu (dönüş hariç eksen hizalı boyut + dönüş açısı).
    func clipBox(_ c: Clip, at t: Double) -> ClipBox? {
        let lt = t - c.start
        let W = Double(project.width), H = Double(project.height)
        let tr = c.transform
        var bw = W, bh = H
        switch c.kind {
        case .text:
            guard let s = c.text else { return nil }
            let sz = TextRenderer.measure(s, frame: CGSize(width: W, height: H))
            bw = sz.width; bh = sz.height
        case .color:
            break
        case .video, .image:
            if let m = media.first(where: { $0.url == c.mediaURL }), m.width > 0, m.height > 0 {
                let sw = Double(m.width), sh = Double(m.height)
                switch tr.fit {
                case .fit: let k = min(W / sw, H / sh); bw = sw * k; bh = sh * k
                case .fill: let k = max(W / sw, H / sh); bw = sw * k; bh = sh * k
                case .stretch: break
                }
            }
        case .audio, .adjustment:
            return nil
        }
        let s = tr.scale.at(lt)
        let cl = tr.cropL.at(lt), cr = tr.cropR.at(lt), ct = tr.cropT.at(lt), cb = tr.cropB.at(lt)
        let ox = (cl - cr) / 2 * bw * s, oy = (ct - cb) / 2 * bh * s
        let w = bw * max(0, 1 - cl - cr) * s, h = bh * max(0, 1 - ct - cb) * s
        return ClipBox(clip: c, cx: tr.x.at(lt) * W + ox, cy: tr.y.at(lt) * H + oy, w: abs(w), h: abs(h), rotation: tr.rotation.at(lt), ox: ox, oy: oy)
    }

    /// Oynatma kafasında görünen klipler, en üstteki önce.
    func visibleBoxes(at t: Double) -> [ClipBox] {
        var out: [ClipBox] = []
        for track in project.videoTracks.reversed() where !track.hidden && !track.locked {
            if let c = track.clips.first(where: { t >= $0.start && t < $0.end }), let b = clipBox(c, at: t) { out.append(b) }
        }
        return out
    }
}

/// Önizleme üzerinde: seçili klibin kutusu, sürükleyerek taşıma, ⌘ ile merkez/köşe mıknatısı.
struct PreviewTransformOverlay: View {
    let fit: CGRect
    @State private var model = EditorModel.shared
    @State private var drag: Drag?
    @State private var guides = Guides()

    struct Drag {
        var id: UUID?
        var startCX = 0.0, startCY = 0.0
        var box: ClipBox?
    }
    struct Guides: Equatable {
        var vCenter = false, hCenter = false
        /// Köşe hizası: yatay kenar (sol=true), dikey kenar (üst=true), kenar boşluğu (px).
        var corner: (left: Bool, top: Bool, margin: Double)?
        var box: CGRect?
        static func == (a: Guides, b: Guides) -> Bool {
            a.vCenter == b.vCenter && a.hCenter == b.hCenter && a.box == b.box && a.corner?.margin == b.corner?.margin && a.corner?.left == b.corner?.left && a.corner?.top == b.corner?.top
        }
    }

    var W: Double { Double(model.project.width) }
    var H: Double { Double(model.project.height) }
    /// Ekran noktası başına proje pikseli.
    var k: Double { W / max(1, Double(fit.width)) }

    func toProject(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - fit.minX) * k, y: (p.y - fit.minY) * k) }
    func toView(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: fit.minX + x / k, y: fit.minY + y / k) }

    var body: some View {
        let t = model.transport.time
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
            if !model.transport.playing, let f = model.focused, let b = model.clipBox(f, at: t), t >= f.start, t < f.end {
                selectionBox(b)
            }
            guideLayer
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged(changed)
                .onEnded { _ in drag = nil; guides = Guides() }
        )
        .onTapGesture(count: 2) { model.fullscreenPreview() }
        .onTapGesture(coordinateSpace: .local) { p in tap(p) }
    }

    // MARK: Hareket

    func hit(_ p: CGPoint, preferSelected: Bool) -> ClipBox? {
        let boxes = model.visibleBoxes(at: model.transport.time).filter { $0.contains(p) }
        if preferSelected, let s = boxes.first(where: { model.selection.contains($0.clip.id) }) { return s }
        // Tüm kareyi kaplayan videolar yalnızca seçiliyse sürüklenir (yanlışlıkla kaydırmayı önler).
        return boxes.first { !$0.coversFrame(W, H) || model.selection.contains($0.clip.id) }
    }

    func tap(_ v: CGPoint) {
        let p = toProject(v)
        if let b = hit(p, preferSelected: false), !b.coversFrame(W, H), !model.selection.contains(b.clip.id) {
            model.select(b.clip.id, extend: NSEvent.modifierFlags.contains(.shift))
            return
        }
        model.preview.togglePlay()
    }

    func changed(_ v: DragGesture.Value) {
        if drag == nil {
            var d = Drag()
            if let b = hit(toProject(v.startLocation), preferSelected: true) {
                if model.transport.playing { model.preview.pause() }
                if !model.selection.contains(b.clip.id) { model.select(b.clip.id, extend: false) }
                model.focusClip = b.clip.id
                d.id = b.clip.id; d.startCX = b.cx; d.startCY = b.cy; d.box = b
            }
            drag = d
        }
        guard let d = drag, let id = d.id, let b = d.box, let c = model.project.clip(id) else { return }
        var cx = d.startCX + v.translation.width * k
        var cy = d.startCY + v.translation.height * k
        var g = Guides()
        if NSEvent.modifierFlags.contains(.command) {
            snap(&cx, &cy, b, &g)
        }
        g.box = CGRect(x: cx - b.w / 2, y: cy - b.h / 2, width: b.w, height: b.h)
        guides = g
        let lt = model.transport.time - c.start
        let nx = (cx - b.ox) / W, ny = (cy - b.oy) / H
        model.setClip(id, "Konum", coalesce: "pvmove-\(id)") {
            $0.transform.x.set(nx, at: lt); $0.transform.y.set(ny, at: lt)
        }
    }

    /// ⌘: merkez çizgilerine mıknatıs; köşeye yakınsa iki kenar boşluğu eşitlenir; kenara çok yakınsa sıfırlanır.
    func snap(_ cx: inout Double, _ cy: inout Double, _ b: ClipBox, _ g: inout Guides) {
        let thr = 12 * k
        // Döndürülmüş klipte kenar boşlukları dönmüş kutunun dış sınırına göre hesaplanır.
        let a = b.rotation * .pi / 180
        let ew = abs(b.w * cos(a)) + abs(b.h * sin(a)), eh = abs(b.w * sin(a)) + abs(b.h * cos(a))
        if abs(cx - W / 2) < thr { cx = W / 2; g.vCenter = true }
        if abs(cy - H / 2) < thr { cy = H / 2; g.hCenter = true }
        let left = cx < W / 2, top = cy < H / 2
        var mh = left ? cx - ew / 2 : W - (cx + ew / 2)
        var mv = top ? cy - eh / 2 : H - (cy + eh / 2)
        let zoneH = W * 0.22, zoneV = H * 0.22
        if !g.vCenter && !g.hCenter && mh < zoneH && mv < zoneV && mh > -ew / 2 && mv > -eh / 2 {
            // Köşe: iki taraftaki boşluk eşit olsun.
            var m = (mh + mv) / 2
            if abs(m) < thr { m = 0 }
            mh = m; mv = m
            cx = left ? m + ew / 2 : W - m - ew / 2
            cy = top ? m + eh / 2 : H - m - eh / 2
            g.corner = (left, top, m)
        } else {
            if !g.vCenter && abs(mh) < thr { cx = left ? ew / 2 : W - ew / 2 }
            if !g.hCenter && abs(mv) < thr { cy = top ? eh / 2 : H - eh / 2 }
        }
    }

    // MARK: Çizim

    func selectionBox(_ b: ClipBox) -> some View {
        let c = toView(b.cx, b.cy)
        let w = b.w / k, h = b.h / k
        return ZStack {
            Rectangle().stroke(Color.white.opacity(0.9), lineWidth: 1)
            Rectangle().stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            ForEach(0..<4, id: \.self) { i in
                Rectangle().fill(Color.white).frame(width: 6, height: 6)
                    .overlay(Rectangle().stroke(Theme.accent, lineWidth: 1))
                    .position(x: i % 2 == 0 ? 0 : w, y: i < 2 ? 0 : h)
            }
        }
        .frame(width: max(1, w), height: max(1, h))
        .rotationEffect(.degrees(b.rotation))
        .position(c)
        .allowsHitTesting(false)
    }

    @ViewBuilder var guideLayer: some View {
        let col = Color(red: 1, green: 0.2, blue: 0.65)
        if guides.vCenter {
            Path { p in p.move(to: toView(W / 2, 0)); p.addLine(to: toView(W / 2, H)) }
                .stroke(col, style: StrokeStyle(lineWidth: 1, dash: [6, 4])).allowsHitTesting(false)
        }
        if guides.hCenter {
            Path { p in p.move(to: toView(0, H / 2)); p.addLine(to: toView(W, H / 2)) }
                .stroke(col, style: StrokeStyle(lineWidth: 1, dash: [6, 4])).allowsHitTesting(false)
        }
        if let cr = guides.corner, let r = guides.box {
            let m = cr.margin
            // Yatay boşluk çizgisi (kenardan kutuya), dikey boşluk çizgisi.
            let hy = r.midY, vx = r.midX
            let hx0 = cr.left ? 0 : W - m, hx1 = cr.left ? m : W
            let vy0 = cr.top ? 0 : H - m, vy1 = cr.top ? m : H
            Path { p in
                p.move(to: toView(hx0, hy)); p.addLine(to: toView(hx1, hy))
                p.move(to: toView(vx, vy0)); p.addLine(to: toView(vx, vy1))
            }.stroke(col, lineWidth: 1.5).allowsHitTesting(false)
            Text("\(Int(m.rounded())) px").font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(col, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                .position(toView((hx0 + hx1) / 2, hy - 9 * k)).allowsHitTesting(false)
            Text("\(Int(m.rounded())) px").font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(col, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                .position(toView(vx + 22 * k, (vy0 + vy1) / 2)).allowsHitTesting(false)
        }
    }
}
