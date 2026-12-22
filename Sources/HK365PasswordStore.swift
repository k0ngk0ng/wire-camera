import Foundation
import LocalAuthentication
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

    private var phoneQuery: [String: Any] {
        var item = query
        item[kSecAttrService as String] = "com.wirecamera.viewer.hk365.paired"
        return item
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func containsPassword() throws -> Bool {
        try sharedWithPhone() || contains(query)
    }

    func sharedWithPhone() throws -> Bool {
        try contains(phoneQuery)
    }

    private func contains(_ item: [String: Any]) throws -> Bool {
        var request = item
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
        try read(for: value, item: sharedWithPhone() ? phoneQuery : query)
    }

    func readForPhone(for value: String) throws -> String {
        let context = LAContext()
        context.interactionNotAllowed = true
        var item = phoneQuery
        item[kSecUseAuthenticationContext as String] = context
        return try read(for: value, item: item)
    }

    private func read(for value: String, item requestItem: [String: Any]) throws -> String {
        guard matches(value) else { throw CocoaError(.fileReadInvalidFileName) }
        var request = requestItem
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        try check(SecItemCopyMatching(request as CFDictionary, &item))
        guard let data = item as? Data, let password = String(data: data, encoding: .utf8),
              HK365Provisioning.validateDevicePassword(password) == nil else { throw CocoaError(.fileReadCorruptFile) }
        return password
    }

    func save(_ password: String, share: Bool) throws {
        guard HK365Provisioning.validateDevicePassword(password) == nil else { throw CocoaError(.fileWriteUnknown) }
        let destination = share ? phoneQuery : query
        let values: [String: Any] = [
            kSecAttrLabel as String: (share ? "WireCamera · X8 · 已配对设备 · " : "WireCamera · X8 · ") + address,
            kSecValueData as String: Data(password.uppercased().utf8)
        ]
        let item = destination.merging(values) { _, new in new }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(destination as CFDictionary, values as CFDictionary))
        } else {
            try check(status)
        }
        if !share { try remove(phoneQuery) }
    }

    func forget() throws {
        try remove(phoneQuery)
        try remove(query)
    }

    private func remove(_ item: [String: Any]) throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
