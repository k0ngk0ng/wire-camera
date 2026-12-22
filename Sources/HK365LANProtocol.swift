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
    private var pending: [UInt16: (bytes: Data, arrived: TimeInterval)] = [:]
    private var nextMessage: UInt16?
    private var remaining = 0
    private var media = Data()
    private(set) var reordered = 0
    private(set) var skipped = 0
    private(set) var invalid = 0
    private(set) var headers = 0

    mutating func statistics() -> Data {
        var packet = Data([13])
        packet.x8Append(base.bigEndian)
        packet.append(contentsOf: [11, 0])
        packet.x8Append(received.bigEndian)
        received = 0
        return packet
    }

    mutating func accept(_ packet: Data, at now: TimeInterval, acknowledge: (Data) throws -> Void) throws -> (UInt8, UInt16, Data)? {
        guard packet.count > 13, packet[0] == 13, packet[3] < 8 else { return nil }
        let serial = try packet.x8Value(UInt16.self, at: 1).bigEndian
        let channel = packet[3]
        let message = try packet.x8Value(UInt16.self, at: 5).bigEndian
        let length = Int(try packet.x8Value(UInt16.self, at: 7).bigEndian)
        let index = Int(try packet.x8Value(UInt16.self, at: 9).bigEndian)
        let total = Int(try packet.x8Value(UInt16.self, at: 11).bigEndian)
        guard (1...512).contains(total), index < total, length >= 9, length <= 2056, packet.count == length + 5 else { return nil }
        let distance = serial &- base
        if (2048..<32768).contains(distance) {
            base = serial &- 1024
            seen = seen.filter { $0 &- base <= 1024 }
        }
        let fresh = distance < 32768 && seen.insert(serial).inserted
        while seen.remove(base) != nil { base &+= 1 }
        var ack = Data([13])
        for value in [base, 0x0800, message, serial, UInt16(length - 8)] {
            ack.x8Append(value.bigEndian)
        }
        try acknowledge(ack)
        guard fresh else { return nil }
        received &+= UInt32(length - 8)
        if total == 1 { return (channel, message, Data(packet.dropFirst(13))) }
        let key = UInt32(channel) << 16 | UInt32(message)
        if groups[key] == nil {
            groups = groups.filter { now - $0.value.created < 1.5 }
            if groups.count >= 48, let oldest = groups.min(by: { $0.value.created < $1.value.created }) {
                groups.removeValue(forKey: oldest.key)
            }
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
        return (channel, message, body)
    }

    mutating func images(_ bytes: Data, message: UInt16, at now: TimeInterval) throws -> [Data] {
        guard !bytes.isEmpty, bytes.count <= 65_536 else { return [] }
        var next = nextMessage ?? (message < 16 ? 0 : message)
        let ahead = message &- next
        guard ahead < 32768, pending[message] == nil else { return [] }
        if ahead != 0 { reordered += 1 }
        pending[message] = (bytes, now)
        var result: [Data] = []
        while !pending.isEmpty {
            if let block = pending.removeValue(forKey: next) {
                next &+= 1
                if let jpeg = try appendBlock(block.bytes) { result.append(jpeg) }
                continue
            }
            guard pending.count >= 48 || pending.values.contains(where: { now - $0.arrived >= 0.35 }),
                  let closest = pending.keys.min(by: { $0 &- next < $1 &- next }) else { break }
            skipped += Int(closest &- next)
            media.removeAll(keepingCapacity: true)
            remaining = 0
            next = closest
        }
        nextMessage = next
        return result
    }

    private mutating func appendBlock(_ bytes: Data) throws -> Data? {
        if bytes.count == 32 && bytes.starts(with: [0x55, 0xaa, 0x15, 0xa8]) {
            headers += 1
            if remaining > 0 { invalid += 1 }
            media.removeAll(keepingCapacity: true)
            let count = Int(try bytes.x8Value(UInt32.self, at: 16).littleEndian)
            remaining = (4...2_097_152).contains(count) ? count : 0
            return nil
        }
        guard remaining > 0 else { return nil }
        guard bytes.count <= remaining, !media.isEmpty || bytes.starts(with: [0xff,0xd8,0xff]) else {
            invalid += 1
            remaining = 0
            media.removeAll(keepingCapacity: true)
            return nil
        }
        media.append(bytes)
        remaining -= bytes.count
        guard remaining == 0 else { return nil }
        defer { media.removeAll(keepingCapacity: true) }
        guard let end = media.suffix(5).range(of: Data([0xff,0xd9]), options: .backwards) else {
            invalid += 1
            return nil
        }
        return Data(media[..<end.upperBound])
    }
}
