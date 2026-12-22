#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
OUT="$PWD/.build/hk365-frame-order-check"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$OUT"
WORK="$(mktemp -d "$TMPDIR/x8-order-check.XXXXXXXX")"
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$WORK"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/CameraModuleDiscovery.swift Sources/HK365LANProtocol.swift Tests/HK365FrameOrderCheck.swift -o "$WORK/check"
"$WORK/check" "$OUT/report.json"
