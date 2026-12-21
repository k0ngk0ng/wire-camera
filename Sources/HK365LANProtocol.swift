import Foundation
import CommonCrypto
import CryptoKit

struct HK365LANError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension Data {
    mutating func x8Append<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value) { append(contentsOf: $0) }
    }

    func x8Value<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) throws -> T {
        guard offset >= 0, count >= offset + MemoryLayout<T>.size else { throw HK365LANError("X8 数据不完整。") }
        return withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
}

struct HK365LANProtocol {
    private let unit: UInt32
    private let request = UInt32.random(in: 10_000_000...99_999_999)
    private let session = UInt32.random(in: 10_000_000...99_999_999)
    private let tag = UInt32.random(in: 1...UInt32.max)
    private let discoveryKey: Data
    private let iv: Data
    private let channelKey: Data
    private static let applicationID: UInt32 = 10_000_001

    init(deviceID: String) throws {
        guard CameraModuleDiscovery.isHK365(deviceID), deviceID.hasPrefix("HK-IOTA"),
              let number = UInt32(deviceID.dropFirst(7).prefix(8)), number != 0 else {
            throw HK365LANError("X8 设备编号格式不受支持。")
        }
        unit = number
        let first = Self.asciiDigest(Data(repeating: 0, count: 33))
        let material = [7, 12, 8, 10, 1].reduce(into: Data()) { $0.append(first.prefix($1)) }
        let parameters = Self.asciiDigest(material)
        iv = Data(parameters.prefix(16))
        discoveryKey = Self.digest(Data(String(Self.applicationID).utf8) + parameters[16..<24])
        channelKey = Self.digest(Data(String(session).utf8) + discoveryKey + parameters.suffix(8))
    }

    private static func digest(_ bytes: Data) -> Data {
        Data(Insecure.MD5.hash(data: bytes))
    }

    private static func asciiDigest(_ bytes: Data) -> Data {
        Data(digest(bytes).map { String(format: "%02X", $0) }.joined().utf8)
    }

    private func crypt(_ input: Data, key: Data, operation: CCOperation) throws -> Data {
        guard !input.isEmpty, input.count.isMultiple(of: Int(kCCBlockSizeAES128)) else { throw HK365LANError("X8 报文长度错误。") }
        var result = Data(count: input.count)
        var written = 0
        let status = result.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { vector in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), 0, keyBytes.baseAddress, keyBytes.count,
                                vector.baseAddress, source.baseAddress, source.count, destination.baseAddress, destination.count, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess, written == input.count else { throw HK365LANError("无法处理 X8 协议报文。") }
        return result
    }

    func discovery() -> Data {
        var packet = Data([14, 177])
        packet.x8Append(tag.littleEndian)
        return packet
    }

    func matches(_ response: Data) throws -> Bool {
        guard response.count == 21, response[0] == 37, response[1...4].elementsEqual("IOTA".utf8),
              try response.x8Value(UInt32.self, at: 5).littleEndian == unit,
              try response.x8Value(UInt32.self, at: 9).littleEndian == tag else { return false }
        return true
    }

    func portRequest() throws -> Data {
        var body = Data()
        body.x8Append(Self.applicationID.littleEndian)
        body.x8Append(request.littleEndian)
        body.append(contentsOf: "IOTA".utf8)
        body.x8Append(unit.littleEndian)
        return Data([5]) + (try crypt(body, key: discoveryKey, operation: CCOperation(kCCEncrypt)))
    }

    func connectionRequest() -> Data {
        var hello = Data([18])
        hello.append(contentsOf: "IOTA".utf8)
        hello.x8Append(unit.littleEndian)
        hello.x8Append(request.littleEndian)
        hello.x8Append(session.littleEndian)
        hello.x8Append(UInt32(20250402).littleEndian)
        return hello
    }

    func confirms(_ packet: Data) throws -> Bool {
        guard packet.count >= 13, packet.first == 18,
              try packet.x8Value(UInt32.self, at: 1).littleEndian == request,
              try packet.x8Value(UInt32.self, at: 5).littleEndian == session else { return false }
        return true
    }

    func command(_ number: Int, name: String, password: String, sequence: UInt16, fields: [String: Int] = [:]) throws -> Data {
        var request: [String: Any] = ["cmd": number, "pro": name, "user": "admin", "pwd": password]
        if number == 100 { request["devmac"] = "0000" }
        for (key, value) in fields { request[key] = value }
        let json = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .withoutEscapingSlashes])
        guard json.count <= 960 else { throw HK365LANError("X8 控制请求过长。") }
        var body = Data([250])
        body.x8Append(UInt32(json.count + 8).bigEndian)
        body.x8Append(UInt16(0x0a06).littleEndian)
        body.x8Append(UInt16(0x80a0).littleEndian)
        body.x8Append(UInt32(json.count).littleEndian)
        body.append(json)
        body.append(Data(repeating: 0, count: 16 - body.count % 16))
        let encrypted = try crypt(body, key: channelKey, operation: CCOperation(kCCEncrypt))
        var result = Data([13])
        for value in [sequence, 0, sequence, UInt16(9 + encrypted.count), 0, 1] {
            result.x8Append(value.bigEndian)
        }
        result.append(1)
        result.append(encrypted)
        return result
    }

    func message(_ bytes: Data) throws -> Data {
        if bytes.first == 0 { return Data(bytes.dropFirst()) }
        guard bytes.first == 1 else { throw HK365LANError("X8 媒体封装不受支持。") }
        let body = try crypt(Data(bytes.dropFirst()), key: channelKey, operation: CCOperation(kCCDecrypt))
        let count = Int(try body.x8Value(UInt32.self, at: 1).bigEndian)
        guard body.first == 250, count <= body.count - 5 else { throw HK365LANError("X8 媒体报文长度不一致。") }
        return body.subdata(in: 5..<(5 + count))
    }

    static func response(_ bytes: Data) throws -> (command: Int, status: Int)? {
        guard bytes.count >= 8 else { return nil }
        let count = Int(try bytes.x8Value(UInt32.self, at: 4).littleEndian)
        guard count <= bytes.count - 8, count <= 65536 else { throw HK365LANError("X8 控制响应过长。") }
        struct Reply: Decodable {
            let cmd: Int
            let result: Int
        }
        let payload = bytes[8..<(8 + count)].prefix(while: { $0 != 0 })
        guard let reply = try? JSONDecoder().decode(Reply.self, from: payload) else { return nil }
        return (reply.cmd, reply.result)
    }
}

struct HK365LANReceiver {
    private struct Fragments {
        var count: Int
        var pieces: [Int: Data] = [:]
        var created: TimeInterval
    }

    private var groups: [UInt32: Fragments] = [:]
    private var seen: Set<UInt16> = []
    private var base: UInt16 = 0
    private var received: UInt32 = 0
    private var media = Data()

    mutating func statistics() -> Data {
        var packet = Data([13])
        packet.x8Append(base.bigEndian)
        packet.append(contentsOf: [11, 0])
        packet.x8Append(received.bigEndian)
        received = 0
        return packet
    }

    mutating func accept(_ packet: Data, at now: TimeInterval, acknowledge: (Data) throws -> Void) throws -> (UInt8, Data)? {
        guard packet.count > 13, packet[0] == 13, packet[3] < 8 else { return nil }
        let serial = try packet.x8Value(UInt16.self, at: 1).bigEndian
        let channel = packet[3]
        let message = try packet.x8Value(UInt16.self, at: 5).bigEndian
        let length = Int(try packet.x8Value(UInt16.self, at: 7).bigEndian)
        let index = Int(try packet.x8Value(UInt16.self, at: 9).bigEndian)
        let total = Int(try packet.x8Value(UInt16.self, at: 11).bigEndian)
        guard (1...512).contains(total), index < total, length >= 9, length <= 2056, packet.count == length + 5 else { return nil }
        let distance = serial &- base
        let fresh = distance < 2048 && seen.insert(serial).inserted
        while seen.remove(base) != nil { base &+= 1 }
        var ack = Data([13])
        for value in [base, 0x0800, message, serial, UInt16(length - 8)] {
            ack.x8Append(value.bigEndian)
        }
        try acknowledge(ack)
        guard fresh else { return nil }
        received &+= UInt32(length - 8)
        groups = groups.filter { now - $0.value.created < 3 }
        let key = UInt32(channel) << 16 | UInt32(message)
        if groups[key] == nil {
            guard groups.count < 12 else { return nil }
            groups[key] = Fragments(count: total, created: now)
        }
        guard groups[key]?.count == total else { groups.removeValue(forKey: key); return nil }
        let fragment = Data(packet.dropFirst(13))
        if let previous = groups[key]?.pieces[index], previous != fragment {
            groups.removeValue(forKey: key)
            return nil
        }
        groups[key]?.pieces[index] = fragment
        guard groups[key]?.pieces.count == total, let completed = groups.removeValue(forKey: key) else { return nil }
        var body = Data()
        for i in 0..<total {
            guard let bytes = completed.pieces[i] else { return nil }
            body.append(bytes)
        }
        return (channel, body)
    }

    mutating func images(_ bytes: Data) throws -> [Data] {
        guard media.count + bytes.count < 4_194_304 else { media.removeAll(); throw HK365LANError("X8 单帧过大。") }
        media.append(bytes)
        var result: [Data] = []
        let marker = Data([0x55, 0xaa, 0x15, 0xa8])
        while media.count >= 32 {
            guard let start = media.range(of: marker)?.lowerBound else {
                media = Data(media.suffix(3))
                break
            }
            if start != media.startIndex { media = Data(media[start...]) }
            if media.count < 32 { break }
            let count = Int(try media.x8Value(UInt32.self, at: 16).littleEndian)
            guard count <= 2_097_152 else { media = Data(media.dropFirst(4)); continue }
            guard media.count >= count + 32 else { break }
            let frame = media.subdata(in: 32..<(32 + count))
            media = Data(media.dropFirst(count + 32))
            if frame.starts(with: [0xff, 0xd8, 0xff]), let end = frame.range(of: Data([0xff, 0xd9]), options: .backwards) {
                result.append(Data(frame[..<end.upperBound]))
            }
        }
        return result
    }
}
