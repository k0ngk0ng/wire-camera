import Foundation

@main
struct CameraHK365Check {
    static func main() throws {
        let name = "HK-IOTA00112345ABCDE"
        var checks: [String: Bool] = [:]
        func check(_ label: String, _ condition: Bool) { checks[label] = condition }
        func rejects(_ label: String, _ operation: () throws -> Void) {
            do { try operation(); check(label, false) }
            catch { check(label, true) }
        }
        func packets(_ limit: Int, ssid: String = "Lab", password: String = "wifi-test", device: String = "A0B1C2") throws -> [Data] {
            try HK365Provisioning.packets(deviceID: name, ssid: ssid, password: password, devicePassword: device, region: "CN", limit: limit)
        }
        check("discover", CameraModuleDiscovery.bluetoothName(advertised: name, cached: "LLM_OLD") == name)
        check("cached", CameraModuleDiscovery.bluetoothName(advertised: nil, cached: name) == name)
        check("conflict", CameraModuleDiscovery.bluetoothName(advertised: "Keyboard", cached: name) == nil)
        for invalid in ["HK-IOT", "HK-IOTABCDE", "HK-IOTA00112345ABC12", name + "\n", "LLM_HA10_TEST", "HK-IOTA001١٢٣٤٥ABCDE"] {
            check("invalid_name_\(checks.count)", !CameraModuleDiscovery.isHK365(invalid))
            rejects("wrong_target_\(checks.count)") {
                _ = try HK365Provisioning.packets(deviceID: invalid, ssid: "Lab", password: "", devicePassword: "BCA012", region: "CN", limit: 20)
            }
        }
        let expected = Data(#"{"appCom":"hk365","devDefPwd":"A0B1C2","did":"HK-IOTA00112345ABCDE","idsvr":0,"passwd":"wifi-test","pro":"ble_config","region":"CN","ssid":"Lab"}"#.utf8)
        for limit in [20, expected.count - 1, expected.count, 185, 512] {
            let parts = try packets(limit)
            var rebuilt = Data()
            for (index, part) in parts.enumerated() {
                check("size_\(limit)_\(index)", !part.isEmpty && (index == parts.count - 1 ? part.count <= limit : part.count == limit))
                if index > 0 {
                    check("sequence_\(limit)_\(index)", part.first == UInt8(index - 1) && part.count > 1)
                    rebuilt.append(part.dropFirst())
                } else { rebuilt.append(part) }
            }
            check("bytes_\(limit)", rebuilt == expected)
        }
        let text = "客厅 \\\"01\""
        let parts = try packets(20, ssid: text, password: "")
        let body = parts.dropFirst().reduce(into: parts[0]) { $0.append($1.dropFirst()) }
        let fields = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        check("ssid_roundtrip", fields["ssid"] as? String == text && fields["passwd"] as? String == "")
        for limit in [0, 1, 19, 513] { rejects("invalid_mtu_\(limit)") { _ = try packets(limit) } }
        rejects("empty_ssid") { _ = try packets(20, ssid: "") }
        rejects("too_long_ssid") { _ = try packets(20, ssid: String(repeating: "中", count: 11)) }
        rejects("invalid_password") { _ = try packets(20, password: "123") }
        for value in ["", "12345", "1234567", "A1234G", "12345\n"] {
            rejects("invalid_device_password_\(checks.count)") { _ = try packets(20, device: value) }
        }
        var replies = HK365Provisioning.Replies()
        func feed(_ value: String) throws -> [Int] { try replies.append(Data(value.utf8), deviceID: name) }
        let success = #"{"pro":"ble_config","did":"HK-IOTA00112345ABCDE","sysver":"x}\"{中","status":2}"#
        for byte in success.utf8.dropLast() {
            if try !replies.append(Data([byte]), deviceID: name).isEmpty { check("premature", false) }
        }
        check("fragmented_success", try feed("}") == [2])
        check("multiple", try feed(" {\"pro\":\"ble_config\",\"status\":0}\r\n{\"pro\":\"ble_config\",\"status\":1}") == [0, 1])
        for code in [0, 1, 2, 3] + Array(100...108) {
            check("status_\(code)", try feed("{\"pro\":\"ble_config\",\"status\":\(code)}") == [code])
            check("success_only_after_join_\(code)", HK365Provisioning.connected(code) == (code == 2 || code == 3))
        }
        for invalid in ["", "[]", "{bad}", #"{ "pro":"ble_config","status":true}"#, #"{"pro":"bad","status":2}"#, #"{"pro":"ble_config"}"#, #"{"pro":"ble_config","status":2,"did":"other"}"#, #"{"pro":"ble_config","status":9}"#, "{" + String(repeating: "a", count: 4096)] {
            rejects("invalid_response_\(checks.count)") { _ = try feed(invalid) }
            check("recover_\(checks.count)", try feed(success) == [2])
        }
        check("incomplete", try feed("{\"pro\":") == [])
        replies = HK365Provisioning.Replies()
        check("reset", try feed(success) == [2])
        let failed = checks.filter { !$0.value }.keys.sorted()
        let report: [String: Any] = ["passed": failed.isEmpty, "checks": checks, "hardware": false]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("HK365 checks: \(checks.count), failed: \(failed)")
        if !failed.isEmpty { exit(1) }
    }
}
