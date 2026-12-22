import Foundation
import AVFoundation
import Darwin

@main
struct HK365LANCheck {
    static func main() throws {
        let args = CommandLine.arguments
        let reportURL = URL(fileURLWithPath: args[1])
        let store = HK365Store(fileURL: URL(fileURLWithPath: args[2]))
        guard let saved = store.devices.first, let address = saved.address else { exit(2) }
        let handshakeOnly = args.contains("--handshake")
        let code = handshakeOnly ? nil : String(decoding: FileHandle.standardInput.readData(ofLength: 6), as: UTF8.self)
        var checks: [String: Bool] = [:]
        let started = Date()
        let link = HK365LANLink()
        var frames = 0
        var sound = 0
        var sizes = Set<String>()
        var motion = false
        var grayTails = 0
        var longestGap = 0.0
        var shortestGap = 60.0
        var previousFrame: Date?
        var lastSnapshot: [UInt8] = []
        var firstVideo: Date?
        var duration: TimeInterval = 0
        var statuses = [String]()
        var errors = [String]()
        var done = false
        link.onStatus = { state in
            statuses.append(state)
            print(state)
            fflush(stdout)
            if handshakeOnly && state == "peerConfirmed" { done = true }
        }
        link.onError = { message in errors.append(message); done = true }
        link.onVideo = { sample in
            guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
            let width = CVPixelBufferGetWidth(image)
            let height = CVPixelBufferGetHeight(image)
            sizes.insert("\(width)x\(height)")
            frames += 1
            if let previousFrame {
                let delta = Date().timeIntervalSince(previousFrame)
                longestGap = max(longestGap, delta)
                shortestGap = min(shortestGap, delta)
            }
            previousFrame = Date()
            if firstVideo == nil { firstVideo = Date() }
            duration = Date().timeIntervalSince(firstVideo!)
            if CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess {
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                if let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) {
                    let stride = CVPixelBufferGetBytesPerRow(image)
                    let uniformGray = (0..<64).allSatisfy { point in
                        let offset = (height - 1 - point % 16) * stride + (point * 97 % width) * 4
                        return (0..<3).allSatisfy { (126...130).contains(base[offset + $0]) }
                    }
                    if uniformGray { grayTails += 1 }
                    let snapshot = (0..<32).map { base[($0 * 17 % height) * stride + ($0 * 31 % width) * 4] }
                    if !lastSnapshot.isEmpty && lastSnapshot != snapshot { motion = true }
                    lastSnapshot = snapshot
                }
            }
            if frames >= 60 && duration >= 12 { done = true }
        }
        link.onAudio = { sample in sound += CMSampleBufferGetNumSamples(sample) }
        link.open(address: address, deviceID: saved.deviceID, password: code)
        while !done && Date().timeIntervalSince(started) < 40 {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        link.stop()
        checks["localSession"] = statuses.contains("peerConfirmed")
        checks["noError"] = errors.isEmpty
        if !handshakeOnly {
            checks["cameraAcceptedPassword"] = statuses.contains("authenticated")
            checks["sustainedDecodedVideo"] = frames >= 30 && duration >= 6 && motion
            checks["singleLogin"] = link.statistics["loginRequests"] == 1 && link.statistics["videoRequests"] == 1
            checks["noGrayTails"] = grayTails == 0
            checks["completeJPEG"] = link.statistics["corruptJPEG"] == 0
            checks["pacedFrames"] = shortestGap >= 0.045
        } else {
            checks["noLoginOrVideo"] = link.statistics["loginRequests"] == nil && frames == 0
        }
        let passed = checks.values.allSatisfy { $0 }
        let result: [String: Any] = [
            "mode": handshakeOnly ? "local_handshake" : "isolated_x8", "passed": passed, "checks": checks,
            "videoFrames": frames, "videoSeconds": duration, "sizes": sizes.sorted(), "audioSamples": sound,
            "grayTails": grayTails, "longestGap": longestGap, "shortestGap": shortestGap,
            "states": statuses, "errors": errors, "counters": link.statistics, "time": ISO8601DateFormatter().string(from: Date())
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: reportURL, options: .atomic)
        print(String(decoding: data, as: UTF8.self))
        exit(passed ? 0 : 1)
    }
}
