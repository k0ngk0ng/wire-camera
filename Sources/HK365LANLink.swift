import Foundation
import CoreMedia
import Darwin

private final class HK365LANSocket {
    private let descriptor: Int32
    private let address: UInt32
    private(set) var port: UInt16 = 65530

    init(_ value: String) throws {
        guard let numeric = HK365Store.privateAddress(value), let target = CameraModuleNetworkProtocol.ipv4(numeric),
              let binding = Self.localRoute(to: target) else { throw HK365LANError("X8 地址必须与 Mac 网卡直接相连。") }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw HK365LANError("无法建立 X8 局域网套接字。") }
        var enabled: Int32 = 1
        var local = Self.endpoint(binding, 0)
        guard setsockopt(fd, SOL_SOCKET, SO_DONTROUTE, &enabled, 4) == 0,
              setsockopt(fd, IPPROTO_IP, IP_TTL, &enabled, 4) == 0,
              withUnsafePointer(to: &local, { pointer in
                  pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
              }) else {
            Darwin.close(fd)
            throw HK365LANError("无法绑定到 X8 的本地网卡。")
        }
        address = target
        descriptor = fd
    }

    deinit { Darwin.close(descriptor) }

    private static func localRoute(to target: UInt32) -> UInt32? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var next = head
        while let item = next?.pointee {
            next = item.ifa_next
            guard (item.ifa_flags & UInt32(IFF_UP | IFF_BROADCAST)) == UInt32(IFF_UP | IFF_BROADCAST),
                  let addr = item.ifa_addr, let mask = item.ifa_netmask, addr.pointee.sa_family == AF_INET else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let subnet = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let network = ip & subnet
            guard subnet != 0, (target & subnet) == network, ip != target, network != target, (network | ~subnet) != target else { continue }
            return ip
        }
        return nil
    }

    private static func endpoint(_ ip: UInt32, _ port: UInt16) -> sockaddr_in {
        var endpoint = sockaddr_in()
        endpoint.sin_family = sa_family_t(AF_INET)
        endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        endpoint.sin_addr.s_addr = ip.bigEndian
        endpoint.sin_port = port.bigEndian
        return endpoint
    }

    func send(_ data: Data) throws {
        var endpoint = Self.endpoint(address, port)
        let written = data.withUnsafeBytes { payload in
            withUnsafePointer(to: &endpoint) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(descriptor, payload.baseAddress, payload.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard written == data.count else {
            let code = errno
            if code == EPERM || code == EACCES {
                throw HK365LANError("Mac 拒绝了连接，请检查 WireCamera 的本地网络权限（\(code)）。")
            }
            throw HK365LANError("无法向 X8 发送连接请求（\(code)）。")
        }
    }

    func receive() -> (Data, UInt16)? {
        var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&item, 1, 100) > 0 else { return nil }
        var remote = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var data = Data(count: 8193)
        let count = data.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &remote) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &length)
                }
            }
        }
        guard (1...8192).contains(count), UInt32(bigEndian: remote.sin_addr.s_addr) == address else { return nil }
        return (Data(data.prefix(count)), UInt16(bigEndian: remote.sin_port))
    }

    func selectPeer(_ selected: UInt16) { port = selected }
}

final class HK365LANLink {
    var onStatus: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onJPEG: ((Data) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    private(set) var statistics: [String:Int] = [:]
    private let queue = DispatchQueue(label: "camera.x8.direct", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var readyFrames: [(sample: CMSampleBuffer, jpeg: Data)] = []
    private var scheduled = false
    private var lastStream: (deviceID: String, ended: TimeInterval)?

    func stop() {
        lock.lock()
        generation += 1
        readyFrames.removeAll()
        scheduled = false
        lock.unlock()
    }

    private func active(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == generation
    }

    private func publish(_ token: Int, _ action: @escaping (HK365LANLink) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active(token) else { return }
            action(self)
        }
    }

    private func deliver(_ sample: CMSampleBuffer, jpeg: Data, _ token: Int) {
        lock.lock()
        guard generation == token else { lock.unlock(); return }
        if readyFrames.count >= 5 { readyFrames.removeFirst() }
        readyFrames.append((sample, jpeg))
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { scheduleFrame(token, delay: 0.12) }
    }

    private func scheduleFrame(_ token: Int, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.generation == token else { self.lock.unlock(); return }
            guard !self.readyFrames.isEmpty else {
                self.scheduled = false
                self.lock.unlock()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let first = self.readyFrames.first, now - CMSampleBufferGetPresentationTimeStamp(first.sample).seconds > 0.55 {
                self.readyFrames.removeFirst(self.readyFrames.count - 1)
            }
            let frame = self.readyFrames.removeFirst()
            let delay = self.readyFrames.count >= 3 ? 0.075 : 0.098
            self.lock.unlock()
            self.onVideo?(frame.sample)
            if self.active(token) { self.onJPEG?(frame.jpeg) }
            self.scheduleFrame(token, delay: delay)
        }
    }

    func open(address: String, deviceID: String, password: String?) {
        stop()
        lock.lock()
        let token = generation
        lock.unlock()
        statistics = ["corruptJPEG": 0, "validJPEG": 0]
        queue.async {
            do { try self.run(address, deviceID, password, token) }
            catch { self.publish(token) { $0.onError?(error.localizedDescription) } }
        }
    }

    private func run(_ address: String, _ id: String, _ password: String?, _ token: Int) throws {
        guard active(token) else { return }
        if let password, HK365Provisioning.validateDevicePassword(password) != nil { throw HK365LANError("相机密码格式错误。") }
        if let lastStream, lastStream.deviceID == id {
            while ProcessInfo.processInfo.systemUptime - lastStream.ended < 9 {
                guard active(token) else { return }
                usleep(50_000)
            }
        }
        guard active(token) else { return }
        let codec = try HK365LANProtocol(deviceID: id)
        let socket = try HK365LANSocket(address)
        let request = try codec.portRequest()
        let start = ProcessInfo.processInfo.systemUptime
        var nextAttempt = start
        var matched = false
        var assigned = false
        while active(token) {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - start < 20 else { throw HK365LANError(matched ? "X8 未确认本地连接请求。" : "未从选定 IP 收到匹配 X8 编号的回应。") }
            if now >= nextAttempt {
                let outgoing = assigned ? codec.connectionRequest() : (matched ? request : codec.discovery())
                try socket.send(outgoing)
                if assigned {
                    usleep(80_000)
                    guard active(token) else { return }
                    try socket.send(outgoing)
                }
                nextAttempt = now + (assigned ? 2 : 1.5)
                let type = assigned ? "localRequests" : (matched ? "portRequest" : "discovery")
                publish(token) { $0.statistics[type,default: 0] += 1 }
            }
            guard let (packet, source) = socket.receive(), active(token) else { continue }
            let label = "op\(packet[0])_len\(packet.count)"
            publish(token) { $0.statistics[label,default: 0] += 1 }
            if !matched {
                guard source == socket.port, try codec.matches(packet) else { continue }
                matched = true
                nextAttempt = now + 6.3
                publish(token) { $0.onStatus?("matchedDevice") }
                continue
            }
            if !assigned {
                guard source == socket.port, packet.count == 3, packet[0] == 5 else { continue }
                let port = try packet.x8Value(UInt16.self, at: 1).littleEndian
                guard port > 1023 else { throw HK365LANError("X8 返回的通信端口无效。") }
                socket.selectPeer(port)
                assigned = true
                nextAttempt = now
                publish(token) { $0.onStatus?("assignedPort") }
                continue
            }
            guard source == socket.port, try codec.confirms(packet) else { continue }
            try socket.send(Data([11, 0, 0]))
            publish(token) { $0.onStatus?("peerConfirmed") }
            if let password, active(token) {
                defer { lastStream = (id, ProcessInfo.processInfo.systemUptime) }
                try stream(socket, codec, password.uppercased(), token)
            }
            return
        }
    }

    private func stream(_ socket: HK365LANSocket, _ codec: HK365LANProtocol, _ password: String, _ token: Int) throws {
        var receiver = HK365LANReceiver()
        var peerReady = false
        var loginSent = false
        var authenticated = false
        var nextVideoRequest = TimeInterval.infinity
        var videoRequest: Data?
        var retries = 0
        let connectedAt = ProcessInfo.processInfo.systemUptime
        var lastTime = connectedAt
        var lastFrame = lastTime
        let decoder = CameraModuleVideoSampler()
        var sequence: UInt64 = 0
        while active(token) {
            let now = ProcessInfo.processInfo.systemUptime
            if !loginSent && peerReady && now - connectedAt >= 0.4 {
                try socket.send(codec.command(100, name: "check_user", password: password, sequence: 0))
                loginSent = true
                publish(token) { $0.statistics["loginRequests", default: 0] += 1 }
            }
            if authenticated && now >= nextVideoRequest {
                if let videoRequest {
                    try socket.send(videoRequest)
                    retries += 1
                    publish(token) { $0.statistics["videoRetries", default: 0] += 1 }
                } else {
                    let request = try codec.command(111, name: "stream", password: password, sequence: 1, fields: ["video": 1, "camsmode": 0])
                    try socket.send(request)
                    videoRequest = request
                    publish(token) { $0.statistics["videoRequests", default: 0] += 1 }
                }
                nextVideoRequest = retries < 2 ? now + 1.5 : .infinity
            }
            if now - lastTime >= 1 {
                try socket.send(Data([11, 0, 4]))
                try socket.send(receiver.statistics())
                lastTime = now
            }
            if now - lastFrame > 12 { throw HK365LANError(authenticated ? "已认证，但 X8 未返回有效画面。" : "未收到 X8 认证结果。") }
            guard let (packet, source) = socket.receive(), active(token) else { continue }
            if source != socket.port {
                publish(token) { $0.statistics["differentSourcePort",default: 0] += 1 }
                continue
            }
            if !authenticated {
                let label = "pending\(packet[0])_len\(packet.count)"
                publish(token) { $0.statistics[label,default: 0] += 1 }
            }
            if packet.first == 11 && packet.count == 3 { peerReady = true; try socket.send(Data([12])); continue }
            if packet == Data([12]) { peerReady = true; continue }
            guard loginSent else { continue }
            let arrived = ProcessInfo.processInfo.systemUptime
            guard let (channel, message, blob) = try receiver.accept(packet, at: arrived, acknowledge: socket.send) else { continue }
            guard channel == 0 || (authenticated && channel == 1) else { continue }
            let bytes = try codec.message(blob)
            let name = "channel\(channel)"
            publish(token) { $0.statistics[name,default: 0] += 1 }
            if channel == 0 {
                guard let reply = try HK365LANProtocol.response(bytes) else { continue }
                publish(token) { $0.statistics["response\(reply.command)",default: 0] += 1 }
                if reply.command == 100 && !authenticated {
                    guard reply.status == 0 else { throw HK365LANError("相机未接受机主密码，已停止登录。") }
                    authenticated = true
                    publish(token) { $0.onStatus?("authenticated") }
                    lastFrame = ProcessInfo.processInfo.systemUptime
                    nextVideoRequest = lastFrame + 0.4
                } else if reply.command == 111 && videoRequest != nil {
                    guard reply.status == 0 else { throw HK365LANError("相机未接受本地视频请求。") }
                    nextVideoRequest = .infinity
                }
            } else if authenticated && channel == 1 && videoRequest != nil {
                let images = try receiver.images(bytes, message: message, at: arrived)
                if !images.isEmpty {
                    let counts = ["reordered": receiver.reordered, "skipped": receiver.skipped, "invalid": receiver.invalid, "headers": receiver.headers]
                    publish(token) { $0.statistics.merge(counts) { _, new in new } }
                }
                for jpeg in images {
                    let frame = CameraModuleVideoFrame(format: 4, channel: 0, sequence: sequence, timestamp: UInt64(arrived * 1000), isKeyframe: true, source: 0, offset: 0, payload: jpeg)
                    guard let sample = try? decoder.imageSample(frame) else {
                        publish(token) { $0.statistics["corruptJPEG", default: 0] += 1 }
                        continue
                    }
                    nextVideoRequest = .infinity
                    lastFrame = arrived
                    sequence += 1
                    publish(token) { $0.statistics["validJPEG", default: 0] += 1 }
                    deliver(sample, jpeg: jpeg, token)
                }
            }
        }
    }
}
