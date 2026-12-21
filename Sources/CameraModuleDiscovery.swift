import Foundation

enum CameraModuleDiscovery {
    static func isHK365(_ name: String) -> Bool {
        name.utf8.count == 20 && name.range(of: #"^HK-IOT[A-Za-z0-9]{4}[0-9]{5}[A-Za-z]{5}$"#, options: .regularExpression) != nil
    }

    static func bluetoothName(advertised: String?, cached: String?) -> String? {
        guard let name = advertised.flatMap({ $0.isEmpty ? nil : $0 }) ?? cached else { return nil }
        if name.hasPrefix("LLM_") || name.hasPrefix("AXH_") || isHK365(name) { return name }
        return nil
    }
}
