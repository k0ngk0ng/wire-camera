#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
[[ "${WIRECAMERA_X8_ISOLATED:-0}" == 1 ]] || { printf '请先在路由器上核验相机的外网阻断规则。\n' >&2; exit 1; }
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" PYTHONDONTWRITEBYTECODE=1
RUN_DIR="$PWD/.build/hk365-lan-e2e/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$RUN_DIR"
printf 'Artifacts: %s\n' "$RUN_DIR"
trap 'unlink "$RUN_DIR/run.swift"' EXIT
(
  for file in Sources/CameraModule{Protocol,Network,VideoSampler,AudioSampler,Discovery}.swift Sources/HK365{Store,Provisioning,LANProtocol,LANLink}.swift Tests/HK365LANCheck.swift; do
    sed '/^@main$/d' "$file"
    printf '\n'
  done
  printf 'try HK365LANCheck.main()\n'
) > "$RUN_DIR/run.swift"
python3 - "$RUN_DIR" "${1:-.build/hk365-profile/hk365.json}" "${2:-}" <<'PY'
import getpass, os, pathlib, re, subprocess, sys
folder = pathlib.Path(sys.argv[1])
cmd = ['xcrun', 'swift', '-module-cache-path', os.environ['CLANG_MODULE_CACHE_PATH'], str(folder/'run.swift'), str(folder/'report.json'), sys.argv[2]]
if sys.argv[3]=='--handshake':
    response=subprocess.run(cmd+['--handshake'],input=b'',timeout=45)
else:
    code=getpass.getpass('X8 相机密码：').strip().upper()
    if not re.fullmatch(r'[0-9A-F]{6}',code):raise SystemExit('密码格式不正确')
    response=subprocess.run(cmd,input=code.encode(),timeout=55)
raise SystemExit(response.returncode)
PY
