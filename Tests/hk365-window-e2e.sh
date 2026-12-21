#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
[[ "${WIRECAMERA_X8_ISOLATED:-0}" == 1 ]] || { printf '请先核验 X8 已禁止外连。\n' >&2; exit 1; }
export TMPDIR="$PWD/.build/tmp" PYTHONDONTWRITEBYTECODE=1
RUN_DIR="$PWD/.build/hk365-window-e2e/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$TMPDIR" "$RUN_DIR"
chmod 700 "$RUN_DIR"
printf 'Artifacts: %s\n' "$RUN_DIR"
python3 - "$RUN_DIR" "${1:-.build/hk365-profile/hk365.json}" "${2:-WireCamera.app}" <<'PY'
import getpass, json, pathlib, re, shutil, subprocess, sys, tempfile
root = pathlib.Path(sys.argv[1])
app = pathlib.Path(sys.argv[3]) / 'Contents/MacOS/WireCamera'
code = getpass.getpass('X8 本地相机密码：').strip().upper().encode()
if not re.fullmatch(rb'[0-9A-F]{6}',code):
    raise SystemExit('密码格式不正确')
with tempfile.TemporaryDirectory(dir=root) as profile:
    work = pathlib.Path(profile)
    shutil.copyfile(sys.argv[2], work / 'hk365.json')
    args = [str(app), '--x8-direct-e2e', '--x8-profile', str(work)]
    result = subprocess.run(args,input=code,capture_output=True,timeout=120,check=True)
    assert code not in result.stdout + result.stderr
    assert b'Unable to simultaneously satisfy constraints' not in result.stderr
    assert all(set(item) <= {'deviceID', 'address'} for item in json.loads((work/'hk365.json').read_text()))
    assert not any(p.suffix.lower() in ('.jpg','.mjpg','.jpeg','.pcm','.hevc','.png','.mp4','.mov','.pcap') for p in work.rglob('*'))
    shutil.move(work/'report.json', root/'report.json')
    del code
report = json.loads((root/'report.json').read_text())
print(report)
assert report['passed'] and report['frames']>=60 and report['seconds']>=10
assert report['width'] > 0 and report['height'] > 0 and report['stopped'] and report['requiresNewLogin']
assert report['counters']['loginRequests']==1 and report['counters']['videoRequests']==1
assert report['counters'].get('videoRetries',0)<=2
assert report['receiver']=='WireCamera' and report['displaying'] and report['authenticated']
assert not report['exposedRemotely'] and not report['recordingEnabled']
assert not any(p.suffix.lower() in ('.jpg','.mjpg','.jpeg','.pcm','.hevc','.png','.mp4','.mov','.pcap') for p in root.rglob('*'))
PY
