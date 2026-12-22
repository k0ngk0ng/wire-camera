#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h:h}"
export TMPDIR="$PWD/.build/tmp" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$TMPDIR" .build/hk365-no-dialog
python3 - "${1:-WireCamera.app}" <<'PY'
import json,os,pathlib,subprocess,sys,tempfile
app = pathlib.Path(sys.argv[1]) / 'Contents/MacOS/WireCamera'
with tempfile.TemporaryDirectory(dir=os.environ['TMPDIR']) as directory:
    folder = pathlib.Path(directory)
    (folder/'hk365.json').write_text(json.dumps([{'deviceID':'HK-IOTA00112345ABCDE','address':'127.0.0.1'}]))
    env = dict(os.environ, WIRECAMERA_X8_ISOLATED='1')
    result = subprocess.run([app,'--x8-direct-e2e','--x8-profile',folder,'--x8-password-mode','saved'],input=b'',capture_output=True,env=env,timeout=12,check=True)
    data = json.loads((folder/'report.json').read_text())
    checks = {
        'no_sheet':data['sheetsBeforeSettings']==0 and data['settingsOpened']==0,
        'no_password':not data['usedSavedPassword'] and not data['savedAfterFirstFrame'],
        'no_session':not data['authenticated'] and not data['counters'] and data['frames']==0,
        'inline_error':bool(data['error']) and not data['displaying']
    }
    report = {'passed':all(checks.values()),'checks':checks}
    pathlib.Path('.build/hk365-no-dialog/report.json').write_text(json.dumps(report,indent=2))
    print(report)
    assert report['passed']
PY
