#!/bin/bash
set -eu
output="${1:?Usage: Engine/build.sh /path/to/ReadalongASR}"
root="${WHISPER_CPP_LIBEXEC:-/opt/homebrew/opt/whisper-cpp/libexec}"
if [[ ! -r "$root/include/whisper.h" || ! -r "$root/lib/libwhisper.dylib" ]]; then
  echo "whisper.cpp のヘッダまたはライブラリが見つかりません: $root" >&2
  exit 1
fi
/usr/bin/xcrun clang++ -std=c++17 -O2 -fobjc-arc -target arm64-apple-macos15.0 \
  -I"$root/include" -L"$root/lib" -Wl,-rpath,"$root/lib" -lwhisper \
  -framework AVFoundation -framework Foundation \
  "$(dirname "$0")/ReadalongASR.mm" -o "$output"
/usr/bin/codesign --force --sign - "$output"
