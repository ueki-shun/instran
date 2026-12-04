#!/bin/bash
# Developer ID 署名 → 公証 → staple → 配布用 zip を dist/ に出す。
# 値は環境変数または引数で渡す（ハードコードしない）。
#
# 事前準備（一度だけ）:
#   xcrun notarytool store-credentials "<プロファイル名>" --apple-id <Apple ID> --team-id <Team ID>
#
# 使い方:
#   INSTRAN_DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   INSTRAN_NOTARY_PROFILE="<プロファイル名>" scripts/notarize.sh
#   または scripts/notarize.sh "<Developer ID>" "<プロファイル名>"
set -euo pipefail
cd "$(dirname "$0")/.."

DEV_ID="${1:-${INSTRAN_DEVELOPER_ID:-}}"
PROFILE="${2:-${INSTRAN_NOTARY_PROFILE:-}}"
if [ -z "$DEV_ID" ] || [ -z "$PROFILE" ]; then
  echo "usage: INSTRAN_DEVELOPER_ID=... INSTRAN_NOTARY_PROFILE=... $0  (or: $0 <Developer ID> <profile>)" >&2
  exit 1
fi

APP="build/Instran.app"
DIST="dist"
ZIP="$DIST/Instran.zip"
UPLOAD="$(mktemp -d)/Instran-notarize.zip"

# アプリを組み立てる（build.sh が Developer ID で hardened runtime 署名する。コピー先は一時ディレクトリ）
INSTRAN_SIGN_IDENTITY="$DEV_ID" INSTRAN_DEST="$(mktemp -d)/Instran.app" scripts/build.sh

codesign --verify --deep --strict "$APP"

# 公証へ提出して完了を待つ
ditto -c -k --keepParent "$APP" "$UPLOAD"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait

# チケットを貼り付け、検証
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose "$APP" || true

# 配布用 zip
mkdir -p "$DIST"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "OK: $ZIP"
