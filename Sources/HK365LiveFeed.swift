import Foundation
import CoreMedia

extension HK365Store.Device {
    var phoneID: String {
        "x8:" + CameraRemoteCoding.fingerprint(Data(deviceID.utf8))
    }
}

final class HK365LiveFeed {
    private let link = HK365LANLink()
    private let id: String
    private var receiving = false
    private var authenticated = false
    private var address: String?
    private(set) var phoneAddress: String?
    var phoneConnected: Bool { phoneAddress != nil }
    private var publish: ((Data, UInt8) -> Void)?
    var onStatus: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onVideo: ((CMSampleBuffer) -> Void)?
    var statistics: [String: Int] { link.statistics }

    init(id: String) {
        self.id = id
        link.onStatus = { [weak self] status in
            guard let self else { return }
            if status == "authenticated" { self.authenticated = true }
            self.onStatus?(status)
        }
        link.onError = { [weak self] message in
            guard let self else { return }
            self.stop()
            self.publish?(Data(message.utf8), 3)
            self.onError?(message)
        }
        link.onVideo = { [weak self] sample in self?.onVideo?(sample) }
        link.onJPEG = { [weak self] jpeg in
            guard let self, self.authenticated, self.phoneAddress == self.address else { return }
            self.publish?(jpeg, 1)
        }
    }

    func open(address: String, password: String, force: Bool = false) {
        if let phoneAddress, phoneAddress != address {
            publish?(Data("X8 地址已更改，请重新选择摄像头。".utf8), 3)
            leavePhone()
        }
        if !force && receiving && self.address == address {
            if authenticated { onStatus?("authenticated") }
            return
        }
        self.address = address
        receiving = true
        authenticated = false
        link.open(address: address, deviceID: id, password: password)
    }

    func watch(address: String, credential: HK365PasswordStore, publish: @escaping (Data, UInt8) -> Void) {
        guard !phoneConnected else { return }
        phoneAddress = address
        self.publish = publish
        if receiving && self.address == address { return }
        do {
            let code = try credential.readForPhone(for: address)
            open(address: address, password: code)
        } catch {
            publish(Data("请在 Mac 的 X8 设置中检查手机观看权限。".utf8), 3)
        }
    }

    func leavePreview() {
        onStatus = nil
        onError = nil
        onVideo = nil
        if !phoneConnected { stop() }
    }

    func leavePhone() {
        phoneAddress = nil
        publish = nil
        if onVideo == nil { stop() }
    }

    func stop() {
        link.stop()
        receiving = false
        authenticated = false
        address = nil
    }
}
