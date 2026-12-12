# Editai

Apple Silicon Mac'ler için yerel (Swift + AVFoundation + Metal) video düzenleme programı. macOS 26+.

> Bu program, hiç kod bilmeyen bir video kurgucusunun isteklerini Claude Code'a yazdırarak yapıldı.
> **Hatalar hâlâ var**; gördükçe düzeltiliyor. Bulduğunuz hatayı *Issues* bölümüne yazabilirsiniz.

## Kurulum
[Releases](../../releases/latest) sayfasından en son `Editai-x.y.z.dmg` dosyasını indirin, açın, Editai'yi Uygulamalar klasörüne sürükleyin.
İlk açılışta "doğrulanamadı" uyarısı çıkarsa: Sistem Ayarları › Gizlilik ve Güvenlik › **Yine de Aç**.
(Herkese uyarısız dağıtım için Developer ID + notarization gerekir — aşağıya bakın.)

## Çalışma alanı
- Sağda tam yükseklik **önizleme**, solda üstte paneller, altta pencerenin **yarısını kaplayan zaman çizelgesi** (varsayılan).
- Tüm bölücüler sürüklenir. Her panel (Program önizlemesi ve zaman çizelgesi dahil) **başlığından tutulup** başka bir panelin üzerine sürüklenir: hedefte sol/sağ/üst/alt/orta bırakma bölgeleri ve yerleşeceği alanın önizlemesi görünür; ortaya bırakınca sekme olur. Düzen kaydedilir; *Düzen › Varsayılan düzene dön*.
- **Önizlemeyi ayır** (⇧⌘P): önizleme ayrı pencereye çıkar, başka monitöre sürükleyip tam ekran (⇧⌘F) yapılabilir; ana pencerede zaman çizelgesi tüm genişliği kullanır.
- Önizleme kalitesi: Tam, 1/2, 1/4, 1/8, Otomatik (4K'da 1/2). Render her zaman tam kalitededir.
- **Proxy**: 1080p üstü videolar için arka planda 720p H.264 önizleme kopyası üretilir (medya kutusunda ilerleme ve **P** rozeti; sağ tık › Proxy oluştur/sil). Önizleme kalite menüsünden açılıp kapanır; render özgün dosyadan yapılır.
- Önizlemede yazı ve görselleri **sürükleyerek taşıma**; ⌘ basılıyken merkez çizgilerine mıknatıs, köşeye yakınken iki kenar boşluğu eşitlenir (px kılavuzlarıyla).
- **Skoplar** paneli: Luma dalga formu, RGB parade, vektörskop, histogram.

## Zaman çizelgesi
- Ayrı video (V1, V2, V3…) ve ses (A1, A2, A3…) izleri; iz ekle/sil, gizle, kilitle, sessiz, solo. Kilitli izin içeriği hiçbir işlemle değişmez (kesme, taşıma, efekt, Efekt Kontrolleri).
- Sürükle-bırak, kırpma (kenarlar), ⌘ ile dalga kırpma, ⌥ ile çoğaltarak taşıma, mıknatıs, bağlantılı görüntü/ses, seçim dörtgeni, jilet aracı.
- Oynatma kafasını veya klibi kenara çekince zaman çizelgesi otomatik kayar.
- I / O ile giriş–çıkış aralığı → **yalnızca o aralığı render al** (⇧⌘E).
- **Konuşulmayan kısımları kaldır** (⌥S veya klipte sağ tık): sesi analiz eder, eşik/en kısa sessizlik/pay ayarlarıyla sessiz bölümleri kesip boşlukları kapatır.
- **Geçişler** iki klibin arasına bırakılınca kesmenin ortasına oturur; kenarlarından çekerek süresi ayarlanır (sağ tık: tür, süre, kaldır).
- **Otomatik altyazı** (klipte sağ tık): konuşma cihaz üzerinde yazıya dökülür, satırlara bölünüp en üstte "Altyazı" izine yazı klibi olarak eklenir.
- **Ters çevir** (klipte sağ tık): klip geriye oynayan bir kopyayla değiştirilir; tekrar seçince geri alınır.
- **BİP sesi** (Efektler › Ses): ses izine bırakınca alttaki sesi bölerek yerleşir, iki kenarından uzatılır.
- Finder'dan bırakılan dosyalar yüklenirken zaman çizelgesinde yer tutucu; küçük resim/dalga formu/proxy hazırlanırken klip üzerinde gösterge.
- Ses düzeyi −60…**+20 dB** (0 dB üstü kazanç).

## Varsayılan kısayollar (hepsi *Ayarlar › Klavye kısayolları*'ndan değiştirilebilir)
| Tuş | Komut | Tuş | Komut |
|---|---|---|---|
| C | Oynatma kafasında kes | Q | Önceki kesmeye kadar sil, boşluğu kapat |
| W | Sonraki kesmeye kadar sil, boşluğu kapat | ⇧⌫ | Sil ve boşluğu kapat |
| Boşluk | Oynat/duraklat | J / K / L | Geri / dur / ileri (tekrar: hızlandır) |
| ← / → | 1 kare | ↑ / ↓ | Önceki/sonraki kesme |
| I / O | Giriş / çıkış | ⌥X | Giriş/çıkışı temizle |
| V / B | Seçim / jilet aracı | S | Mıknatıs |
| M | İşaretçi | T | Yazı ekle |
| , / . | Araya ekle / üzerine yaz | ⌥← / ⌥→ | Klibi 1 kare kaydır |
| = / - / \ | Yakınlaştır / uzaklaştır / sığdır | ` | Önizlemeyi büyüt |
| ⌘Z / ⇧⌘Z | Geri al / yinele | ⌘E | Dışa aktar |

## Efektler ve yazı
- 60+ video efekti (renk düzeltme, eğriler, HSL, LUT (.cube), bulanıklık, keskinlik, stilize, ışık sızıntısı, kenar, glitch, VHS, chroma/luma key, maske, AI kişi ayırma, yüz bulanıklaştırma…), 18 geçiş, ayar katmanı, renk/degrade üreteci.
- Tüm sayısal parametreler anahtar kare ile canlandırılabilir (kronometre simgesi). Değere **tek tıklayınca** yazılabilir, sürükleyince değişir; her satırda **varsayılana döndür** düğmesi var.
- Her efektin kendi **opaklığı** (uygulanma oranı) ayarlanabilir.
- **15 sinematik LUT** (Efektler › Sinematik LUT'lar): Teal & Orange, Bleach Bypass, baskı filmi (2383 tarzı), Eterna, Kodachrome, 800T gece neon, Matrix yeşili, Neo-noir, Western, pastel, Amerikan gecesi, İskandinav kışı, altın saat, 70'ler, moody. Yoğunluk ayarlanır; her biri **.cube olarak kaydedilip** başka programlarda kullanılabilir. Rec.709 görüntü içindir (log çekimde önce kameranın kendi LUT'unu uygulayın).
- **Kendi LUT'larım**: .cube dosyalarını kitaplığa ekleyin (örn. DJI D-Log M → Rec.709), listeden sürükleyip kullanın.
- **Ayar katmanı**: LUT'u/efekti boş bir V izine bırakınca altındaki kesilmiş parçaların hepsini kaplayan bir ayar katmanı oluşur; ya da parçaları seçip sağ tık › *Üstüne ayar katmanı ekle*.
- Uygulamayla birlikte 50 popüler Google Fonts ailesi (Inter, Montserrat, Poppins, Roboto, Bebas Neue, Anton, Playfair Display…) + yazı şablonları ve giriş/çıkış animasyonları.

## Render
YouTube önerilen bit hızları (2160p 45/68, 1440p 16/24, 1080p 8/12, 720p 5/7,5 Mb/sn — 24-30/48-60 fps), **YouTube HDR** (HEVC 10-bit · HLG · BT.2020; 2160p 56/85, 1440p 20/30, 1080p 10/15, 720p 6,5/9,5 Mb/sn), HEVC 10-bit, sosyal medya (9:16, 1:1, 4:5), ProRes 422/HQ/4444. Donanım kodlayıcı, arka planda; render kuyruğu panelinden izlenir.

## Geliştirme
```bash
swift build -c release --product Editai --scratch-path ~/Library/Caches/Editai/build
./scripts/build-app.sh          # Editai.app + dist/Editai-<sürüm>.dmg
```
Herkese dağıtım: `EDITAI_SIGN_ID="Developer ID Application: …" EDITAI_NOTARY_PROFILE=… ./scripts/build-app.sh`
(Önce Xcode › Settings › Accounts'tan Developer ID Application sertifikası oluşturun ve `xcrun notarytool store-credentials` ile profil kaydedin.)

Mimari ve kodek notları: `docs/MIMARI.md`.

## Yol haritası
Çoklu kamera, PQ (HDR10) çıktı, altyazı dosyası (SRT) dışa aktarma.
