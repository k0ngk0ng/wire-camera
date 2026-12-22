#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
RUN_DIR="$PWD/.build/hk365-e2e/$(date +%Y%m%d-%H%M%S)"
APP="$PWD/.build/hk365-e2e/WireCameraX8.app"
mkdir -p "$RUN_DIR" "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$APP/Contents/MacOS"
xcrun swiftc -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
  -framework AppKit -framework CoreBluetooth -framework CoreLocation -framework CoreWLAN -framework CoreMedia -framework VideoToolbox \
  Sources/CameraModule{Connection,Discovery,Protocol,Network,VideoSampler,AudioSampler}.swift Sources/WiFiPasswordField.swift Sources/HK365Provisioning.swift Sources/HK365Store.swift Sources/HK365PasswordStore.swift Sources/HK365LocalPeer.swift Tests/CameraHK365E2E.swift \
  -o "$APP/Contents/MacOS/WireCameraX8"
cp Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.wirecamera.x8check "$APP/Contents/Info.plist"
plutil -replace CFBundleExecutable -string WireCameraX8 "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'WireCamera X8' "$APP/Contents/Info.plist"
codesign --force --sign - --identifier com.wirecamera.x8check "$APP"
printf 'Artifacts: %s\n' "$RUN_DIR"
if [[ "${1:-}" == --discover ]]; then
  "$APP/Contents/MacOS/WireCameraX8" "$RUN_DIR" "$@" > "$RUN_DIR/app.log" 2>&1
else
  open -n -W --stderr "$RUN_DIR/app.log" "$APP" --args "$RUN_DIR" "$@"
fi
if [[ -f "$RUN_DIR/report.json" ]]; then
  cat "$RUN_DIR/report.json"
  [[ "$(plutil -extract passed raw "$RUN_DIR/report.json")" == true ]]
  if grep -qE 'test-wifi-secret|ABC321' "$RUN_DIR/app.log"; then
    printf '测试密码不应出现在日志中。\n' >&2
    exit 1
  fi
  if [[ "${1:-}" == --saved ]]; then
    "$PWD/WireCamera.app/Contents/MacOS/WireCamera" --diagnose --module-store-path "$RUN_DIR/modules.json" > "$RUN_DIR/diagnose.txt"
    grep -Fq "HK365 X8: $2 ($3)" "$RUN_DIR/diagnose.txt"
  fi
else
  printf '未收到联网或发现确认。\n' >&2
  exit 1
fi
