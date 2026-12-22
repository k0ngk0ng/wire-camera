#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
[[ "${WIRECAMERA_X8_ISOLATED:-0}" == 1 ]] || exit 1
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" PYTHONDONTWRITEBYTECODE=1
OUT="$PWD/.build/hk365-phone-e2e/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$OUT"
WORK="$(mktemp -d "$TMPDIR/x8-phone.XXXXXXXX")"
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$WORK"' EXIT
printf 'Artifacts: %s\n' "$OUT"
xcrun swiftc -swift-version 5 -O -module-cache-path "$CLANG_MODULE_CACHE_PATH" -framework Security -framework AVFoundation -framework ImageIO \
    Shared/CameraRemoteCoding.swift Shared/CameraRemoteTrust.swift Shared/CameraPlaybackResource.swift Shared/CameraRemoteRecovery.swift(N) \
    iOS/CameraRemoteClient.swift Tests/HK365PhoneE2E.swift -o "$WORK/check"
"$WORK/check" "$OUT/report.json" "$@"
