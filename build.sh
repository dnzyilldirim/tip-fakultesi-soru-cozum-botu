#!/bin/zsh
# Tıp Fakültesi Soru Çözüm Botu — derleme scripti (macOS 14+, Apple Silicon)
set -e
cd "${0:A:h}"
NAME="Tıp Fakültesi Soru Çözüm Botu"; BID=com.denizyildirim.cikmiscozucu; CACHE=CikmisCozucu; ISO=false
# TEST=1 ./build.sh → ayrı ad/kimlik/önbellekle sıfırdan açılan test kopyası
if [ -n "$TEST" ]; then NAME="Soru Botu TEST"; BID=local.sorubotu.test; CACHE=SoruBotuTest; ISO=true; fi
APP="/Applications/$NAME.app"
rm -rf ~/Applications/"Tıp Fakültesi Soru Çözüm Botu.app" "/Applications/Tıp Fakültesi Soru Çözüm Botu.app" "/Applications/Tıp Fakültesi Soru Çözüm Botu.app"
rm -rf ~/Applications/"Çıkmış Çözücü.app"
# İmza: "Apple Development" sertifikası varsa onu, yoksa yerel (ad-hoc) imzayı kullan
if [ -z "$SIGN" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then SIGN="Apple Development"; else SIGN="-"; fi
fi
VERSION=$(cat VERSION 2>/dev/null || echo 0.0.0)
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CikmisCozucu</string>
<key>CFBundleIdentifier</key><string>$BID</string>
<key>CacheFolder</key><string>$CACHE</string>
<key>IsolatedProfile</key><$ISO/>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
cp app/Resources/* "$APP/Contents/Resources/"
# Uygulama simgesi: Asklepios asası (tools/makelogo.swift)
if [ ! -f build/AppIcon.icns ]; then
  mkdir -p build/AppIcon.iconset
  for sz in 16 32 64 128 256 512; do
    sips -z $sz $sz app/Resources/logo.png --out build/AppIcon.iconset/icon_${sz}x${sz}.png >/dev/null
    sips -z $((sz*2)) $((sz*2)) app/Resources/logo.png --out build/AppIcon.iconset/icon_${sz}x${sz}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
[ -d backend ] && cp -R backend "$APP/Contents/Resources/backend" && find "$APP/Contents/Resources/backend" -name __pycache__ -prune -exec rm -rf {} +
xcrun swiftc -O -target arm64-apple-macos14.0 -parse-as-library -module-name CikmisCozucu \
  app/*.swift -o "$APP/Contents/MacOS/CikmisCozucu"
xcrun swiftc -O -target arm64-apple-macos14.0 tools/pdftext.swift -o "$APP/Contents/MacOS/pdftext"
codesign -f -s "$SIGN" -o runtime "$APP/Contents/MacOS/pdftext"
codesign -f -s "$SIGN" -o runtime "$APP"
echo BUILD_OK
