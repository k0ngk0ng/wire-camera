import Foundation
import Security

struct HK365PasswordStore {
    private let deviceID: String
    private let address: String

    init?(deviceID: String, address: String?) {
        guard CameraModuleDiscovery.isHK365(deviceID), let address, HK365Store.privateAddress(address) == address else { return nil }
        let primary = HK365Store(fileURL: HK365Store.defaultDirectory.appendingPathComponent("hk365.json"))
        guard primary.devices.contains(where: { $0.deviceID == deviceID && $0.address == address }) else { return nil }
        self.deviceID = deviceID
        self.address = address
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.wirecamera.viewer.hk365.camera",
            kSecAttrAccount as String: deviceID + "@" + address,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func containsPassword() throws -> Bool {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var attributes: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &attributes)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    func matches(_ value: String) -> Bool {
        address == value && HK365Store.privateAddress(value) == value
    }

    func read(for value: String) throws -> String {
        guard matches(value) else { throw CocoaError(.fileReadInvalidFileName) }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        try check(SecItemCopyMatching(request as CFDictionary, &item))
        guard let data = item as? Data, let password = String(data: data, encoding: .utf8),
              HK365Provisioning.validateDevicePassword(password) == nil else { throw CocoaError(.fileReadCorruptFile) }
        return password
    }

    func save(_ password: String) throws {
        guard HK365Provisioning.validateDevicePassword(password) == nil else { throw CocoaError(.fileWriteUnknown) }
        let values: [String: Any] = [
            kSecAttrLabel as String: "WireCamera · X8 · " + address,
            kSecValueData as String: Data(password.uppercased().utf8)
        ]
        let item = query.merging(values) { _, new in new }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, values as CFDictionary))
        } else {
            try check(status)
        }
    }

    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
