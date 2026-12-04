#!/bin/bash
# 公証（notarization）用の資格情報を Keychain に保存する。
# Apple ID / App用パスワード / Team ID をダイアログで尋ねる（パスワードは伏せ字）。
set -euo pipefail
PROFILE="${1:-instran-notary}"

ask() { # $1=質問 $2=既定値 $3=hidden(yes/no)
  local hidden=""
  [ "$3" = "yes" ] && hidden="with hidden answer"
  osascript -e "text returned of (display dialog \"$1\" default answer \"$2\" $hidden buttons {\"キャンセル\", \"OK\"} default button \"OK\" with title \"公証の準備\")"
}

APPLE_ID="$(ask "Apple Developer Program に入っている Apple ID（メールアドレス）" "" no)"
TEAM_ID="$(ask "Team ID（developer.apple.com/account の Membership に出る10文字）" "" no)"
PASSWORD="$(ask "App用パスワード（account.apple.com で作った xxxx-xxxx-xxxx-xxxx）" "" yes)"

if xcrun notarytool store-credentials "$PROFILE" --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$PASSWORD"; then
  osascript -e 'display dialog "保存できました。Claude に「用意できた」と伝えてください。" buttons {"OK"} default button "OK" with title "公証の準備"' >/dev/null
else
  osascript -e 'display dialog "保存できませんでした。Apple ID・App用パスワード・Team ID を確かめてください（ターミナルにエラーが出ています）。" buttons {"OK"} default button "OK" with title "公証の準備" with icon caution' >/dev/null
  exit 1
fi
