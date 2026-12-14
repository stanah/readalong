#!/bin/bash
# Install once, then offer updates without touching a running app.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 2 ]]; then echo 'Usage: stage.sh SIGNED_UPDATE_DIR INSTALL_DIR' >&2; exit 1; fi
src="$(cd "$1" && pwd -P)"
mkdir -p "$2"
dest="$(cd "$2" && pwd -P)"
app="$dest/Readalong.app"
updates="$dest/ReadalongUpdates"
if [[ -L "$app" || -L "$updates" ]]; then echo '更新先がリンクのため中止しました。' >&2; exit 1; fi
if [[ -e "$app" && "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != dev.stanah.readalong ]]; then
  echo '別のアプリがあるため中止しました。' >&2; exit 1
fi
if [[ "$src" == "$updates" ]]; then echo '配布元と配布先が同じです。' >&2; exit 1; fi
temp="$(mktemp -d "$dest/.stage-XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
cp "$src/Readalong.zip" "$src/latest.json" "$temp/"
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cache="${CLANG_MODULE_CACHE_PATH:-$temp/cache}"
xcrun swiftc -module-cache-path "$cache" -swift-version 5 -target arm64-apple-macosx15.0 \
  "$root/Sources/ModelCatalog.swift" "$root/Sources/Records.swift" "$root/Sources/MeetingContext.swift" \
  "$root/Sources/UpdateKey.swift" "$root/Sources/Upgrade.swift" "$root/Sources/UpdateSource.swift" \
  "$root/Tools/Check.swift" -o "$temp/verify"
"$temp/verify" "$temp" "$app"
mkdir -p "$updates"
for name in Readalong.zip latest.json; do
  [[ ! -e "$updates/$name" || ( -f "$updates/$name" && ! -L "$updates/$name" ) ]] || exit 1
done
mv -f "$temp/Readalong.zip" "$updates/Readalong.zip"
mv -f "$temp/latest.json" "$updates/latest.json"
if [[ ! -e "$app" ]]; then
  mv "$temp/Readalong.app" "$app"
  echo "初回配置　$app"
else
  echo "更新を用意しました。Readalong の開始画面から更新できます。"
fi
