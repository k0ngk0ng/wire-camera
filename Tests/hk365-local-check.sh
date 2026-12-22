#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
APP="${1:-$PWD/WireCamera.app}"
RUN_DIR="$PWD/.build/hk365-local-check/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN_DIR"
codesign --verify --deep --strict "$APP"
python3 - "$APP" "$RUN_DIR" <<'PY'
import json, pathlib, subprocess, sys
app, out = map(pathlib.Path, sys.argv[1:])
binary = app / 'Contents/MacOS/WireCamera'
contents = binary.read_bytes()
files = [p for p in app.rglob('*') if p.is_file()]
forbidden = (b'AnPanStartPPPP', b'HK365Session', b'hk365-runtime', b'bridge.apk', b'--x8-viewer', b'--hk365-live-e2e')
did = 'HK-IOTA00112345ABCDE'
(out/'hk365.json').write_text(json.dumps([{'deviceID':did, 'address':'192.168.1.120'}]))
text = subprocess.check_output([binary,'--diagnose','--module-store-path',out/'modules.json'],text=True)
checks = {
    'no_vendor_components': not any(p.suffix in ('.apk','.so','.py','.jar','.pcap') or p.name == 'emulator' for p in files),
    'no_vendor_runtime': all(value not in contents for value in forbidden),
    'no_router_prompt': all(value.encode() not in contents for value in ('已在路由器上禁止', '请先确认路由器', '访问外网', '路由器中的')),
    'direct_lan_only': f'Saved HK365 X8: {did} (192.168.1.120) · direct LAN' in text,
    'no_ha10_entry': not (out/'modules.json').exists()
}
report = {'passed': all(checks.values()), 'checks': checks}
(out/'report.json').write_text(json.dumps(report,indent=2))
print(report, out)
if not report['passed']:
    sys.exit(1)
PY
