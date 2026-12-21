import Foundation

enum HK365Provisioning {
    enum Failure: Error {
        case invalidConfiguration
        case invalidReply
    }

    static func validateDevicePassword(_ password: String) -> String? {
        guard password.utf8.count == 6, password.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return "请为 X8 设置 6 位相机密码，只使用数字和字母 A–F。"
        }
        return nil
    }

    static func packets(deviceID: String, ssid: String, password: String, devicePassword: String, region: String, limit: Int) throws -> [Data] {
        guard CameraModuleDiscovery.isHK365(deviceID), (20...512).contains(limit),
              CameraModuleProtocol.validateCredentials(ssid: ssid, password: password) == nil,
              validateDevicePassword(devicePassword) == nil,
              region.utf8.count == 2, region.allSatisfy({ $0.isASCII && $0.isUppercase }) else { throw Failure.invalidConfiguration }
        let message: [String: Any] = ["pro": "ble_config", "appCom": "hk365", "did": deviceID, "idsvr": 0, "region": region,
                                      "devDefPwd": devicePassword.uppercased(), "ssid": ssid, "passwd": password]
        let bytes = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
        var result = [bytes.prefix(limit)]
        var remainder = bytes.dropFirst(limit)
        while !remainder.isEmpty {
            let payload = remainder.prefix(limit - 1)
            result.append(Data([UInt8(result.count - 1)]) + payload)
            remainder = remainder.dropFirst(payload.count)
        }
        return result
    }

    static func connected(_ status: Int) -> Bool { status == 2 || status == 3 }

    static func message(for status: Int) -> String {
        switch status {
        case 0: return "X8 已收到配置，正在等待连接。"
        case 1: return "X8 正在连接 Wi-Fi…"
        case 2, 3: return "X8 已连接 Wi-Fi。尚未建立视频连接。"
        case 100: return "X8 未能通过 Wi-Fi 验证，请检查密码。"
        case 101: return "X8 未接受设备标识。"
        case 102: return "X8 无法连接互联网。"
        case 103: return "X8 无法连接厂商的视频服务。"
        case 104: return "X8 未能获取连接密钥。"
        case 105: return "X8 报告图像传感器异常。"
        case 106: return "X8 的存储卡处于只读状态。"
        case 107: return "X8 报告存储卡异常。"
        case 108: return "X8 报告配置文件异常。"
        default: return "X8 配网状态未知。"
        }
    }

    struct Replies {
        private struct Reply: Decodable {
            let pro: String
            let did: String?
            let status: Int
        }

        private var data = Data()
        private var depth = 0
        private var quoted = false
        private var escaped = false

        mutating func append(_ fragment: Data, deviceID: String) throws -> [Int] {
            do {
                guard !fragment.isEmpty else { throw Failure.invalidReply }
                var statuses: [Int] = []
                for byte in fragment {
                    if data.isEmpty {
                        if [9, 10, 13, 32].contains(byte) { continue }
                        guard byte == 123 else { throw Failure.invalidReply }
                    }
                    guard data.count < 4096 else { throw Failure.invalidReply }
                    data.append(byte)
                    if escaped { escaped = false; continue }
                    if quoted && byte == 92 { escaped = true; continue }
                    if byte == 34 { quoted.toggle(); continue }
                    guard !quoted else { continue }
                    if byte == 123 { depth += 1 }
                    if byte == 125 { depth -= 1 }
                    guard depth == 0 else { continue }
                    let reply = try JSONDecoder().decode(Reply.self, from: data)
                    guard reply.pro == "ble_config", reply.did == nil || reply.did == deviceID,
                          (0...3).contains(reply.status) || (100...108).contains(reply.status) else { throw Failure.invalidReply }
                    statuses.append(reply.status)
                    data.removeAll(keepingCapacity: true)
                }
                return statuses
            } catch {
                self = Replies()
                throw Failure.invalidReply
            }
        }
    }
}
