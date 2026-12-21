import CoreMedia
import Darwin
import Foundation

final class HK365LocalPeer {
    private static let port: UInt16 = 65530
    private var receiver: DispatchSourceRead?
    private var generation = 0
    private var observations: [String: TimeInterval] = [:]
    private var matches: Set<String> = []
    private(set) var datagrams = 0
    private(set) var announcements = 0
    var onCandidate: ((String) -> Void)?

    func listen() throws {
        _ = try bindReceiver(port: Self.port, localPort: nil)
    }

    func stop() {
        generation += 1
        receiver?.cancel()
        receiver = nil
        observations.removeAll()
        matches.removeAll()
    }

    deinit { stop() }

    private func bindReceiver(port: UInt16, localPort: UInt16?) throws -> UInt16 {
        stop()
        datagrams = 0
        announcements = 0
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(.ENOSPC) }
        var listening = false
        defer { if !listening { Darwin.close(fd) } }
        var enabled: Int32 = 1
        guard setsockopt(fd, IPPROTO_IP, IP_RECVDSTADDR, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        var endpoint = sockaddr_in()
        endpoint.sin_family = sa_family_t(AF_INET)
        endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        endpoint.sin_port = port.bigEndian
        endpoint.sin_addr.s_addr = localPort == nil ? INADDR_ANY : UInt32(INADDR_LOOPBACK).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &endpoint) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE) }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        let turn = generation
        source.setEventHandler { [weak self] in
            guard let self else { return }
            for _ in 0..<24 {
                guard self.generation == turn, self.receive(fd, localPort: localPort) else { break }
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        receiver = source
        listening = true
        source.resume()
        return UInt16(bigEndian: endpoint.sin_port)
    }

    private func receive(_ fd: Int32, localPort: UInt16?) -> Bool {
        var sender = sockaddr_in()
        var control = (cmsghdr(), in_addr())
        var buffer = Data(count: localPort == nil ? 18 : 1024)
        var flags: Int32 = 0
        let count = buffer.withUnsafeMutableBytes { payload in
            var iov = iovec(iov_base: payload.baseAddress, iov_len: payload.count)
            return withUnsafeMutablePointer(to: &iov) { vector in
                withUnsafeMutableBytes(of: &control) { ancillary in
                    withUnsafeMutableBytes(of: &sender) { address in
                        var header = msghdr(msg_name: address.baseAddress, msg_namelen: socklen_t(address.count), msg_iov: vector, msg_iovlen: 1, msg_control: ancillary.baseAddress, msg_controllen: socklen_t(ancillary.count), msg_flags: 0)
                        let received = recvmsg(fd, &header, 0)
                        flags = header.msg_flags
                        return received
                    }
                }
            }
        }
        guard count >= 0 else { return false }
        datagrams += 1
        guard count > 0, flags & (MSG_TRUNC | MSG_CTRUNC) == 0,
              control.0.cmsg_level == IPPROTO_IP, control.0.cmsg_type == IP_RECVDSTADDR,
              UInt16(bigEndian: sender.sin_port) == (localPort ?? Self.port) else { return true }
        let address = UInt32(bigEndian: sender.sin_addr.s_addr)
        let destination = UInt32(bigEndian: control.1.s_addr)
        if localPort == nil {
            guard destination == UInt32.max, Self.onLink(address) else { return true }
        } else {
            guard address == INADDR_LOOPBACK, destination == INADDR_LOOPBACK else { return true }
        }
        let ip = [24, 16, 8, 0].map { String((address >> $0) & 255) }.joined(separator: ".")
        if count == 17 && buffer.starts(with: [0x03, 0x29]) {
            announcements += 1
            let now = ProcessInfo.processInfo.systemUptime
            observations = observations.filter { now - $0.value < 16 }
            guard matches.count < 32, !matches.contains(ip) else { return true }
            if let first = observations[ip] {
                if now - first >= 3 {
                    matches.insert(ip)
                    onCandidate?(ip)
                }
            } else if observations.count < 64 {
                observations[ip] = now
            }
        }
        #if X8_SIMULATOR
        if localPort != nil && matches.contains(ip) { acceptSimulatedFrame(Data(buffer.prefix(count))) }
        #endif
        return true
    }

    private static func onLink(_ ip: UInt32) -> Bool {
        guard ip >> 24 == 10 || ip >> 20 == 0xac1 || ip >> 16 == 0xc0a8 else { return false }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var current = list
        while let interface = current?.pointee {
            current = interface.ifa_next
            guard interface.ifa_flags & UInt32(IFF_UP | IFF_BROADCAST) == UInt32(IFF_UP | IFF_BROADCAST),
                  let local = interface.ifa_addr, local.pointee.sa_family == AF_INET, let mask = interface.ifa_netmask else { continue }
            let network = UInt32(bigEndian: mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            let host = UInt32(bigEndian: local.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            if network != 0 && ip != host && (ip & network) == (host & network) && ip != (host & network) && ip != (host | ~network) { return true }
        }
        return false
    }

    #if X8_SIMULATOR
    private let decoder = CameraModuleVideoSampler()
    private let pcm = HK365SimulationAudio()
    private var sequence: UInt64 = 0
    private var samples: Int64 = 0
    private var jpeg = Data()
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?

    func simulate(sourcePort: UInt16) throws -> UInt16 {
        try bindReceiver(port: 0, localPort: sourcePort)
    }

    private func acceptSimulatedFrame(_ data: Data) {
        let first = data.starts(with: [0xff, 0xd8, 0xff])
        if first || !jpeg.isEmpty {
            if first { jpeg.removeAll(keepingCapacity: true) }
            guard jpeg.count + data.count <= 65507 else { jpeg.removeAll(); return }
            jpeg.append(data)
            guard jpeg.suffix(2) == Data([0xff, 0xd9]) else { return }
            defer { jpeg.removeAll(keepingCapacity: true) }
            let frame = CameraModuleVideoFrame(format: 4, channel: 0, sequence: sequence, timestamp: UInt64(samples * 1000 / 8000), isKeyframe: true, source: 0, offset: 0, payload: jpeg)
            if let sample = try? decoder.imageSample(frame) {
                sequence += 1
                onVideo?(sample)
            }
        } else if data.count == 508, let sample = pcm.buffer(data, time: samples) {
            samples += 254
            onAudio?(sample)
        }
    }
    #endif
}
