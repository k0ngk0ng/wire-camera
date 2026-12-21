import AppKit
import AVFoundation

@main
final class HK365PeerE2E: NSObject, NSApplicationDelegate {
    private let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    private let preview = PreviewView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
    private let recorder = CameraNetworkRecorder()
    private let peer = HK365LocalPeer()
    private var announcements = 0
    private var videoCount = 0
    private var audioCount = 0

    static func main() {
        let app = NSApplication.shared
        let delegate = HK365PeerE2E()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "WireCamera · X8 本机模拟"
        window.contentView = preview
        window.center()
        window.orderFront(nil)
        recorder.onRecording = { [weak self] event in
            guard let self, case .finished(let file, let error) = event else { return }
            guard file != nil, error == nil else { exit(2) }
            let visible = self.preview.displayedVideoRect.width == 640 && self.preview.displayLayer.sampleBufferRenderer.status != .failed
            let report: [String: Any] = ["displayed":visible, "announcements":self.announcements, "videoFrames":self.videoCount, "audioFrames":self.audioCount]
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: self.folder.appendingPathComponent("check.json"))
            } catch { exit(3) }
            NSApp.terminate(nil)
        }
        peer.onCandidate = { [weak self] ip in
            guard let self, ip == "127.0.0.1" else { exit(4) }
            self.announcements += 1
            self.recorder.start(to: self.folder.appendingPathComponent("simulation.mov"), mirrored: false)
        }
        peer.onVideo = { [weak self] frame in
            self?.videoCount += 1
            self?.preview.enqueue(frame)
            self?.recorder.appendVideo(frame)
        }
        peer.onAudio = { [weak self] frame in
            guard let self else { return }
            self.audioCount += 1
            self.recorder.appendAudio(frame)
            if self.audioCount == 144 {
                self.peer.stop()
                self.recorder.stop()
            }
        }
        do {
            let port = try peer.simulate(sourcePort: UInt16(CommandLine.arguments[2])!)
            try Data(String(port).utf8).write(to: folder.appendingPathComponent("port"), options: .atomic)
        } catch { exit(5) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) { exit(6) }
    }
}
