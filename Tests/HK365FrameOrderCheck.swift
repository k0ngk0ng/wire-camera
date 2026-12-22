import Foundation
import CoreGraphics
import ImageIO

@main
struct HK365FrameOrderCheck {
    static func frame(_ seed: Int) -> Data {
        let pixels = (0..<(176 * 144 * 4)).map { UInt8(truncatingIfNeeded: ($0 * 31 + seed) ^ ($0 >> 5)) }
        let data = Data(pixels)
        let source = CGDataProvider(data: data as CFData)!
        let image = CGImage(width: 176, height: 144, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 704, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let output = NSMutableData()
        let encoder = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(encoder, image, nil)
        precondition(CGImageDestinationFinalize(encoder))
        return output as Data
    }

    static func blocks(_ jpeg: Data) -> [Data] {
        let padded = jpeg + Data(repeating: 0, count: (4 - jpeg.count % 4) % 4)
        var header = Data([0x55, 0xaa, 0x15, 0xa8]) + Data(repeating: 0, count: 12)
        header.x8Append(UInt32(padded.count).littleEndian)
        header.append(Data(repeating: 0, count: 12))
        let step = padded.count / 5
        return [header] + (0..<5).map { padded.subdata(in: ($0 * step)..<($0 == 4 ? padded.count : ($0 + 1) * step)) }
    }

    static func main() throws {
        let frames = [frame(1), frame(73), frame(145)]
        let messages = frames.flatMap(blocks)
        var checks: [String: Bool] = [:]
        let mixed = [0,1,2,3,6,8,4,10,11,7,5,9,12,14,13,15,16,17]
        func replay(_ order: [Int], start: UInt16 = 0, delay: Int? = nil, bad: Int? = nil) throws -> [Data] {
            var pipe = HK365LANReceiver()
            var result: [Data] = []
            for (n, slot) in order.enumerated() {
                let time = Double(n) * 0.004 + (n >= (delay ?? Int.max) ? 1.0 : 0)
                let bytes = slot == bad ? Data(messages[slot].dropLast(32)) : messages[slot]
                result += try pipe.images(bytes, message: start &+ UInt16(slot), at: time)
            }
            return result
        }
        checks["original"] = try replay(Array(messages.indices)) == frames
        checks["reorderedAcrossFrames"] = try replay(mixed) == frames
        checks["duplicates"] = try replay([0,1,1,2,0,3,3] + Array(4..<18)) == frames
        checks["wraparound"] = try replay(mixed, start: 65532) == frames
        checks["skipIncomplete"] = try replay(mixed.filter { $0 != 4 } + [4], delay: 10) == Array(frames.suffix(2))
        checks["truncated"] = try replay(mixed, bad: 4) == Array(frames.suffix(2))
        checks["lateHeader"] = try replay([1,3,5,0,4,2] + Array(6..<18)) == frames
        var pipe = HK365LANReceiver()
        var acknowledgments = 0
        var assembled = [Data]()
        for index in [1,1,0,2] {
            var packet = Data([13])
            for value: UInt16 in [UInt16(index),256,8,9,UInt16(index),3] { packet.x8Append(value.bigEndian) }
            packet.append(UInt8(index))
            if let (_, mid, payload) = try pipe.accept(packet, at: 1, acknowledge: { _ in acknowledgments += 1 }), mid == 8 {
                assembled.append(payload)
            }
        }
        checks["retransmission"] = assembled == [Data([0,1,2])] && acknowledgments == 4
        let passed = checks.values.allSatisfy { $0 }
        let report = try JSONSerialization.data(withJSONObject: ["passed":passed, "checks":checks] as [String: Any], options: [.prettyPrinted, .sortedKeys])
        try report.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
        print(String(decoding: report, as: UTF8.self))
        if !passed { exit(1) }
    }
}
