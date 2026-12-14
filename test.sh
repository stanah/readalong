#!/bin/bash
set -eu
cd "$(dirname "$0")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
/usr/bin/xcrun swiftc -DDEBUG_FIXTURES -parse-as-library -swift-version 5 -target arm64-apple-macosx15.0 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$work/cache}" Sources/UpdateKey.swift Sources/Upgrade.swift Sources/UpdateSource.swift Sources/Resident.swift Sources/AssistQueue.swift Sources/MeetingMemory.swift Sources/SpeechGate.swift Sources/ModelCatalog.swift Sources/ModelDownload.swift Sources/Records.swift Sources/Audio.swift Sources/Advisor.swift Sources/MeetingContext.swift Sources/Snapshot.swift Sources/Debug{Timeline,Report,Controller}.swift Sources/Studio.swift Tools/DebugCapture.swift Tools/DebugJPEG.swift Tests/*.swift -o "$work/checks"
"$work/checks"
