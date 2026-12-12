#!/bin/bash
# Editai.app ve Editai-<sürüm>.dmg üretir.
#   ./scripts/build-app.sh
# İsteğe bağlı (herkese dağıtım için):
#   EDITAI_SIGN_ID="Developer ID Application: Ad Soyad (TAKIMID)"  → bu kimlikle imzalar (yoksa ad-hoc imza)
#   EDITAI_NOTARY_PROFILE="editai-notary"                          → xcrun notarytool ile onaylatır ve damgalar
set -euo pipefail
VERSION="${EDITAI_VERSION:-1.1.1}"
BUILD="${EDITAI_BUILD:-1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$HOME/Library/Caches/Editai"
SCRATCH="$WORK/build"
DIST="$WORK/dist"
# Paket önce ayrı klasörde hazırlanır; açık olan uygulama bozulmasın diye en sonda yer değiştirilir.
NEXT="$WORK/dist-next"
APP="$NEXT/Editai.app"

# Xcode yoksa: komut satırı araçlarındaki en yeni macOS 26 SDK'sı (27 SDK'sında SwiftUI makroları yalnızca Xcode ile gelir).
if ! xcodebuild -version >/dev/null 2>&1; then
  SDK26=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
  if [ -n "$SDK26" ]; then export SDKROOT="$SDK26"; echo "  Xcode bulunamadı → $SDK26 ile derleniyor"; fi
fi
echo "▸ Derleniyor (release, arm64)…"
cd "$ROOT"
swift build -c release --arch arm64 --product Editai --scratch-path "$SCRATCH"
BIN="$SCRATCH/arm64-apple-macosx/release/Editai"
[ -x "$BIN" ] || BIN="$SCRATCH/release/Editai"

echo "▸ Uygulama paketi hazırlanıyor…"
rm -rf "$NEXT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN" "$APP/Contents/MacOS/Editai"
rsync -a --exclude '._*' --exclude '.DS_Store' "$ROOT/Resources/Fonts/" "$APP/Contents/Resources/Fonts/"

# Simge
ICONSET="$WORK/Editai.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
swift "$ROOT/scripts/make-icon.swift" "$WORK/icon-1024.png" >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Editai.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Editai</string>
  <key>CFBundleDisplayName</key><string>Editai</string>
  <key>CFBundleIdentifier</key><string>app.editai.Editai</string>
  <key>CFBundleExecutable</key><string>Editai</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>Editai</string>
  <key>CFBundleDevelopmentRegion</key><string>tr</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Editai, otomatik altyazı oluşturmak için klipteki konuşmayı bu Mac üzerinde yazıya döker.</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Editai</string>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>app.editai.project</string>
    <key>UTTypeDescription</key><string>Editai Projesi</string>
    <key>UTTypeConformsTo</key><array><string>public.json</string><string>public.data</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>editai</string></array></dict>
  </dict></array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Editai Projesi</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSItemContentTypes</key><array><string>app.editai.project</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Medya</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string><string>public.image</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ İmzalanıyor…"
xattr -cr "$APP"
if [ -n "${EDITAI_SIGN_ID:-}" ]; then
  codesign --force --deep --options runtime --timestamp --sign "$EDITAI_SIGN_ID" "$APP"
else
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --deep --strict "$APP" && echo "  imza geçerli"

# Hazır paketi yerine koy (eski sürüm açıksa çalışmaya devam eder; yeniden başlatınca yenisi açılır).
rm -rf "$DIST.old"
[ -d "$DIST" ] && mv "$DIST" "$DIST.old"
mv "$NEXT" "$DIST"
rm -rf "$DIST.old" 2>/dev/null || true
APP="$DIST/Editai.app"

echo "▸ DMG oluşturuluyor…"
STAGE="$WORK/dmg"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Uygulamalar"
cp "$ROOT/docs/KURULUM.txt" "$STAGE/KURULUM.txt" 2>/dev/null || true
DMG="$WORK/Editai-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Editai $VERSION" -srcfolder "$STAGE" -ov -format ULFO -fs APFS "$DMG" >/dev/null
if [ -n "${EDITAI_SIGN_ID:-}" ]; then codesign --force --sign "$EDITAI_SIGN_ID" "$DMG"; fi
if [ -n "${EDITAI_NOTARY_PROFILE:-}" ]; then
  echo "▸ Apple onayına (notarization) gönderiliyor…"
  xcrun notarytool submit "$DMG" --keychain-profile "$EDITAI_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
mkdir -p "$ROOT/dist"
cp "$DMG" "$ROOT/dist/"
echo "✓ Hazır: $ROOT/dist/$(basename "$DMG") ($(du -h "$DMG" | cut -f1))"
echo "  Uygulama: $APP"
