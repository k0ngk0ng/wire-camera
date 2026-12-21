import AppKit

@main
final class CameraHK365E2E: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 540), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private lazy var connection = CameraModuleConnection(hk365Store: HK365Store(fileURL: storeURL))
    private let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    private var storeURL: URL { directory.appendingPathComponent("hk365.json") }
    private var saved: Bool { CommandLine.arguments.contains("--saved") }
    private var discoveryOnly: Bool { CommandLine.arguments.contains("--discover") }
    private let interactive = CommandLine.arguments.contains("--setup")
    private let started = Date()
    private var lastStatus = ""
    private var detected = false

    static func main() {
        let app = NSApplication.shared
        let delegate = CameraHK365E2E()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if saved {
            guard CommandLine.arguments.count == 5 else { finish(["arguments": false]); return }
            let store = HK365Store(fileURL: storeURL)
            do {
                try store.save(deviceID: CommandLine.arguments[3], address: nil)
                try store.save(deviceID: CommandLine.arguments[3], address: nil)
            } catch { finish(["create": false]); return }
        }
        window.title = "WireCamera · HK365 X8"
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        connection.present(for: window, listenOnly: discoveryOnly)
        connection.onConfigured = { _ in self.finish(["wrong_ha10_transport": false]) }
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in self.step() }
    }

    private func step() {
        guard let root = window.attachedSheet?.contentView else { NSApp.terminate(nil); return }
        let views = root.subviews
        let picker = views.compactMap { $0 as? NSPopUpButton }.first
        let status = views.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "模块连接状态" }?.stringValue ?? ""
        if status != lastStatus {
            lastStatus = status
            try? Data(status.utf8).write(to: directory.appendingPathComponent("status.txt"), options: .atomic)
        }
        if discoveryOnly {
            if Date().timeIntervalSince(started) > 27 {
                NSLog("X8 discovery datagrams, announcements, candidates: %@", String(describing: connection.localDiscoveryCounts))
                finish(["timeout": false])
                return
            }
            guard let picker, let index = picker.itemTitles.firstIndex(where: { $0.contains("疑似 X8") }) else { return }
            picker.selectItem(at: index)
            picker.sendAction(picker.action, to: picker.target)
            let field = views.first { $0.accessibilityLabel() == "摄像头 IP 地址" } as? NSTextField
            let protected = views.compactMap { $0 as? NSSecureTextField }
            let start = views.compactMap { $0 as? NSButton }.first { $0.title == "连接 Wi-Fi" }
            finish(["candidate_is_local": field.flatMap { HK365Store.privateAddress($0.stringValue) } != nil,
                    "source_not_automatically_trusted": !FileManager.default.fileExists(atPath: storeURL.path),
                    "no_login_or_stream": start?.isHidden == true && protected.allSatisfy { $0.isHidden },
                    "no_configuration_written": connection.writes == 0])
            return
        }
        if saved {
            guard Date().timeIntervalSince(started) < 20 else { finish(["saved_timeout": false]); return }
            guard let picker, let index = picker.itemTitles.firstIndex(where: { $0.contains(CommandLine.arguments[3]) }),
                  let field = views.first(where: { $0.accessibilityLabel() == "摄像头 IP 地址" }) as? NSTextField,
                  let button = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == "核对地址" }) else { return }
            if !detected {
                detected = true
                picker.selectItem(at: index)
                picker.sendAction(picker.action, to: picker.target)
                field.stringValue = "127.0.0.1"
                connection.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                if button.isEnabled { finish(["invalid_ip": false]); return }
                field.stringValue = CommandLine.arguments[4]
                connection.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                button.performClick(nil)
            } else if status.contains("地址可达") {
                let restored = HK365Store(fileURL: storeURL).devices
                let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as? [[String: String]]
                finish(["restored_after_restart": restored.count == 1 && restored.first?.deviceID == CommandLine.arguments[3],
                        "verified_address_saved": restored.first?.address == CommandLine.arguments[4],
                        "no_password_saved": Set(object?.first?.keys.map { $0 } ?? []) == ["deviceID", "address"],
                        "no_ha10_stream": status.contains("暂不支持") && connection.writes == 0])
            }
            return
        }
        if !interactive, !detected, let picker, let index = picker.itemTitles.firstIndex(where: { $0.contains("HK-IOT") }) {
            detected = true
            if picker.indexOfSelectedItem != index {
                picker.selectItem(at: index)
                picker.sendAction(picker.action, to: picker.target)
            }
        }
        if interactive {
            if status.contains("X8 已连接 Wi-Fi") {
                finish(["verified_network_reply": true, "configuration_written": connection.writes > 0,
                        "device_saved": !HK365Store(fileURL: storeURL).devices.isEmpty])
            } else if status.contains("地址可达，已保存") {
                finish(["address_responded": true, "configuration_written": connection.writes > 0,
                        "address_saved": HK365Store(fileURL: storeURL).devices.first?.address != nil])
            }
            return
        }
        if Date().timeIntervalSince(started) > 43 { finish(["timeout": false]); return }
        guard detected, status.contains("X8 蓝牙已连接"),
              let wifi = views.compactMap({ $0 as? NSComboBox }).first,
              let password = views.first(where: { $0.accessibilityLabel() == "Wi-Fi 密码" }) as? NSSecureTextField,
              let device = views.first(where: { $0.accessibilityLabel() == "X8 相机新密码" }) as? NSSecureTextField,
              let isolation = views.compactMap({ $0 as? NSButton }).first(where: { $0.title.contains("禁止 X8 访问外网") }),
              let button = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == "连接 Wi-Fi" }) else { return }
        let changed = { (field: NSTextField) in self.connection.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field)) }
        wifi.stringValue = "WireCamera-E2E"
        password.stringValue = "test-wifi-secret"
        device.stringValue = ""
        changed(device)
        let emptyRejected = !button.isEnabled
        device.stringValue = "ABC321"
        changed(device)
        let blocked = !button.isEnabled && isolation.state == .off
        isolation.performClick(nil)
        let enabled = button.isEnabled
        wifi.stringValue = "WireCamera-Other"
        changed(wifi)
        let reset = !button.isEnabled && isolation.state == .off
        wifi.stringValue = ""
        changed(wifi)
        let checks = [
            "bluetooth_and_gatt_ready": picker?.titleOfSelectedItem?.contains("HK-IOT") == true,
            "masked_passwords": !device.isHidden && device.isEnabled && password.isEnabled,
            "empty_device_password_rejected": emptyRejected,
            "valid_credentials_enabled": enabled,
            "isolation_confirmation_required": blocked,
            "network_change_clears_confirmation": reset,
            "empty_wifi_rejected": !button.isEnabled,
            "no_configuration_written": connection.writes == 0
        ]
        finish(checks)
    }

    private func finish(_ checks: [String: Bool]) {
        let report: [String: Any] = ["passed": checks.values.allSatisfy { $0 }, "checks": checks, "hardware": true,
                                     "mode": discoveryOnly ? "local_broadcast" : (saved ? "saved" : (interactive ? "setup" : "bluetooth")), "timestamp": ISO8601DateFormatter().string(from: Date())]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        connection.finishPreview()
        NSApp.terminate(nil)
    }
}
