import Foundation
import EditaiCore

let eps = 1e-6

extension Clip {
    /// Tüm anahtar karelerini kaydırır (klip yerel zamanı değişince).
    mutating func shiftKeys(_ dt: Double) {
        guard dt != 0 else { return }
        transform.x.shift(by: dt); transform.y.shift(by: dt); transform.scale.shift(by: dt); transform.rotation.shift(by: dt)
        transform.opacity.shift(by: dt); transform.cropL.shift(by: dt); transform.cropR.shift(by: dt); transform.cropT.shift(by: dt); transform.cropB.shift(by: dt)
        volumeDB.shift(by: dt)
        for i in effects.indices { for k in Array(effects[i].params.keys) { effects[i].params[k]!.shift(by: dt) }; effects[i].opacity?.shift(by: dt) }
    }
    /// Başlangıcı `t` anına taşır; kaynak içerik yerinde kalır (baştan kırpma/uzatma).
    mutating func trimHead(to t: Double) {
        let dt = t - start
        inPoint += dt * speed
        start = t
        shiftKeys(-dt)
    }
    /// Bitişi `t` anına taşır.
    mutating func trimTail(to t: Double) { outPoint = inPoint + (t - start) * speed }

    /// Baştan en fazla ne kadar uzatılabilir / sondan.
    var maxHeadExtend: Double { kind == .video || kind == .audio ? (sourceDuration > 0 ? inPoint / speed : 0) : start }
    var maxTailExtend: Double { kind == .video || kind == .audio ? (sourceDuration > 0 ? max(0, sourceDuration - outPoint) / speed : 0) : 36000 }

    func copyWithNewID() -> Clip { var c = self; c.id = UUID(); for i in c.effects.indices { c.effects[i].id = UUID() }; return c }
}

extension Project {
    func trackCount(_ k: TrackKind) -> Int { tracks(k).count }

    mutating func ensureTrack(_ k: TrackKind, _ index: Int) {
        while tracks(k).count <= index {
            let n = tracks(k).count + 1
            withTracks(k) { $0.append(Track(kind: k, name: (k == .video ? "V" : "A") + "\(n)")) }
        }
    }

    func clipsOverlapping(_ k: TrackKind, _ ti: Int, _ a: Double, _ b: Double, except: Set<UUID> = []) -> [Clip] {
        guard ti < tracks(k).count else { return [] }
        return tracks(k)[ti].clips.filter { !except.contains($0.id) && $0.start < b - eps && $0.end > a + eps }
    }

    /// İlk boş (ve kilitsiz) iz; yoksa nil.
    func freeTrack(_ k: TrackKind, from: Int = 0, _ a: Double, _ b: Double) -> Int? {
        let ts = tracks(k)
        guard from < ts.count else { return nil }
        for i in from..<ts.count where !ts[i].locked && clipsOverlapping(k, i, a, b).isEmpty { return i }
        return nil
    }

    /// Bir izde [a, b) aralığını boşaltır (üzerine yazma). Kenardaki klipler kırpılır, ortadakiler bölünür.
    mutating func clearRange(_ k: TrackKind, _ ti: Int, _ a: Double, _ b: Double, except: Set<UUID> = []) {
        guard ti < tracks(k).count, b > a + eps else { return }
        let slop = 0.5 / max(1, fps)
        withTracks(k) { ts in
            var out: [Clip] = []
            for c in ts[ti].clips {
                if except.contains(c.id) || c.end <= a + slop || c.start >= b - slop { out.append(c); continue }
                // Aralığın dışında kalan anlamlı (yarım kareden uzun) parça var mı? Kayan nokta farkı yüzünden
                // sıfır uzunlukta "kırıntı" klip bırakmamak için katı karşılaştırma yerine pay kullan.
                let keepHead = c.start < a - slop, keepTail = c.end > b + slop
                if !keepHead && !keepTail { continue }
                if keepHead && keepTail {
                    var l = c; l.trimTail(to: a); l.transitionOut = nil
                    var r = c; r.id = UUID(); r.trimHead(to: b); r.transitionIn = nil
                    out += [l, r]
                } else if keepHead {
                    var l = c; l.trimTail(to: a); l.transitionOut = nil; out.append(l)
                } else {
                    var r = c; r.trimHead(to: b); r.transitionIn = nil; out.append(r)
                }
            }
            ts[ti].clips = out.sorted { $0.start < $1.start }
        }
    }

    /// Klibi t anında böler; sağ parçanın kimliğini döndürür.
    @discardableResult
    mutating func split(_ id: UUID, at t: Double, newLink: UUID?) -> UUID? {
        guard let l = location(of: id) else { return nil }
        var c = tracks(l.kind)[l.track].clips[l.index]
        guard t > c.start + 1e-4, t < c.end - 1e-4 else { return nil }
        var r = c.copyWithNewID(); r.trimHead(to: t); r.transitionIn = nil; r.linkID = c.linkID == nil ? nil : newLink
        c.trimTail(to: t); c.transitionOut = nil
        let rr = r, cc = c
        withTracks(l.kind) { $0[l.track].clips[l.index] = cc; $0[l.track].clips.insert(rr, at: l.index + 1) }
        return r.id
    }

    /// Verilen klipleri (bağlantılı eşleriyle birlikte tutarlı biçimde) t anında böler.
    mutating func split(ids: [UUID], at t: Double) -> Int {
        var linkMap: [UUID: UUID] = [:]
        var n = 0
        for id in ids {
            guard let c = clip(id) else { continue }
            var nl: UUID? = nil
            if let lk = c.linkID { nl = linkMap[lk] ?? UUID(); linkMap[lk] = nl }
            if split(id, at: t, newLink: nl) != nil { n += 1 }
        }
        return n
    }

    /// Tüm kilitsiz izlerde [a, b) aralığını siler ve sonrasını sola kaydırır (dalga silme).
    mutating func rippleRemove(_ a: Double, _ b: Double) {
        let d = b - a
        guard d > eps else { return }
        for k in [TrackKind.video, .audio] {
            for ti in tracks(k).indices where !tracks(k)[ti].locked {
                clearRange(k, ti, a, b)
                withTracks(k) { ts in for i in ts[ti].clips.indices where ts[ti].clips[i].start >= b - 1e-4 { ts[ti].clips[i].start -= d } }
            }
        }
        markers.removeAll { $0.t >= a && $0.t < b }
        for i in markers.indices where markers[i].t >= b { markers[i].t -= d }
    }

    /// Tüm kilitsiz izleri t anında açar ve sonrasını d kadar sağa iter (araya ekleme).
    mutating func rippleInsert(at t: Double, _ d: Double) {
        var linkMap: [UUID: UUID] = [:]   // bağlı görüntü+ses parçaları bölününce yeni parçalar da birbirine bağlı kalsın
        for k in [TrackKind.video, .audio] {
            for ti in tracks(k).indices where !tracks(k)[ti].locked {
                for c in tracks(k)[ti].clips where c.start < t - eps && c.end > t + eps {
                    let nl = c.linkID.map { lk -> UUID in let n = linkMap[lk] ?? UUID(); linkMap[lk] = n; return n }
                    split(c.id, at: t, newLink: nl)
                }
                withTracks(k) { ts in for i in ts[ti].clips.indices where ts[ti].clips[i].start >= t - 1e-4 { ts[ti].clips[i].start += d } }
            }
        }
        for i in markers.indices where markers[i].t >= t { markers[i].t += d }
    }

    /// Klipleri yerleştirir: üzerine yazarak ya da araya ekleyerek.
    mutating func place(_ items: [(TrackKind, Int, Clip)], insert: Bool) {
        guard let t0 = items.map({ $0.2.start }).min() else { return }
        if insert {
            let d = (items.map { $0.2.end }.max() ?? t0) - t0
            rippleInsert(at: t0, d)
        }
        for (k, ti, c) in items {
            ensureTrack(k, ti)
            if !insert { clearRange(k, ti, c.start, c.end) }
            withTracks(k) { $0[ti].clips.append(c); $0[ti].sortClips() }
        }
    }

    mutating func remove(ids: Set<UUID>) {
        for k in [TrackKind.video, .audio] { withTracks(k) { ts in for i in ts.indices { ts[i].clips.removeAll { ids.contains($0.id) } } } }
    }

    /// Seçili klipleri siler; her izde arkadan gelenleri boşluğu kapatacak kadar kaydırır.
    mutating func rippleDelete(ids: Set<UUID>) {
        var ranges: [(TrackKind, Int, Double, Double)] = []
        for id in ids { if let l = location(of: id), let c = clip(id) { ranges.append((l.kind, l.track, c.start, c.end)) } }
        remove(ids: ids)
        // Sondan başa doğru kaydır ki önceki kaydırmalar sonrakileri bozmasın.
        for (k, ti, a, b) in ranges.sorted(by: { $0.2 > $1.2 }) {
            let d = b - a
            withTracks(k) { ts in for i in ts[ti].clips.indices where ts[ti].clips[i].start >= b - 1e-4 { ts[ti].clips[i].start -= d } }
        }
    }

    /// Bir izdeki tüm boşlukları kapatır.
    mutating func closeGaps(_ k: TrackKind, _ ti: Int) {
        withTracks(k) { ts in
            var t = 0.0
            for i in ts[ti].clips.indices { ts[ti].clips[i].start = t; t = ts[ti].clips[i].end }
        }
    }

    /// Klip başlangıç/bitişleri ve oynatma kafası için yakalama noktaları.
    func snapPoints(except: Set<UUID>) -> [Double] {
        var s: [Double] = [0]
        for c in allClips where !except.contains(c.id) { s.append(c.start); s.append(c.end) }
        s += markers.map(\.t)
        if let i = inPoint { s.append(i) }
        if let o = outPoint { s.append(o) }
        return s
    }

    func frameSnap(_ t: Double) -> Double { (t * fps).rounded() / fps }

    /// Kilitli olup (önce de kilitli olan) içeriği değişen ilk izin adı: kilitli iz hiçbir işlemle değişmemeli.
    func lockViolation(from old: Project) -> String? {
        for k in [TrackKind.video, .audio] {
            for nt in tracks(k) where nt.locked {
                if let ot = old.tracks(k).first(where: { $0.id == nt.id }), ot.locked, ot.clips != nt.clips { return nt.name }
            }
        }
        return nil
    }

    /// Yarım kareden kısa (görünmez) klipleri siler; bunlar önizleme/render kurulumunu bozar.
    @discardableResult
    mutating func removeSlivers(includeLocked: Bool = false) -> Int {
        let minDur = 0.5 / max(1, fps)
        var n = 0
        for k in [TrackKind.video, .audio] {
            withTracks(k) { ts in
                for i in ts.indices where includeLocked || !ts[i].locked {
                    let before = ts[i].clips.count
                    ts[i].clips.removeAll { $0.duration < minDur }
                    n += before - ts[i].clips.count
                }
            }
        }
        return n
    }
}

extension Track {
    var isEmpty: Bool { clips.isEmpty }
}
