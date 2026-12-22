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
python3 - "$RUN_DIR" "${1:-.build/hk365-profile/hk365.json}" "${2:-WireCamera.app}" "${3:-once}" <<'PY'
import getpass, json, os, pathlib, re, shutil, subprocess, sys, tempfile
root = pathlib.Path(sys.argv[1])
app = pathlib.Path(sys.argv[3]) / 'Contents/MacOS/WireCamera'
mode = sys.argv[4]
if mode not in ('once', 'remember', 'saved', 'share'):
    raise SystemExit('请选择 once、remember、share 或 saved')
if mode != 'once':
    stored = pathlib.Path.home() / 'Library/Application Support/WireCamera/hk365.json'
    assert json.loads(stored.read_bytes()) == json.loads(pathlib.Path(sys.argv[2]).read_bytes())
    subprocess.run(['codesign','--verify','--deep','--strict',sys.argv[3]],check=True)
code = b'' if mode == 'saved' else getpass.getpass('X8 本地相机密码：').strip().upper().encode()
if mode != 'saved' and not re.fullmatch(rb'[0-9A-F]{6}',code):
    raise SystemExit('密码格式不正确')
with tempfile.TemporaryDirectory(dir=root) as profile:
    work = pathlib.Path(profile)
    shutil.copyfile(sys.argv[2], work / 'hk365.json')
    args = [str(app), '--x8-direct-e2e', '--x8-profile', str(work), '--x8-password-mode', mode]
    if os.environ.get('WIRECAMERA_X8_DESKTOP') == '1':
        launch = ['open', '-n', '-W', '--env', 'WIRECAMERA_X8_ISOLATED=1']
        with tempfile.TemporaryDirectory(dir=root) as ipc:
            pipe = pathlib.Path(ipc)/'input'
            stream = None
            try:
                if code:
                    os.mkfifo(pipe, 0o600)
                    stream = os.open(pipe, os.O_RDWR | os.O_NONBLOCK)
                    launch += ['--stdin',str(pipe)]
                    if os.write(stream,code) != len(code):
                        raise RuntimeError('未能传入相机密码')
                result = subprocess.run(launch + [str(app.parents[2]),'--args',*args[1:]],capture_output=True,timeout=135,check=True)
            finally:
                if stream is not None:
                    os.close(stream)
    else:
        result = subprocess.run(args,input=code,capture_output=True,timeout=120,check=True)
    if code:
        assert code not in result.stdout + result.stderr + (work/'hk365.json').read_bytes() + (work/'report.json').read_bytes()
    assert b'Unable to simultaneously satisfy constraints' not in result.stderr
    assert all(set(item) <= {'deviceID', 'address'} for item in json.loads((work/'hk365.json').read_text()))
    assert not any(p.suffix.lower() in ('.jpg','.mjpg','.jpeg','.pcm','.hevc','.png','.mp4','.mov','.pcap') for p in work.rglob('*'))
    shutil.move(work/'report.json', root/'report.json')
    del code
report = json.loads((root/'report.json').read_text())
print(report)
assert report['passed'] and report['frames']>=60 and report['seconds']>=10
assert report['keychainError'] == 0
assert report['passwordRemembered'] == (mode != 'once')
assert report['usedSavedPassword'] == (mode == 'saved')
assert report['savedAfterFirstFrame'] == (mode in ('remember','share'))
assert report['width'] > 0 and report['height'] > 0 and report['stopped']
assert report['sheetsBeforeSettings'] == 0 and report['sheetsOnReopen'] == 0
if mode == 'saved':
    assert report['settingsOpened'] == 0 and report['reopenedWithoutPrompt']
    assert report['counters']['corruptJPEG'] == 0 and report['counters']['validJPEG'] >= report['frames']
assert report['counters']['loginRequests']==1 and report['counters']['videoRequests']==1
assert report['counters'].get('videoRetries',0)<=2
assert report['receiver']=='WireCamera' and report['displaying'] and report['authenticated']
assert not report['exposedRemotely'] and not report['recordingEnabled']
assert not any(p.suffix.lower() in ('.jpg','.mjpg','.jpeg','.pcm','.hevc','.png','.mp4','.mov','.pcap') for p in root.rglob('*'))
PY
