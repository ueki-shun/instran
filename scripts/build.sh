#!/bin/bash
# swift build -c release → Instran.app 組み立て → codesign → ~/Applications へコピー
# 署名: 既定は ad-hoc。INSTRAN_SIGN_IDENTITY に証明書名を入れるとそれで署名（再ビルドしても権限が外れにくい）。
# 配布用の Developer ID 署名＋公証は scripts/notarize.sh。
# コピー先: INSTRAN_DEST で変更可（既定 ~/Applications/Instran.app）。
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${INSTRAN_SIGN_IDENTITY:--}"
APP="build/Instran.app"
DEST="${INSTRAN_DEST:-$HOME/Applications/Instran.app}"

# SwiftPM は既定で LC_BUILD_VERSION の sdk をデプロイ先と同じ値で記録する。
# Translation.framework は sdk の値で新旧の挙動を切り替えるため、sdk が古いと内蔵翻訳が「未導入」扱いになる（12/4実測）。
# 実際の SDK バージョンを明示して記録させる。
SDKV="$(xcrun --show-sdk-version)"
LFLAGS="-Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker $SDKV"
swift build -c release $LFLAGS
BIN="$(swift build -c release $LFLAGS --show-bin-path)/Instran"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Instran"
cp Resources/bridge.html "$APP/Contents/Resources/bridge.html"
# 表示名: 英語 Instran / 日本語 シュッと翻訳
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ja.lproj"
printf '"CFBundleDisplayName" = "Instran";\n"CFBundleName" = "Instran";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"CFBundleDisplayName" = "シュッと翻訳";\n"CFBundleName" = "シュッと翻訳";\n' > "$APP/Contents/Resources/ja.lproj/InfoPlist.strings"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.plant.instran</string>
  <key>CFBundleName</key><string>Instran</string>
  <key>CFBundleDisplayName</key><string>Instran</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
  <key>CFBundleExecutable</key><string>Instran</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>画面上の英文を読み取り、日本語字幕を出すために使います。</string>
</dict>
</plist>
PLIST

# 署名（Apple events 等は使わないので entitlements は不要）
if [ "$IDENTITY" = "-" ]; then
  codesign --force --deep -s - "$APP"
else
  codesign --force --deep --options runtime -s "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"

mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "OK: $DEST"
codesign -dv "$DEST" 2>&1 | grep -E "Identifier|Authority|flags" || true
