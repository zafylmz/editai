import Foundation
import EditaiCore

extension EditorModel {
    /// Klibi (ve bağlı eşini) tersten oynayan bir kopyayla değiştirir; tekrar çağrılınca özgün kaynağa döner.
    func reverseClip(_ id: UUID) {
        guard let c = project.clip(id), c.hasSource, let src = c.mediaURL else { flash("Ters çevirmek için video ya da ses klibi seçin"); return }
        let group = linked([id]).compactMap { project.clip($0) }.filter { $0.hasSource && ($0.mediaURL == src || $0.reversedFrom != nil) }

        if c.reversedFrom != nil {
            edit("Ters çevirmeyi kaldır") { p in
                for g in group {
                    guard let info = g.reversedFrom else { continue }
                    p.update(g.id) { cl in
                        let i = info.outPoint - cl.outPoint, o = info.outPoint - cl.inPoint
                        cl.mediaURL = info.url; cl.inPoint = max(0, i); cl.outPoint = min(info.sourceDuration, o)
                        cl.sourceDuration = info.sourceDuration; cl.reversedFrom = nil
                    }
                }
            }
            return
        }

        let a = c.inPoint, b = c.outPoint
        guard b - a > 0.05 else { return }
        var task = BackgroundTask(title: "Ters çevriliyor: \(c.name)")
        let tid = task.id
        task.progress = 0
        tasks.append(task)
        Task {
            do {
                let out = try await Reverser.reverse(src, from: a, to: b) { pr in
                    Task { @MainActor in
                        let m = EditorModel.shared
                        if let i = m.tasks.firstIndex(where: { $0.id == tid }) { m.tasks[i].progress = pr }
                    }
                }
                tasks.removeAll { $0.id == tid }
                edit("Ters çevir") { p in
                    for g in group where p.clip(g.id) != nil {
                        p.update(g.id) { cl in
                            cl.reversedFrom = ReverseInfo(url: src, inPoint: a, outPoint: b, sourceDuration: cl.sourceDuration)
                            cl.mediaURL = out; cl.inPoint = 0; cl.outPoint = b - a; cl.sourceDuration = b - a
                        }
                    }
                }
                flash("Ters çevrildi: \(c.name)")
            } catch {
                tasks.removeAll { $0.id == tid }
                flash("Ters çevrilemedi: \(error.localizedDescription)")
            }
        }
    }
}
