#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" PYTHONDONTWRITEBYTECODE=1
RUN_DIR="$PWD/.build/hk365-peer-e2e/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN_DIR" "$TMPDIR" "$CLANG_MODULE_CACHE_PATH"
printf 'Artifacts: %s\n' "$RUN_DIR"
if [[ "${1:-}" == --listen ]]; then
  "WireCamera.app/Contents/MacOS/WireCamera" --listen-x8 >"$RUN_DIR/report.json"
  python3 - "$RUN_DIR/report.json" <<'PY'
import json,sys,pathlib
report=json.loads(pathlib.Path(sys.argv[1]).read_text())
assert report['mode']=='passive' and report['confirmedCandidates']>=1 and report['mediaReceived']==False,report
print(report)
PY
  exit
fi
WORK="$(mktemp -d "$TMPDIR/peer.XXXXXXXX")"
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$WORK"' EXIT
xcrun swiftc -swift-version 5 -D X8_SIMULATOR -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
  -framework AppKit -framework AVFoundation -framework CoreMedia -framework VideoToolbox -framework ImageIO \
  Sources/PreviewView.swift Sources/CameraController.swift Sources/CameraNetworkRecorder.swift Sources/CameraModule{Protocol,Network,VideoSampler,AudioSampler,Discovery}.swift \
  Sources/HK365Store.swift Sources/HK365LocalPeer.swift Tests/HK365SimulationAudio.swift Tests/HK365PeerE2E.swift -o "$WORK/PeerTest"
python3 - "$WORK" "$RUN_DIR" <<'PY'
import json,math,pathlib,socket,struct,subprocess,sys,time
work,run=map(pathlib.Path,sys.argv[1:])
image=subprocess.check_output(['ffmpeg','-v','error','-f','lavfi','-i','testsrc2=size=640x480','-frames:v','1','-c:v','mjpeg','-f','mjpeg','-'])
assert image.startswith(bytes.fromhex('ffd8')) and 508<len(image)<65507
with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as sender, socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as unrelated:
    sender.bind(('127.0.0.1',0))
    child=subprocess.Popen([str(work/'PeerTest'),str(work),str(sender.getsockname()[1])],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    try:
        for attempt in range(160):
            if (work/'port').is_file() or child.poll() is not None:break
            time.sleep(.05)
        endpoint=('127.0.0.1',int((work/'port').read_text()))
        unrelated.sendto(image[:1024],endpoint)
        for invalid in (b'',bytes(17),bytes.fromhex('0329')+bytes(16),image[:1024]):
            sender.sendto(invalid,endpoint)
        beacon=bytes.fromhex('0329')+bytes(15)
        sender.sendto(beacon,endpoint)
        sender.sendto(beacon,endpoint)
        time.sleep(4.9)
        sender.sendto(beacon,endpoint)
        started=time.monotonic()
        for index in range(144):
            time.sleep(max(0,started+index*254/8000-time.monotonic()))
            if index%3==0:
                for offset in range(0,len(image),1024):
                    sender.sendto(image[offset:offset+1024],endpoint)
            pcm=b''.join(struct.pack('<h',int(8000*math.sin(2*math.pi*440*(index*254+n)/8000))) for n in range(254))
            sender.sendto(pcm,endpoint)
        stdout,stderr=child.communicate(timeout=13)
        assert child.returncode==0,stderr.decode()[-460:]
    finally:
        if child.poll() is None:child.terminate();child.wait(timeout=5)
report=json.loads((work/'check.json').read_text())
assert report['displayed'] and report['announcements']==1 and report['videoFrames']==48 and report['audioFrames']==144,report
movie=work/'simulation.mov'
metadata=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',str(movie)]))
video,=[track for track in metadata['streams'] if track['codec_type']=='video']
audio,=[track for track in metadata['streams'] if track['codec_type']=='audio']
assert (video['width'],video['height'])==(640,480) and abs(float(video['duration'])-float(audio['duration']))<.4 and float(video['duration'])>4
decoded=subprocess.run(['ffmpeg','-v','error','-xerror','-i',str(movie),'-enc_time_base:v','demux','-fps_mode:v','passthrough','-f','null','-'],check=True,capture_output=True)
assert not decoded.stderr
report.update(passed=True,mode='loopback_simulation',realVideo=False,fullyDecoded=True,videoDuration=video['duration'],audioDuration=audio['duration'])
(run/'report.json').write_text(json.dumps(report,indent=2))
print(report)
PY
