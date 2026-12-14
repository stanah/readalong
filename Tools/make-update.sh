#!/bin/bash
# READALONG_KEY=/absolute/path/to/key bash Tools/make-update.sh Readalong.app OUTPUT
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 2 ]]; then
  echo 'Usage: READALONG_KEY=/absolute/path/to/key bash Tools/make-update.sh Readalong.app EMPTY_OUTPUT_DIR' >&2
  exit 1
fi
if [[ "${READALONG_KEY:-}" != /* ]]; then
  echo 'READALONG_KEY には署名鍵の絶対パスを指定してください。' >&2
  exit 1
fi
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source_app="$1"
out="$2"
if [[ ! -d "$source_app" || -L "$source_app" || -L "$out" ]]; then
  echo '入力アプリと出力先を確認してください。シンボリックリンクは使えません。' >&2
  exit 1
fi
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
if [[ -n "$(find "$out" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
  echo '出力先に空のフォルダを指定してください。' >&2
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/Readalong.app"
ditto --noextattr --norsrc "$source_app" "$app"
plist="$app/Contents/Info.plist"
if [[ -n "$(find "$app" -type l -print -quit)" ||
      "$(plutil -extract CFBundleIdentifier raw "$plist")" != dev.stanah.readalong ||
      "$(plutil -extract CFBundleExecutable raw "$plist")" != Readalong ||
      ! -x "$app/Contents/MacOS/Readalong" || ! -x "$app/Contents/MacOS/ReadalongCapture" || ! -x "$app/Contents/MacOS/ReadalongASR" ]]; then
  echo 'Readalong のアプリ本体または音声認識ヘルパーを確認してください。' >&2
  exit 1
fi
codesign --verify --strict "$app/Contents/MacOS/ReadalongCapture"
codesign --verify --strict "$app/Contents/MacOS/ReadalongASR"
codesign --verify --strict --deep "$app"
build="$(plutil -extract CFBundleVersion raw "$plist")"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
cmp "$root/LICENSE" "$app/Contents/Resources/LICENSE.txt"
# Package only the signed app files. Strip host IDs and normalize timestamps
# on the disposable copy so the ZIP does not disclose the build environment.
(
  cd "$work"
  export TZ=UTC
  unset ZIPOPT
  files=(
    Readalong.app/Contents/Info.plist
    Readalong.app/Contents/MacOS/Readalong
    Readalong.app/Contents/MacOS/ReadalongCapture
    Readalong.app/Contents/MacOS/ReadalongASR
    Readalong.app/Contents/Resources/LICENSE.txt
    Readalong.app/Contents/Resources/Readalong.icns
    Readalong.app/Contents/_CodeSignature/CodeResources
  )
  touch -t 198001020000.00 "${files[@]}"
  /usr/bin/zip -q -X -MM Readalong.zip "${files[@]}"
)
mkdir "$work/unpacked"
ditto -x -k "$work/Readalong.zip" "$work/unpacked"
codesign --verify --strict --deep "$work/unpacked/Readalong.app"
xcrun swift -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$work/cache}" "$root/Tools/Sign.swift" \
  sign "$READALONG_KEY" "$root/Sources/UpdateKey.swift" "$work/Readalong.zip" \
  "$build" "$version" "$work/latest.json"
mv "$work/Readalong.zip" "$out/Readalong.zip"
mv "$work/latest.json" "$out/latest.json"
printf 'Readalong %s (%s)  %s\n' "$version" "$build" "$out"
