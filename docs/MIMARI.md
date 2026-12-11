# Editai — Codec ve render mimarisi

Hedef makine: **Apple M4 Mac mini, 16 GB, macOS 26.6, Xcode 27.2 (macOS 27.2 SDK), Swift 6.4**.
Bu belgedeki donanım bilgileri bu Mac'te VideoToolbox'a doğrudan sorularak alındı (`VTCopyVideoEncoderList`, `VTIsHardwareDecodeSupported`), API bilgileri Xcode 27.2 SDK başlık dosyalarından doğrulandı.

## Karar özeti

| Katman | Seçim | Neden |
|---|---|---|
| Dil / arayüz | Swift 6 + SwiftUI (gerekirse AppKit) | Yerel, yalnızca arm64; Apple Silicon'da en hızlı yol |
| Zaman çizelgesi | `AVMutableComposition` | Kesme, bölme, hız, ses miksajı sistem tarafından, kare doğruluğunda |
| Efekt / yazı / renk | Özel `AVVideoCompositing` → Core Image, **Metal** üzerinde | GPU'da, sıfır kopya `CVPixelBuffer`/`IOSurface`; önizleme ile çıktı aynı kod |
| Önizleme | `AVPlayer` + aynı `videoComposition` | Ekranda gördüğün = dışa aktarılan (WYSIWYG) |
| Dışa aktarma | `AVAssetReader` → `AVAssetWriter`, VideoToolbox ayarları elle | `AVAssetExportSession` hazır ayarlarından çok daha fazla kontrol: bit derinliği, kalite, profil, HDR |
| Kodlayıcı | VideoToolbox, **donanım zorunlu** (`RequireHardwareAcceleratedVideoEncoder`) | M4 medya motoru: hızlı, CPU'yu boş bırakır, düşük ısı |
| İçe aktarma dışı biçimler | Homebrew ffmpeg 9.0.2 ile önceden dönüştürme | AVFoundation WebM/MKV/VP9 açamaz |

## Bu Mac'in medya motoru (ölçüldü)

**Donanım kodlama (encode):**
- H.264 (`avc1`) — HW
- HEVC (`hvc1`) — HW, 10-bit dahil
- HEVC + alfa kanalı (`muxa`) — HW
- ProRes 422 Proxy / LT / 422 / HQ, ProRes 4444 / 4444 XQ — **hepsi HW**
- JPEG — HW

**Donanım çözme (decode):** H.264, HEVC, **AV1**, ProRes 422/4444, **ProRes RAW**.
**Donanım yok:** AV1 kodlama (M4'te yok; Apple'ın M5 serisi teknik sayfaları da AV1'i yalnızca "decode" diye listeliyor), VP9 çözme.

## Dışa aktarma hazır ayarları

| Hazır ayar | Codec | Kap | Ses | Ne zaman |
|---|---|---|---|---|
| **En iyi (varsayılan)** | HEVC Main10, 10-bit 4:2:0, HW, `hvc1` etiketi | .mp4 / .mov | AAC-LC 48 kHz 320 kb/s | YouTube, Vimeo, Apple cihazları; H.264'ün yaklaşık yarı boyutunda aynı kalite |
| Uyumlu | H.264 High, 8-bit, HW | .mp4 | AAC-LC 48 kHz 256 kb/s | Eski cihazlar, bazı sosyal platformlar, WhatsApp |
| Usta kopya (master) | ProRes 422 HQ, HW | .mov | LPCM 24-bit 48 kHz | Başka programda renk düzeltme, arşiv, tekrar kodlama |
| Saydam | ProRes 4444 veya HEVC+alfa, HW | .mov | — | Alt yazı bantları, logo animasyonları, bindirmeler |
| HDR | HEVC Main10, BT.2020, HLG veya PQ, `HDRMetadataInsertionMode = Auto` | .mov / .mp4 | AAC 320 kb/s | HLG uygulandı (YouTube HDR hazır ayarları); PQ planlandı. Not: HLG'de VideoToolbox HighQuality sözlüğü -17691 veriyor, kullanılmaz |
| AV1 (isteğe bağlı) | SVT-AV1 (ffmpeg, **yazılım**) | .mp4 | Opus/AAC | Yalnızca istenirse; donanım olmadığı için yavaş |

### Kalite ayarı (VideoToolbox)
- **macOS 26 (bu Mac):** `kVTCompressionPreset_HighQuality` hazır ayarı + `kVTCompressionPropertyKey_Quality` (0–1). Sosyal medya için ortalama bit hızı yerine kalite tabanlı kodlama; dosya boyutu sahneye göre değişir, görüntü tutarlı kalır.
- **macOS 27 ve sonrası:** `kVTCompressionPropertyKey_ConstantQualityFactor` ve `kVTCompressionPreset_ConsistentQuality` (SDK'da `API_AVAILABLE(macos(27.0))`). Kod `#available(macOS 27, *)` ile bunları kullanır, 26'da yukarıdakine düşer.
- Platform sınırı gereken yerlerde (ör. belirli bir bit hızı tavanı) `AverageBitRate` + `DataRateLimits`.
- Akış dostu dosya: `AVAssetWriter.shouldOptimizeForNetworkUse = true` (moov atomu başta).

## Görüntü boru hattı

```
Kaynak dosya ──HW decode──▶ CVPixelBuffer (IOSurface, YUV 4:2:0, 8/10-bit)
        │
        ▼
AVMutableComposition (kes / böl / hız / sıra)
        │
        ▼
EditaiCompositor : AVVideoCompositing
   CIImage(cvPixelBuffer:) → filtreler → yazı katmanları → geçişler
   CIContext(mtlDevice:, workingFormat: RGBAh, workingColorSpace: extendedLinearDisplayP3)
        │  (render(to: CVPixelBuffer) — GPU'dan çıkmadan)
        ▼
├── AVPlayer önizleme (ekran)
└── AVAssetWriterInput ──HW encode──▶ HEVC / H.264 / ProRes
```

- Bileştirici yarı-kayan nokta (16-bit float) çalışma alanında işler: renk kaymaz, 10-bit/HDR kaynak kırpılmaz.
- Çıkış piksel biçimi: SDR 8-bit için `420YpCbCr8BiPlanarVideoRange`, 10-bit/HDR için `420YpCbCr10BiPlanarVideoRange` (x420), ProRes 4444 için `4444AYpCbCr16`.
- Renk etiketleri her zaman yazılır: SDR = BT.709 (birincil, aktarım, matris); HDR = BT.2020 + HLG veya PQ.
- Bileştirici `supportsHDRSourceFrames = true` ve `supportsWideColorSourceFrames = true` bildirir.

## Ses
- Miksaj `AVMutableAudioMix` ile (klip başına ses düzeyi, açılış/kapanış rampası).
- İç çalışma 48 kHz float; çıktı AAC-LC (dağıtım) veya 24-bit LPCM (ProRes master).

## Performans kuralları (16 GB M4 için)
- 4K gibi ağır kaynaklar için **vekil (proxy)**: arka planda 720p H.264 (AVAssetReader + AVAssetWriter, donanımda küçültme, sık anahtar kare) üretilir, önizleme vekil ile (`ProxySource.scale` ile küçültme payı düzeltilir), dışa aktarma asıl dosyayla.
- Ters çevirme: 0,5 sn'lik pencerelerle sondan başa çözülür, kareler kopyalanır (çözücü havuzu kilitlenmesin), HEVC'ye yazılır; ses PCM olarak ters çevrilip görüntüyle iç içe beslenir (1080p 3 sn → 0,7 sn; 4K → 1,9 sn).
- Kodlayıcı ve çözücü medya motorunda çalıştığı için CPU, arayüz ve ses için boş kalır; GPU yalnızca efektleri işler.
- Tek bir `CIContext` ve `MTLDevice` paylaşılır, `CVPixelBufferPool` kullanılır (kare başına bellek ayırma yok).

## Disk uyarıları
- ProRes çok yer kaplar: Apple'ın ProRes teknik belgesine göre 1080p30 ProRes 422 HQ ≈ 220 Mb/s (saatte ~100 GB), 4K ≈ 4 katı. Usta kopyaları yer açılınca ya da başka diske al.
- Proje exFAT bir diskteyse, exFAT dosyaların yanına `._` gizli dosyaları yazar; zararsızdır, `.gitignore` içinde.
- Xcode/SwiftPM derleme ara dosyaları dahili diskte tutulur (USB exFAT üzerinde derleme yavaş ve kırılgan olabilir).

## Biçim desteği (içe aktarma)
- Doğrudan: MOV, MP4, M4V; H.264, HEVC, ProRes, ProRes RAW, AV1 (MP4 içinde); görseller (HEIC, JPEG, PNG); ses (AAC, MP3, WAV, AIFF, ALAC).
- ffmpeg ile önce dönüştürülür: WebM, MKV, VP9, AVI ve diğerleri → HEVC 10-bit veya ProRes vekil.

## Kaynaklar
- Bu Mac'te: `VTCopyVideoEncoderList`, `VTIsHardwareDecodeSupported`, Xcode 27.2 SDK `VTCompressionProperties.h`, `AVFoundation` başlıkları.
- [What's new in VideoToolbox — macOS 27 SDK](https://miniswift.run/whats-new/videotoolbox/)
- [What's new in AVFoundation — macOS 27 SDK](https://miniswift.run/whats-new/avfoundation/)
- [macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes)
- [VideoToolbox compression properties](https://developer.apple.com/documentation/videotoolbox/compression-properties)
- [Incorporating HDR video with Dolby Vision into your apps (Apple, PDF)](https://developer.Apple.com/av-foundation/Incorporating-HDR-video-with-Dolby-Vision-into-your-apps.pdf)
- [MacBook Pro (14-inch, M5) teknik özellikler](https://support.apple.com/en-us/125405), [M5 Pro / M5 Max](https://support.apple.com/en-us/126318)

## Uygulama katmanı (v1.0 durumu)
- Zaman çizelgesi: her V/A izi `AVMutableComposition` içinde bir veya daha fazla alt ize açılır (geçiş tutamakları üst üste bindiğinde ayrı alt iz). Önizleme `AVPlayer` + özel Metal bileştirici; yalnızca parametre değişince (efekt, yazı, renk) kompozisyon yeniden kurulmaz, kare anında yeniden çizilir.
- Ölçülen dışa aktarma hızları (M4, 20 sn 1080p30 demo, 3 klip + yazı + ayar katmanı): H.264 6,7×, HEVC 10-bit 6,7×, ProRes 422 HQ 15,3× gerçek zaman; tümü donanım kodlayıcıyla.
- H.264 donanım kodlayıcısında `kVTCompressionPreset_HighQuality` sözlüğü oturumu bozduğu için (-17691) yalnızca HEVC'de kullanılır.
- Ses: Apple AAC kodlayıcısı 48 kHz stereo için en fazla 320 kb/sn yazar; YouTube'un önerdiği 384 kb/sn yerine 320 kullanılır (`AudioLimits`). 0 dB üstü kazanç: AVAudioMix 1.0 ile sınırlı olduğundan her alt ize `MTAudioProcessingTap` ile sabit yükseltme (izdeki en yüksek kazanç) uygulanır, rampalar o orana bölünür (+9 dB testte tam +9,0 dB).
- Sessizlik kaldırma: 16 kHz mono RMS, 10 ms pencere (`MediaProbe.loudness`); otomatik eşik = en sessiz %10'luk dilim + 10 dB.
