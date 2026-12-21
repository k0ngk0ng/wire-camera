#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
PROFILE="${1:-$PWD/.build/hk365-profile}"
APP="${2:-$PWD/WireCamera.app}"
[[ -s "$PROFILE/hk365.json" ]] || { printf '未找到 X8 设备记录 %s/hk365.json\n' "$PROFILE" >&2; exit 1; }
[[ -x "$APP/Contents/MacOS/WireCamera" ]] || { printf '请先执行 zsh scripts/build.sh 构建 WireCamera。\n' >&2; exit 1; }
codesign --verify --deep --strict "$APP"
exec "$APP/Contents/MacOS/WireCamera" --x8-profile "${PROFILE:A}"
