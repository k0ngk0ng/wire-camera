import Foundation

final class HK365Store {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WireCamera")

    struct Device: Codable {
        let deviceID: String
        let address: String?
    }

    private let fileURL: URL
    private(set) var devices: [Device] = []

    init(fileURL: URL) {
        self.fileURL = fileURL
        guard let data = try? Data(contentsOf: fileURL), data.count <= 131072,
              let saved = try? JSONDecoder().decode([Device].self, from: data) else { return }
        for device in saved.prefix(128) where CameraModuleDiscovery.isHK365(device.deviceID) {
            guard !devices.contains(where: { $0.deviceID == device.deviceID }) else { continue }
            devices.append(Device(deviceID: device.deviceID, address: device.address.flatMap(Self.privateAddress)))
        }
    }

    func save(deviceID: String, address: String?) throws {
        guard CameraModuleDiscovery.isHK365(deviceID), address == nil || address.flatMap(Self.privateAddress) == address else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var updated = devices
        if let index = updated.firstIndex(where: { $0.deviceID == deviceID }) {
            guard let address else { return }
            updated[index] = Device(deviceID: deviceID, address: address)
        } else {
            guard updated.count < 128 else { throw CocoaError(.fileWriteOutOfSpace) }
            updated.append(Device(deviceID: deviceID, address: address))
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        devices = updated
    }

    static func privateAddress(_ value: String) -> String? {
        guard let address = try? CameraModuleNetworkProtocol.manualAddress(value) else { return nil }
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168) else { return nil }
        return address
    }

    static func checkAddress(_ address: String, completion: @escaping (Bool) -> Void) {
        guard let address = privateAddress(address) else { completion(false); return }
        let ping = Process()
        ping.executableURL = URL(fileURLWithPath: "/sbin/ping")
        ping.arguments = ["-n", "-c", "2", "-W", "1200", "-t", "4", address]
        ping.standardOutput = FileHandle.nullDevice
        ping.standardError = FileHandle.nullDevice
        ping.terminationHandler = { result in
            let reached = result.terminationStatus == 0
            DispatchQueue.main.async { completion(reached) }
        }
        do { try ping.run() } catch { completion(false) }
    }
}
