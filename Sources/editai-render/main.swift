import Foundation
import AVFoundation
import CoreImage
import EditaiCore

// Arayüzsüz render aracı: boru hattını test etmek ve toplu dışa aktarma için.
// Kullanım:
//   editai-render --probe
//   editai-render --presets
//   editai-render [--preset yt1080] [--demo] [--range 1:4] [--frame 2.5 --png kare.png] --out cikti.mp4 girdi1.mov [girdi2.jpg muzik.mp3 ...]

let args = Array(CommandLine.arguments.dropFirst())
func arg(_ k: String) -> String? { if let i = args.firstIndex(of: k), i + 1 < args.count { return args[i + 1] }; return nil }
let valued: Set<String> = ["--gain", "--loud", "--reverse", "--proxy", "--preset", "--out", "--range", "--frame", "--png", "--fonts", "--size", "--lutsheet", "--at", "--cubes", "--open"]
var inputs: [URL] = []
var skip = false
for (i, a) in args.enumerated() {
    if skip { skip = false; continue }
    if valued.contains(a) { skip = true; continue }
    if a.hasPrefix("--") { continue }
    _ = i
    inputs.append(URL(fileURLWithPath: a))
}

if args.contains("--probe") {
    let c = CodecCapabilities.probe()
    print("Donanım kodlayıcılar: \(c.hardwareEncoders.joined(separator: ", "))")
    print("Donanım çözücüler:   \(c.hardwareDecoders.joined(separator: ", "))")
    exit(0)
}
if let f = arg("--silence") {
    let l = await MediaProbe.loudness(URL(fileURLWithPath: f), rate: 100)
    var runs: [String] = []; var st: Int?
    for (i, v) in l.enumerated() { if v < -40 { if st == nil { st = i } } else if let s0 = st { if i - s0 >= 40 { runs.append(String(format: "%.2f–%.2f", Double(s0) / 100, Double(i) / 100)) }; st = nil } }
    if let s0 = st, l.count - s0 >= 40 { runs.append(String(format: "%.2f–%.2f", Double(s0) / 100, Double(l.count) / 100)) }
    print("Örnek: \(l.count), sessiz aralıklar (< -40 dB, ≥0.4 sn): \(runs.joined(separator: ", "))")
    exit(0)
}
if let f = arg("--loud") {
    let l = await MediaProbe.loudness(URL(fileURLWithPath: f), rate: 100).filter { $0 > -90 }
    let lin = l.map { pow(10, Double($0) / 20) }
    let rms = 20 * log10(max(1e-9, (lin.map { $0 * $0 }.reduce(0, +) / Double(max(1, lin.count))).squareRoot()))
    print(String(format: "Ortalama RMS: %.1f dB, en yüksek pencere: %.1f dB", rms, l.max() ?? -99))
    exit(0)
}
if let f = arg("--reverse"), let r = arg("--range")?.split(separator: ":").compactMap({ Double($0) }), r.count == 2 {
    let t0 = Date()
    let u = try await Reverser.reverse(URL(fileURLWithPath: f), from: r[0], to: r[1]) { _ in }
    let info = try await MediaProbe.probe(u)
    print(String(format: "Ters dosya: %@ — %.2f sn, %@, %.1f sn sürdü", u.path, info.duration, info.summary, Date().timeIntervalSince(t0)))
    exit(0)
}
// LUT kontrol sayfası: girdinin bir karesine 15 sinematik LUT'u uygular ve 4×4 ızgara PNG yazar.
if let out = arg("--lutsheet"), let src = inputs.first {
    var base: CIImage
    if ["jpg", "jpeg", "png", "heic", "tif", "tiff"].contains(src.pathExtension.lowercased()) { base = CIImage(contentsOf: src)! }
    else {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: src)); gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        base = CIImage(cgImage: try await gen.image(at: CMTime(seconds: Double(arg("--at") ?? "1") ?? 1, preferredTimescale: 600)).image)
    }
    let sc = 480 / base.extent.width
    base = base.transformed(by: .init(scaleX: sc, y: sc)); base = base.transformed(by: .init(translationX: -base.extent.minX, y: -base.extent.minY))
    let w = base.extent.width, h = base.extent.height
    let tiles = [("Orijinal", base)] + CineLUTs.looks.map { ($0.name, CineLUTs.apply($0, to: base, amount: 1)) }
    var sheet = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w * 4, height: h * 4))
    for (i, (_, img)) in tiles.enumerated() {
        let x = CGFloat(i % 4) * w, y = CGFloat(3 - i / 4) * h
        sheet = img.cropped(to: base.extent).transformed(by: .init(translationX: x, y: y)).composited(over: sheet)
    }
    let ctx = CIContext()
    try ctx.writePNGRepresentation(of: sheet, to: URL(fileURLWithPath: out), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    print("LUT sayfası: \(out) — sıra: " + tiles.map(\.0).joined(separator: " | "))
    exit(0)
}
if let dir = arg("--cubes") {
    let d = URL(fileURLWithPath: dir); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    for lk in CineLUTs.looks { try CineLUTs.cubeText(lk).write(to: d.appendingPathComponent("\(lk.id).cube"), atomically: true, encoding: .utf8) }
    print("\(CineLUTs.looks.count) .cube yazıldı: \(dir)"); exit(0)
}
if let f = arg("--fonts") { print("Yazı tipleri: \(FontLibrary.registerFonts(in: URL(fileURLWithPath: f)).count) aile") }

var p = Project()
if let s = arg("--size"), case let parts = s.split(separator: "x").compactMap({ Int($0) }), parts.count == 2 { p.width = parts[0]; p.height = parts[1] }

if args.contains("--presets") {
    for pr in ExportPresets.all(for: p) { print("\(pr.id.padding(toLength: 12, withPad: " ", startingAt: 0)) \(pr.name) — \(pr.detail)") }
    exit(0)
}

// Kayıtlı .editai projesini aç (kurulum ve render testleri için).
if let f = arg("--open") {
    struct PF: Decodable { var project: Project }
    p = try JSONDecoder().decode(PF.self, from: Data(contentsOf: URL(fileURLWithPath: f))).project
    print("Proje açıldı: \(p.videoTracks.map(\.clips.count)) video, \(p.audioTracks.map(\.clips.count)) ses klibi, \(String(format: "%.2f", p.duration)) sn")
}

var cursor = 0.0
var prevVideo: UUID?
for url in inputs {
    let info = try await MediaProbe.probe(url)
    print("• \(info.name): \(info.kind.rawValue) \(String(format: "%.2f", info.duration)) sn \(info.summary)\(info.hasAudio ? " + ses" : "")")
    switch info.kind {
    case .video:
        let link = UUID()
        var v = Clip(kind: .video, name: info.name, mediaURL: url, start: cursor, duration: info.duration, sourceDuration: info.duration)
        v.linkID = link
        if args.contains("--demo") {
            v.inPoint = min(0.5, info.duration * 0.1); v.outPoint = info.duration - min(0.5, info.duration * 0.1)
            if prevVideo != nil { v.transitionIn = TransitionSpec(.dissolve, 0.8) }
            v.effects = [EffectRegistry.make("basic"), EffectRegistry.make("vignette")]
            v.effects[0].params["saturation"] = Anim(120); v.effects[0].params["contrast"] = Anim(15)
        }
        p.videoTracks[0].clips.append(v)
        if info.hasAudio {
            var a = Clip(kind: .audio, name: info.name, mediaURL: url, start: cursor, duration: info.duration, sourceDuration: info.duration)
            a.inPoint = v.inPoint; a.outPoint = v.outPoint; a.linkID = link
            p.audioTracks[0].clips.append(a)
        }
        cursor = v.end; prevVideo = v.id
    case .image:
        var c = Clip(kind: .image, name: info.name, mediaURL: url, start: cursor, duration: 4)
        c.transform.fit = .fill; c.transform.scale = Anim(1); c.transform.scale.keys = [Keyframe(t: 0, v: 1), Keyframe(t: 4, v: 1.12)]
        if args.contains("--demo") && prevVideo != nil { c.transitionIn = TransitionSpec(.pushLeft, 0.8) }
        p.videoTracks[0].clips.append(c); cursor = c.end; prevVideo = c.id
    case .audio:
        var a = Clip(kind: .audio, name: info.name, mediaURL: url, start: 0, duration: info.duration, sourceDuration: info.duration)
        a.volumeDB = Anim(-8); a.audioFadeOut = 2
        p.audioTracks[1].clips.append(a)
    }
}
if args.contains("--demo") || (inputs.isEmpty && arg("--open") == nil) {
    let dur = max(cursor, 6)
    if inputs.isEmpty {
        var c = Clip(kind: .color, name: "Renk", start: 0, duration: dur); c.color1 = RGBA(0.1, 0.12, 0.4); c.color2 = RGBA(0.9, 0.3, 0.4)
        p.videoTracks[0].clips.append(c)
    }
    var t = Clip(kind: .text, name: "Başlık", start: 0.3, duration: min(4, dur - 0.3))
    var st = TextStyle(text: "Editai\nM4 medya motoru"); st.font = "Montserrat-ExtraBold"; st.size = 0.09; st.animIn = .pop; st.box = true
    t.text = st; t.transform.y = Anim(0.78)
    p.videoTracks[1].clips.append(t)
    var adj = Clip(kind: .adjustment, name: "Ayar katmanı", start: 0, duration: dur)
    adj.effects = [EffectRegistry.make("grain"), EffectRegistry.make("letterbox")]
    p.videoTracks[2].clips.append(adj)
}

if let g = arg("--gain").flatMap(Double.init) { for i in p.audioTracks.indices { for j in p.audioTracks[i].clips.indices { p.audioTracks[i].clips[j].volumeDB = Anim(g) } } }
if args.contains("--hdr") { for i in p.videoTracks.indices { p.videoTracks[i].clips.removeAll { $0.kind == .adjustment } } }
print("Sekans: \(p.width)×\(p.height) · \(String(format: "%.2f", p.duration)) sn · \(p.videoTracks.map(\.clips.count)) video, \(p.audioTracks.map(\.clips.count)) ses klibi")

if let ft = arg("--frame").flatMap(Double.init), let png = arg("--png") {
    let b = try await CompositionBuilder.build(p)
    let gen = AVAssetImageGenerator(asset: b.composition)
    gen.videoComposition = b.videoComposition
    gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
    let img = try await gen.image(at: CMTime(seconds: ft, preferredTimescale: 600)).image
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: png) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
    print("Kare kaydedildi: \(png) (\(img.width)×\(img.height))")
    if arg("--out") == nil { exit(0) }
}

guard let out = arg("--out") else { print("--out gerekli"); exit(1) }
let presetID = arg("--preset") ?? "yt1080"
guard let preset = ExportPresets.all(for: p).first(where: { $0.id == presetID }) else { print("Hazır ayar yok: \(presetID)"); exit(1) }
var settings = preset.settings
if let r = arg("--range")?.split(separator: ":").compactMap({ Double($0) }), r.count == 2 { settings.rangeStart = r[0]; settings.rangeEnd = r[1] }
print("Hazır ayar: \(preset.name) — \(settings.codec.title) \(settings.width)×\(settings.height)")
let engine = ExportEngine()
let result = try await engine.export(project: p, settings: settings, to: URL(fileURLWithPath: out)) { pr in
    FileHandle.standardError.write("\r  %\(Int(pr * 100))   ".data(using: .utf8)!)
}
print("")
for l in result.log { print("  \(l)") }
print(String(format: "Bitti: %.2f sn içinde %.2f sn video (%.1f× gerçek zaman), %.2f MB, %@", result.seconds, result.mediaDuration, result.realtimeFactor, Double(result.fileSize) / 1_048_576, result.hardware ? "donanım" : "yazılım"))
