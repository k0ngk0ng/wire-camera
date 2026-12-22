import AppKit
import CoreBluetooth
import CoreLocation
import CoreWLAN

final class CameraModuleConnection: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CLLocationManagerDelegate, NSWindowDelegate, NSTextFieldDelegate, NSComboBoxDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 470), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "连接摄像头模块")
    private let modulePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scanButton = NSButton(title: "重新扫描", target: nil, action: nil)
    private let wifiName = NSComboBox()
    private let wifiRefresh = NSButton(title: "刷新", target: nil, action: nil)
    private let wifiLabel = NSTextField(labelWithString: "Wi-Fi")
    private let passwordLabel = NSTextField(labelWithString: "密码")
    private let password = WiFiPasswordField(frame: .zero)
    private let devicePassword = WiFiPasswordField(frame: .zero)
    private let rememberPassword = NSButton(checkboxWithTitle: "记住相机密码", target: nil, action: nil)
    private let forgetPassword = NSButton(title: "忘记密码", target: nil, action: nil)
    private let sharePhone = NSButton(checkboxWithTitle: "允许已配对的手机观看", target: nil, action: nil)
    private var previouslyShared = false
    private var credential: HK365PasswordStore?
    private var pendingPassword: String?
    private var showSaveError = false
    private(set) var hasSavedPassword = false
    private(set) var usedSavedPassword = false
    private(set) var savedAfterFirstFrame = false
    private(set) var keychainError: Int?
    var allowsSavedPassword = true
    private let devicePasswordLabel = NSTextField(labelWithString: "X8 相机新密码")
    private let pairingNotice = NSTextField(wrappingLabelWithString: "蓝牙配网消息含明文密码，请在可信环境中操作。")
    private let ipAddress = NSTextField()
    private let findButton = NSButton(title: "查找", target: nil, action: nil)
    private lazy var findBeforePassword = findButton.trailingAnchor.constraint(equalTo: devicePassword.leadingAnchor, constant: -18)
    private lazy var localPasswordPosition = [
        devicePassword.leadingAnchor.constraint(equalTo: wifiName.leadingAnchor),
        devicePassword.trailingAnchor.constraint(equalTo: wifiName.trailingAnchor),
        devicePassword.centerYAnchor.constraint(equalTo: wifiName.centerYAnchor)
    ]
    private let status = NSTextField(wrappingLabelWithString: "正在准备蓝牙…")
    private let connectButton = NSButton(title: "连接 Wi-Fi", target: nil, action: nil)
    private let cancelButton = NSButton(title: "关闭", target: nil, action: nil)
    private var manager: CBCentralManager?
    private let location = CLLocationManager()
    private var locationRequested = false
    private var modules: [CBPeripheral] = []
    private var moduleNames: [UUID: String] = [:]
    private var networkModules: [CameraModuleNetworkDevice] = []
    private var manualAddresses: [String: String] = [:]
    private var manualSearching = false
    private var selectedNetworkCandidate: CameraModuleNetworkDevice?
    private let networkScanner = CameraModuleNetwork()
    private var networkScanning = false
    private var bluetoothIssue: String?
    private var selected: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var responseCharacteristics: [CBCharacteristic] = []
    private var subscriptions: Set<String> = []
    private var ready = false
    private var busy = false
    private var networkConnecting = false
    private var configured = false
    private var configuredIdentity: CameraModuleIdentity?
    private var scanning = false
    private var pendingPackets: [Data] = []
    private var assembler = CameraModulePacketAssembler()
    private var request = 0
    private var scanRequest = 0
    private var wifiRequest = 0
    private var hk365ID: String?
    private var savedHK365ID: String?
    private let hk365Store: HK365Store
    private let localPeer = HK365LocalPeer()
    var localDiscoveryCounts: [Int] { [localPeer.datagrams, localPeer.announcements, localCandidates.count] }
    private var localCandidates: Set<String> = []
    private var selectedCandidateIP: String?
    private var hk365Sent = false
    private var hk365Replies = HK365Provisioning.Replies()
    private(set) var writes = 0
    private var testTimer: Timer?
    private var testOpenedFromMainWindow = false
    private var presented = false
    private let knownIdentifiers: [UUID]
    var onConfigured: ((CameraModuleIdentity) -> Void)?
    var onLocalPreview: ((String, String, String) -> Void)?
    var onSharingChanged: (() -> Void)?
    var onCancelNetwork: (() -> Void)?
    var onNetworkFound: ((CameraModuleNetworkDevice, String?) -> Void)?

    init(knownIdentifiers: [UUID] = [], hk365Store: HK365Store) {
        self.knownIdentifiers = knownIdentifiers
        self.hk365Store = hk365Store
        super.init()
        location.delegate = self
        buildPanel()
    }

    func present(for parent: NSWindow, existingDeviceID: String? = nil, savedDevices: [CameraModuleNetworkDevice] = [], listenOnly: Bool = false, localDeviceID: String? = nil) {
        presented = true
        panel.title = localDeviceID == nil ? "添加摄像头" : "X8 设置"
        heading.stringValue = localDeviceID == nil ? "连接摄像头模块" : "X8 设置"
        for device in savedDevices {
            manualAddresses[device.deviceID] = device.address
            if let index = networkModules.firstIndex(where: { $0.deviceID == device.deviceID }) { networkModules[index] = device }
            else { networkModules.append(device) }
        }
        if panel.sheetParent == nil { parent.beginSheet(panel) }
        panel.makeKeyAndOrderFront(nil)
        if let localDeviceID, hk365Store.devices.contains(where: { $0.deviceID == localDeviceID }) {
            rebuildModulePicker(selecting: "hk365:\(localDeviceID)")
            selectModule()
            panel.makeFirstResponder(devicePassword)
            return
        }
        if listenOnly {
            status.stringValue = "正在等待 X8 局域网广播…"
            scanButton.isEnabled = false
            listenForX8(scan: scanRequest)
            return
        }
        if let existingDeviceID {
            modulePicker.removeAllItems()
            modulePicker.addItem(withTitle: existingDeviceID)
            beginNetworkConnection(CameraModuleIdentity(deviceID: existingDeviceID, salt: ""))
            return
        }
        startScan()
        refreshWiFi()
    }

    private func buildPanel() {
        panel.title = "添加摄像头"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        guard let root = panel.contentView else { return }
        let title = heading
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let moduleLabel = NSTextField(labelWithString: "摄像头")
        let ipLabel = NSTextField(labelWithString: "IP 地址")
        for label in [moduleLabel, wifiLabel, passwordLabel, ipLabel, devicePasswordLabel] {
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 13)
        }
        modulePicker.addItem(withTitle: "正在扫描…")
        modulePicker.isEnabled = false
        modulePicker.target = self
        modulePicker.action = #selector(selectModule)
        modulePicker.setAccessibilityLabel("摄像头模块")
        scanButton.target = self
        scanButton.action = #selector(scanAgain)
        wifiName.isEditable = true
        wifiName.completes = true
        wifiName.delegate = self
        wifiName.placeholderString = "选择或输入 2.4 GHz Wi-Fi 名称"
        wifiName.setAccessibilityLabel("Wi-Fi 名称")
        wifiRefresh.target = self
        wifiRefresh.action = #selector(refreshWiFi)
        password.delegate = self
        password.placeholderString = "Wi-Fi 密码"
        password.setAccessibilityLabel("Wi-Fi 密码")
        devicePassword.delegate = self
        devicePassword.placeholderString = "6 位数字或 A–F"
        devicePassword.setAccessibilityLabel("X8 相机新密码")
        rememberPassword.toolTip = "首次出图后保存在本机钥匙串"
        sharePhone.target = self
        sharePhone.action = #selector(changeSharing)
        rememberPassword.target = self
        rememberPassword.action = #selector(changeRemembering)
        forgetPassword.target = self
        forgetPassword.action = #selector(removeSavedPassword)
        pairingNotice.font = .systemFont(ofSize: 12)
        pairingNotice.textColor = .systemOrange
        ipAddress.delegate = self
        ipAddress.placeholderString = "例如 192.168.1.100"
        ipAddress.setAccessibilityLabel("摄像头 IP 地址")
        findButton.target = self
        findButton.action = #selector(findModule)
        findButton.setAccessibilityLabel("按 IP 查找摄像头")
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.setAccessibilityLabel("模块连接状态")
        connectButton.target = self
        connectButton.action = #selector(connectWiFi)
        connectButton.keyEquivalent = "\r"
        connectButton.isEnabled = false
        cancelButton.target = self
        cancelButton.action = #selector(closePanel)
        cancelButton.keyEquivalent = "\u{1b}"
        for view in [title, moduleLabel, modulePicker, scanButton, wifiLabel, wifiName, wifiRefresh, passwordLabel, password, ipLabel, ipAddress, findButton, devicePasswordLabel, devicePassword, rememberPassword, forgetPassword, sharePhone, pairingNotice, status, cancelButton, connectButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let findTrailing = findButton.trailingAnchor.constraint(equalTo: scanButton.trailingAnchor)
        findTrailing.priority = .defaultHigh
        let deviceLeading = devicePassword.leadingAnchor.constraint(equalTo: password.leadingAnchor)
        let deviceTrailing = devicePassword.trailingAnchor.constraint(equalTo: password.trailingAnchor)
        let deviceCenter = devicePassword.centerYAnchor.constraint(equalTo: ipAddress.centerYAnchor)
        deviceLeading.priority = .defaultHigh
        deviceTrailing.priority = .defaultHigh
        deviceCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 26),
            moduleLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            moduleLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 26),
            modulePicker.leadingAnchor.constraint(equalTo: moduleLabel.leadingAnchor),
            modulePicker.topAnchor.constraint(equalTo: moduleLabel.bottomAnchor, constant: 8),
            modulePicker.trailingAnchor.constraint(equalTo: scanButton.leadingAnchor, constant: -12),
            scanButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            scanButton.widthAnchor.constraint(equalToConstant: 88),
            scanButton.centerYAnchor.constraint(equalTo: modulePicker.centerYAnchor),
            wifiLabel.leadingAnchor.constraint(equalTo: moduleLabel.leadingAnchor),
            wifiLabel.topAnchor.constraint(equalTo: modulePicker.bottomAnchor, constant: 23),
            wifiName.leadingAnchor.constraint(equalTo: wifiLabel.leadingAnchor),
            wifiName.topAnchor.constraint(equalTo: wifiLabel.bottomAnchor, constant: 8),
            wifiName.widthAnchor.constraint(equalToConstant: 300),
            wifiRefresh.leadingAnchor.constraint(equalTo: wifiName.trailingAnchor, constant: 8),
            wifiRefresh.centerYAnchor.constraint(equalTo: wifiName.centerYAnchor),
            passwordLabel.leadingAnchor.constraint(equalTo: password.leadingAnchor),
            passwordLabel.centerYAnchor.constraint(equalTo: wifiLabel.centerYAnchor),
            password.leadingAnchor.constraint(equalTo: wifiRefresh.trailingAnchor, constant: 18),
            password.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            password.centerYAnchor.constraint(equalTo: wifiName.centerYAnchor),
            ipLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            ipLabel.topAnchor.constraint(equalTo: wifiName.bottomAnchor, constant: 22),
            ipAddress.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            ipAddress.topAnchor.constraint(equalTo: ipLabel.bottomAnchor, constant: 8),
            ipAddress.trailingAnchor.constraint(equalTo: findButton.leadingAnchor, constant: -12),
            findTrailing,
            findButton.widthAnchor.constraint(equalTo: scanButton.widthAnchor),
            findButton.centerYAnchor.constraint(equalTo: ipAddress.centerYAnchor),
            devicePasswordLabel.leadingAnchor.constraint(equalTo: devicePassword.leadingAnchor),
            devicePasswordLabel.bottomAnchor.constraint(equalTo: devicePassword.topAnchor, constant: -8),
            deviceLeading,
            deviceTrailing,
            deviceCenter,
            rememberPassword.leadingAnchor.constraint(equalTo: wifiName.trailingAnchor, constant: 18),
            rememberPassword.centerYAnchor.constraint(equalTo: wifiName.centerYAnchor),
            forgetPassword.leadingAnchor.constraint(equalTo: rememberPassword.leadingAnchor),
            forgetPassword.centerYAnchor.constraint(equalTo: wifiName.centerYAnchor),
            sharePhone.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            sharePhone.centerYAnchor.constraint(equalTo: connectButton.centerYAnchor),
            sharePhone.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -12),
            status.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            status.topAnchor.constraint(equalTo: ipAddress.bottomAnchor, constant: 22),
            pairingNotice.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            pairingNotice.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            pairingNotice.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            connectButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            connectButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            cancelButton.trailingAnchor.constraint(equalTo: connectButton.leadingAnchor, constant: -12),
            cancelButton.centerYAnchor.constraint(equalTo: connectButton.centerYAnchor)
        ])
        updateControls()
    }

    private var configurationError: String? {
        CameraModuleProtocol.validateCredentials(ssid: wifiName.stringValue, password: password.stringValue)
            ?? (hk365ID == nil ? nil : HK365Provisioning.validateDevicePassword(devicePassword.stringValue))
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === ipAddress {
            if savedHK365ID != nil && !busy { status.stringValue = "核对后将保存可达的局域网地址。" }
            updateControls()
            return
        }
        configured = false
        if ready, !busy {
            status.stringValue = configurationError ?? "蓝牙已连接，可以发送 Wi-Fi 配置。"
        }
        updateControls()
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { self.updateControls() }
    }

    @objc private func changeSharing() {
        if !rememberPassword.isHidden && sharePhone.state == .on { rememberPassword.state = .on }
        updateControls()
    }

    @objc private func changeRemembering() {
        if rememberPassword.state == .off { sharePhone.state = .off }
        updateControls()
    }

    private func updateControls() {
        modulePicker.isEnabled = !busy && hasDevices
        scanButton.isEnabled = !busy
        ipAddress.isEnabled = !busy && selectedCandidateIP == nil
        let saved = savedHK365ID != nil
        let candidate = selectedCandidateIP != nil
        let localLogin = saved && onLocalPreview != nil
        findButton.isHidden = candidate
        let address = saved ? HK365Store.privateAddress(ipAddress.stringValue) : try? CameraModuleNetworkProtocol.manualAddress(ipAddress.stringValue)
        findButton.isEnabled = !busy && !candidate && address != nil
        findButton.title = manualSearching ? "查找中…" : (saved ? "核对地址" : "查找")
        connectButton.isHidden = (saved && !localLogin) || candidate
        let canEdit = !busy && !configured && !hk365Sent && !saved && !candidate && configuredIdentity == nil && selectedNetworkCandidate == nil
        wifiName.isEnabled = canEdit
        password.isEnabled = canEdit
        wifiRefresh.isEnabled = canEdit
        devicePassword.isEnabled = (canEdit && hk365ID != nil) || (localLogin && !busy)
        devicePassword.isHidden = hk365ID == nil && !localLogin
        devicePasswordLabel.stringValue = localLogin ? "X8 相机密码" : "X8 相机新密码"
        devicePassword.setAccessibilityLabel(devicePasswordLabel.stringValue)
        devicePasswordLabel.isHidden = devicePassword.isHidden
        let savedLogin = localLogin && hasSavedPassword && credential?.matches(address ?? "") == true
        rememberPassword.isHidden = !localLogin || !allowsSavedPassword || savedLogin
        forgetPassword.isHidden = !savedLogin
        rememberPassword.isEnabled = !busy
        forgetPassword.isEnabled = !busy
        sharePhone.isHidden = !localLogin || !allowsSavedPassword
        sharePhone.isEnabled = !busy
        devicePassword.placeholderString = savedLogin ? "已保存，输入新密码可替换" : "6 位数字或 A–F"
        pairingNotice.isHidden = hk365ID == nil || configured || hk365Sent
        [wifiLabel, wifiName, wifiRefresh, passwordLabel, password].forEach { $0.isHidden = saved || candidate }
        findBeforePassword.isActive = hk365ID != nil
        localPasswordPosition.forEach { $0.isActive = localLogin }
        if localLogin {
            connectButton.title = busy ? "连接中…" : "打开本地画面"
            let valid = devicePassword.stringValue.isEmpty ? savedLogin : HK365Provisioning.validateDevicePassword(devicePassword.stringValue) == nil
            connectButton.isEnabled = !busy && !configured && address != nil && valid
            return
        }
        connectButton.isEnabled = !busy && !configured && (selectedNetworkCandidate != nil || configuredIdentity != nil || (ready && configurationError == nil))
        connectButton.title = configured ? "Wi-Fi 已连接" : (busy ? "正在连接…" : (configuredIdentity != nil ? "重新连接模块" : (selectedNetworkCandidate != nil ? "打开画面" : "连接 Wi-Fi")))
    }

    @objc private func refreshWiFi() {
        guard !networkConnecting, configuredIdentity == nil else { return }
        if location.authorizationStatus == .notDetermined, !locationRequested {
            locationRequested = true
            location.requestWhenInUseAuthorization()
        }
        wifiRequest += 1
        let current = wifiRequest
        wifiRefresh.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let interface = CWWiFiClient.shared().interface()
            let connected = interface?.ssid()
            let networks = (try? interface?.scanForNetworks(withSSID: nil)) ?? []
            let sorted = networks.filter { $0.wlanChannel?.channelBand == .band2GHz }.sorted { $0.rssiValue > $1.rssiValue }
            var names: [String] = []
            for network in sorted {
                if let name = network.ssid, !name.isEmpty, CameraModuleDiscovery.bluetoothName(advertised: name, cached: nil) == nil, !names.contains(name) { names.append(name) }
            }
            NSLog("Wi-Fi scan: %ld networks, %ld visible 2.4 GHz names", networks.count, names.count)
            DispatchQueue.main.async {
                guard current == self.wifiRequest else { return }
                let previous = self.wifiName.stringValue
                self.wifiName.removeAllItems()
                self.wifiName.addItems(withObjectValues: names)
                self.wifiName.stringValue = previous.isEmpty ? (connected.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? "") : previous
                self.updateControls()
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard panel.isVisible else { return }
        if manager.authorizationStatus == .authorizedAlways { refreshWiFi() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard presented, !busy else { return }
        NSLog("Module Bluetooth state=%ld authorization=%ld", central.state.rawValue, CBManager.authorization.rawValue)
        switch central.state {
        case .poweredOn: beginBluetoothScan()
        case .unauthorized: bluetoothUnavailable("需要蓝牙权限。请在「隐私与安全性 → 蓝牙」中允许 WireCamera；已联网模块仍可通过局域网找到。")
        case .poweredOff: bluetoothUnavailable("蓝牙已关闭；正在搜索已联网的模块。")
        case .unsupported: bluetoothUnavailable("这台 Mac 不支持蓝牙配网；仍可连接已联网的模块。")
        default:
            if modules.isEmpty && networkModules.isEmpty { status.stringValue = bluetoothPreparationMessage() }
        }
    }

    @objc private func scanAgain() { startScan() }

    @objc private func findModule() {
        guard !busy, selectedCandidateIP == nil else { return }
        if let savedHK365ID {
            checkHK365Address(deviceID: savedHK365ID)
            return
        }
        let address: String
        do { address = try CameraModuleNetworkProtocol.manualAddress(ipAddress.stringValue) }
        catch { status.stringValue = error.localizedDescription; return }
        ipAddress.stringValue = address
        request += 1
        scanRequest += 1
        localPeer.stop()
        let current = request
        manager?.stopScan()
        scanning = false
        networkScanning = false
        manualSearching = true
        busy = true
        status.stringValue = "正在查找 \(address)…"
        updateControls()
        networkScanner.find(address: address) { [weak self] result in
            guard let self, self.presented, current == self.request else { return }
            self.manualSearching = false
            self.busy = false
            switch result {
            case .success(let device):
                self.manualAddresses[device.deviceID] = address
                if let index = self.networkModules.firstIndex(where: { $0.deviceID == device.deviceID }) { self.networkModules[index] = device }
                else { self.networkModules.append(device) }
                self.onNetworkFound?(device, address)
                self.rebuildModulePicker()
                if let index = self.modulePicker.itemArray.firstIndex(where: { $0.representedObject as? String == "network:\(device.deviceID)" }) {
                    self.modulePicker.selectItem(at: index)
                    self.selectModule()
                }
            case .failure(let error): self.status.stringValue = error.localizedDescription
            }
            self.updateControls()
        }
    }

    private func checkHK365Address(deviceID: String) {
        guard let address = HK365Store.privateAddress(ipAddress.stringValue) else { return }
        request += 1
        let current = request
        manualSearching = true
        busy = true
        status.stringValue = "正在核对 \(address)…"
        updateControls()
        HK365Store.checkAddress(address) { [weak self] reachable in
            guard let self, self.presented, self.request == current, self.savedHK365ID == deviceID else { return }
            self.manualSearching = false
            self.busy = false
            if reachable {
                do {
                    try self.hk365Store.save(deviceID: deviceID, address: address)
                    self.status.stringValue = "地址可达，已保存。连接前会再次核对设备编号。"
                } catch { self.status.stringValue = "地址可达，但未能保存。请检查存储目录。" }
            } else {
                self.status.stringValue = "地址未响应，请检查 X8 的 IP 地址。"
            }
            self.updateControls()
        }
    }

    private var hasDevices: Bool { !modules.isEmpty || !networkModules.isEmpty || !hk365Store.devices.isEmpty || !localCandidates.isEmpty }

    private func startScan() {
        guard !busy else { return }
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
        guard let manager else { return }
        request += 1
        scanRequest += 1
        manager.stopScan()
        let preserved = ready && selected?.state == .connected ? selected : nil
        let previous = selected
        selected = preserved
        if preserved == nil, let previous { manager.cancelPeripheralConnection(previous) }
        configured = false
        configuredIdentity = nil
        selectedNetworkCandidate = nil
        ready = preserved != nil
        if preserved == nil { resetBluetoothConfiguration() }
        modules = preserved.map { [$0] } ?? []
        localCandidates.removeAll()
        networkModules = networkModules.filter { manualAddresses[$0.deviceID] != nil }
        bluetoothIssue = nil
        modulePicker.removeAllItems()
        modulePicker.addItem(withTitle: "正在扫描…")
        scanning = false
        networkScanning = true
        status.stringValue = manager.state == .poweredOn ? "正在搜索蓝牙和局域网模块…" : bluetoothPreparationMessage()
        if preserved != nil { status.stringValue = bluetoothReadyMessage }
        if hasDevices { rebuildModulePicker() }
        updateControls()
        let currentScan = scanRequest
        listenForX8(scan: currentScan)
        networkScanner.scanNearby(onDevice: { [weak self] device in
            guard let self, currentScan == self.scanRequest, self.presented else { return }
            guard !CameraModuleDiscovery.isHK365(device.deviceID) else { return }
            if let index = self.networkModules.firstIndex(where: { $0.deviceID == device.deviceID }) { self.networkModules[index] = device }
            else { self.networkModules.append(device) }
            if self.manualAddresses[device.deviceID] != nil { self.manualAddresses[device.deviceID] = device.address }
            if self.selectedNetworkCandidate?.deviceID == device.deviceID { self.selectedNetworkCandidate = device }
            self.onNetworkFound?(device, nil)
            self.rebuildModulePicker()
        }, completion: { [weak self] error in
            guard let self, currentScan == self.scanRequest else { return }
            self.networkScanning = false
            if let error, !self.hasDevices { self.status.stringValue = error }
            else { self.finishScanningIfEmpty() }
        })
        switch manager.state {
        case .poweredOn: beginBluetoothScan()
        case .unauthorized: bluetoothUnavailable("需要蓝牙权限。请在「隐私与安全性 → 蓝牙」中允许 WireCamera；已联网模块仍可通过局域网找到。")
        case .poweredOff: bluetoothUnavailable("蓝牙已关闭；正在搜索已联网的模块。")
        default: break
        }
    }

    private func listenForX8(scan: Int) {
        localPeer.onCandidate = { [weak self] address in
            guard let self, self.presented, scan == self.scanRequest, !self.busy else { return }
            if self.localCandidates.insert(address).inserted { self.rebuildModulePicker() }
        }
        do { try localPeer.listen() } catch { NSLog("X8 local discovery unavailable") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, scan == self.scanRequest else { return }
            self.localPeer.stop()
        }
    }

    private func beginBluetoothScan() {
        guard !busy, presented, let manager, manager.state == .poweredOn else { return }
        bluetoothIssue = nil
        scanning = true
        let currentScan = scanRequest
        manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        for peripheral in manager.retrievePeripherals(withIdentifiers: knownIdentifiers) {
            if let name = CameraModuleDiscovery.bluetoothName(advertised: nil, cached: peripheral.name) { registerModule(peripheral, name: name) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            guard currentScan == self.scanRequest, self.scanning else { return }
            self.manager?.stopScan()
            self.scanning = false
            self.finishScanningIfEmpty()
            self.updateControls()
        }
    }

    private func bluetoothUnavailable(_ message: String) {
        scanning = false
        ready = false
        bluetoothIssue = message
        if !hasDevices { status.stringValue = message }
        updateControls()
    }

    private func finishScanningIfEmpty() {
        guard !scanning, !networkScanning, !hasDevices else { return }
        modulePicker.removeAllItems()
        if CBManager.authorization == .notDetermined, manager?.state != .poweredOff {
            modulePicker.addItem(withTitle: "等待蓝牙授权")
            status.stringValue = bluetoothPreparationMessage()
        } else {
            modulePicker.addItem(withTitle: "未发现摄像头模块")
            status.stringValue = bluetoothIssue ?? "未发现模块。已联网模块需与 Mac 网络互通；蓝牙配网时请保持蓝灯闪烁，然后重新扫描。"
        }
        updateControls()
    }

    private func bluetoothPreparationMessage() -> String {
        CBManager.authorization == .notDetermined ? "请在系统提示中允许 WireCamera 使用蓝牙；同时正在搜索已联网模块。" : "正在准备蓝牙并搜索局域网模块…"
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard scanning, let name = CameraModuleDiscovery.bluetoothName(advertised: advertisementData[CBAdvertisementDataLocalNameKey] as? String, cached: peripheral.name) else { return }
        registerModule(peripheral, name: name)
    }

    private func registerModule(_ peripheral: CBPeripheral, name: String) {
        if !modules.contains(where: { $0.identifier == peripheral.identifier }) {
            modules.append(peripheral)
        } else if moduleNames[peripheral.identifier] == name || selected?.identifier == peripheral.identifier { return }
        moduleNames[peripheral.identifier] = name
        rebuildModulePicker()
    }

    private func rebuildModulePicker(selecting key: String? = nil) {
        let previous = key ?? modulePicker.selectedItem?.representedObject as? String ?? selected.map { "bluetooth:\($0.identifier.uuidString)" }
        modulePicker.removeAllItems()
        for peripheral in modules {
            let name = moduleNames[peripheral.identifier] ?? peripheral.name ?? "摄像头模块"
            let prefix = CameraModuleDiscovery.isHK365(name) ? "蓝牙 · HK365 X8" : "蓝牙"
            modulePicker.menu?.addItem(withTitle: "\(prefix) · \(name)", action: nil, keyEquivalent: "")
            modulePicker.lastItem?.representedObject = "bluetooth:\(peripheral.identifier.uuidString)"
        }
        for device in networkModules {
            modulePicker.addItem(withTitle: "Wi-Fi · \(device.deviceID)")
            modulePicker.lastItem?.representedObject = "network:\(device.deviceID)"
        }
        for device in hk365Store.devices {
            let seen = device.address.map { localCandidates.contains($0) } ?? false
            let prefix = seen ? "收到广播" : "已添加"
            modulePicker.addItem(withTitle: "\(prefix) · HK365 X8 · \(device.deviceID)")
            modulePicker.lastItem?.representedObject = "hk365:\(device.deviceID)"
        }
        for address in localCandidates.sorted() where !hk365Store.devices.contains(where: { $0.address == address }) {
            modulePicker.addItem(withTitle: "局域网 · 疑似 X8 · \(address)")
            modulePicker.lastItem?.representedObject = "candidate:\(address)"
        }
        if (!hk365Store.devices.isEmpty || !localCandidates.isEmpty) && networkModules.isEmpty {
            modulePicker.addItem(withTitle: "按 IP 查找 HA10")
            modulePicker.lastItem?.representedObject = "manual"
        }
        if let index = modulePicker.itemArray.firstIndex(where: { $0.representedObject as? String == previous }), previous != nil {
            modulePicker.selectItem(at: index)
        } else if modulePicker.numberOfItems > 0 {
            modulePicker.selectItem(at: 0)
            selectModule()
        }
        updateControls()
    }

    private var bluetoothReadyMessage: String {
        hk365ID == nil ? "蓝牙已连接。选择 2.4 GHz Wi-Fi 后输入密码。" : "X8 蓝牙已连接。请选择 2.4 GHz Wi-Fi，并记下相机新密码。"
    }

    private func resetBluetoothConfiguration() {
        credential = nil
        pendingPassword = nil
        keychainError = nil
        showSaveError = false
        hasSavedPassword = false
        previouslyShared = false
        sharePhone.state = .off
        rememberPassword.state = .off
        if savedHK365ID != nil || selectedCandidateIP != nil { ipAddress.stringValue = "" }
        selectedCandidateIP = nil
        savedHK365ID = nil
        hk365ID = nil
        hk365Sent = false
        devicePassword.stringValue = ""
        password.stringValue = ""
        pendingPackets.removeAll()
        hk365Replies = HK365Provisioning.Replies()
        assembler.reset()
        writeCharacteristic = nil
        responseCharacteristics.removeAll()
        subscriptions.removeAll()
    }

    @objc private func selectModule() {
        guard !busy, let key = modulePicker.selectedItem?.representedObject as? String else { return }
        if !key.hasPrefix("bluetooth:") {
            request += 1
            let previous = selected
            selected = nil
            if let previous { manager?.cancelPeripheralConnection(previous) }
            selectedNetworkCandidate = networkModules.first { "network:\($0.deviceID)" == key }
            configured = false
            configuredIdentity = nil
            ready = false
            resetBluetoothConfiguration()
            if let address = localCandidates.first(where: { "candidate:\($0)" == key }) {
                selectedCandidateIP = address
                ipAddress.stringValue = address
                status.stringValue = "收到与 X8 格式一致的广播。设备身份尚未验证，未接收视频。"
            } else if let device = hk365Store.devices.first(where: { "hk365:\($0.deviceID)" == key }) {
                savedHK365ID = device.deviceID
                ipAddress.stringValue = device.address ?? ""
                status.stringValue = "请核对相机编号和局域网地址。"
                if allowsSavedPassword && onLocalPreview != nil {
                    credential = HK365PasswordStore(deviceID: device.deviceID, address: device.address)
                    do {
                        hasSavedPassword = try credential?.containsPassword() == true
                        previouslyShared = try credential?.sharedWithPhone() == true
                        sharePhone.state = previouslyShared ? .on : .off
                    }
                    catch { showKeychainError(error, action: "检查") }
                }
            } else if let device = selectedNetworkCandidate {
                status.stringValue = "可连接摄像头模块 · \(device.address)"
            } else {
                status.stringValue = "请输入 HA10 模块的 IP 地址。"
            }
            updateControls()
            return
        }
        guard let device = modules.first(where: { "bluetooth:\($0.identifier.uuidString)" == key }), let manager else { return }
        guard manager.state == .poweredOn else { bluetoothUnavailable("蓝牙暂不可用，请检查蓝牙权限或开关。已联网模块可直接从 Wi-Fi 选项连接。"); return }
        if selected?.identifier == device.identifier, selected?.state != .disconnected { return }
        request += 1
        let current = request
        let previous = selected
        selected = nil
        if let previous { manager.cancelPeripheralConnection(previous) }
        selected = device
        selectedNetworkCandidate = nil
        configuredIdentity = nil
        configured = false
        ready = false
        resetBluetoothConfiguration()
        if let name = moduleNames[device.identifier], CameraModuleDiscovery.isHK365(name) { hk365ID = name }
        selected?.delegate = self
        status.stringValue = "正在检查模块连接…"
        updateControls()
        if let selected { manager.connect(selected) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            guard current == self.request, !self.ready else { return }
            self.fail("模块连接超时，请保持蓝灯闪烁并重新扫描。")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == selected?.identifier else { return }
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == selected?.identifier else { return }
        fail("无法连接模块，请重新扫描。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == selected?.identifier else { return }
        guard peripheral.state == .disconnected else { return }
        if manualSearching || networkConnecting || configuredIdentity != nil { ready = false; updateControls(); return }
        if hk365Sent { finishHK365(confirmed: false); return }
        fail(busy ? "模块连接已断开，请检查指示灯后重试。" : "蓝牙连接已断开，请重新扫描。")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral.identifier == selected?.identifier else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "FFFF") }) else {
            fail("模块没有提供受支持的配网服务。")
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === selected, service.uuid == CBUUID(string: "FFFF") else { return }
        let characteristics = service.characteristics ?? []
        let writeProperty: CBCharacteristicProperties = hk365ID == nil ? .write : .writeWithoutResponse
        guard error == nil,
              let writer = characteristics.first(where: { $0.uuid == CBUUID(string: "FF01") && $0.properties.contains(writeProperty) }) else {
            fail("模块缺少可用的配网写入通道。")
            return
        }
        let receivers = characteristics.filter {
            if hk365ID != nil { return $0.uuid == CBUUID(string: "FF03") && $0.properties.contains(.notify) }
            return ($0.uuid == CBUUID(string: "FF02") || $0.uuid == CBUUID(string: "FF03")) && !$0.properties.isDisjoint(with: [.notify, .indicate])
        }
        guard !receivers.isEmpty else {
            fail("模块缺少配网响应通道。")
            return
        }
        writeCharacteristic = writer
        responseCharacteristics = receivers
        subscriptions = Set(receivers.map { $0.uuid.uuidString })
        for receiver in receivers { peripheral.setNotifyValue(true, for: receiver) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === selected, responseCharacteristics.contains(where: { $0 === characteristic }) else { return }
        if hk365Sent && !characteristic.isNotifying { finishHK365(confirmed: false); return }
        guard error == nil, characteristic.isNotifying else { fail("无法接收模块响应，请重新扫描。"); return }
        subscriptions.remove(characteristic.uuid.uuidString)
        if subscriptions.isEmpty {
            ready = true
            status.stringValue = bluetoothReadyMessage
            updateControls()
        }
    }

    private func showKeychainError(_ error: Error, action: String) {
        let code = (error as NSError).code
        keychainError = code
        if code == -25308 || code == -25293 {
            status.stringValue = "请在「钥匙串访问」解锁登录钥匙串，再重试。"
        } else {
            status.stringValue = "无法\(action)本机钥匙串内的相机密码（\(code)）。"
        }
    }

    @objc private func removeSavedPassword() {
        guard !busy, savedHK365ID != nil, hasSavedPassword, let credential else { return }
        do {
            try credential.forget()
            hasSavedPassword = false
            previouslyShared = false
            sharePhone.state = .off
            onSharingChanged?()
            rememberPassword.state = .off
            devicePassword.stringValue = ""
            status.stringValue = "已从本机钥匙串移除相机密码。"
            updateControls()
            panel.makeFirstResponder(devicePassword)
        } catch {
            showKeychainError(error, action: "删除")
        }
    }

    @objc private func connectWiFi() {
        guard !busy, !configured else { return }
        if let id = savedHK365ID {
            guard let onLocalPreview,
                  let address = HK365Store.privateAddress(ipAddress.stringValue) else { return }
            var code = devicePassword.stringValue
            pendingPassword = nil
            keychainError = nil
            savedAfterFirstFrame = false
            usedSavedPassword = false
            if code.isEmpty {
                guard hasSavedPassword, let credential, credential.matches(address) else { return }
                do { code = try credential.read(for: address) }
                catch {
                    showKeychainError(error, action: "读取")
                    return
                }
                usedSavedPassword = true
                if previouslyShared != (sharePhone.state == .on) { pendingPassword = code }
            } else {
                guard HK365Provisioning.validateDevicePassword(code) == nil else { return }
                if allowsSavedPassword && (!forgetPassword.isHidden || rememberPassword.state == .on) { pendingPassword = code }
            }
            devicePassword.stringValue = ""
            localPeer.stop()
            manager?.stopScan()
            networkScanner.stop()
            networkScanning = false
            scanning = false
            networkConnecting = true
            busy = true
            status.stringValue = "正在局域网内核对 X8 设备编号…"
            updateControls()
            onLocalPreview(id, address, code)
            return
        }
        guard selectedCandidateIP == nil else { return }
        if let device = selectedNetworkCandidate { beginNetworkConnection(CameraModuleIdentity(deviceID: device.deviceID, salt: "", address: manualAddresses[device.deviceID])); return }
        if let configuredIdentity { beginNetworkConnection(configuredIdentity); return }
        guard ready, let selected, selected.state == .connected else { return }
        if let message = configurationError {
            status.stringValue = message
            return
        }
        do {
            if let hk365ID {
                let region = Locale.current.region?.identifier ?? "CN"
                pendingPackets = try HK365Provisioning.packets(deviceID: hk365ID, ssid: wifiName.stringValue, password: password.stringValue, devicePassword: devicePassword.stringValue, region: region, limit: selected.maximumWriteValueLength(for: .withoutResponse))
                hk365Replies = HK365Provisioning.Replies()
            } else {
                pendingPackets = try CameraModuleProtocol.configurationPackets(ssid: wifiName.stringValue, password: password.stringValue)
            }
            assembler.reset()
            request += 1
            let current = request
            busy = true
            status.stringValue = "正在向模块发送 Wi-Fi 配置…"
            updateControls()
            sendNextPacket()
            DispatchQueue.main.asyncAfter(deadline: .now() + (hk365ID == nil ? 15 : 60)) {
                guard current == self.request, self.busy else { return }
                if self.hk365Sent { self.finishHK365(confirmed: false); return }
                self.fail("模块尚未确认配置。请检查指示灯和 Wi-Fi 信息后重试。")
            }
        } catch { fail("无法生成模块配置，请检查 Wi-Fi 名称和密码。") }
    }

    private func sendNextPacket() {
        guard busy, !manualSearching, !networkConnecting, let selected, let writeCharacteristic, !pendingPackets.isEmpty else { return }
        if hk365ID != nil {
            while !pendingPackets.isEmpty && selected.canSendWriteWithoutResponse {
                writes += 1
                selected.writeValue(pendingPackets.removeFirst(), for: writeCharacteristic, type: .withoutResponse)
            }
            if pendingPackets.isEmpty {
                hk365Sent = true
                password.stringValue = ""
                devicePassword.stringValue = ""
                status.stringValue = "配置已发送，正在等待 X8 确认…"
                updateControls()
            }
            return
        }
        let packet = pendingPackets.removeFirst()
        writes += 1
        selected.writeValue(packet, for: writeCharacteristic, type: .withResponse)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === selected, hk365ID != nil else { return }
        sendNextPacket()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === selected, characteristic === writeCharacteristic, hk365ID == nil, busy, !manualSearching, !networkConnecting else { return }
        guard error == nil else { fail("发送 Wi-Fi 配置失败，请重新连接模块。"); return }
        let current = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard current == self.request else { return }
            self.sendNextPacket()
        }
        if pendingPackets.isEmpty { status.stringValue = "配置已发送，正在等待模块确认…" }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === selected, busy, !manualSearching, !networkConnecting, responseCharacteristics.contains(where: { $0 === characteristic }) else { return }
        guard error == nil, let value = characteristic.value else { fail("读取模块响应失败，请重试。"); return }
        do {
            if let hk365ID {
                guard pendingPackets.isEmpty else { return }
                for code in try hk365Replies.append(value, deviceID: hk365ID) {
                    status.stringValue = HK365Provisioning.message(for: code)
                    if code >= 100 {
                        hk365Sent = false
                        fail(status.stringValue + " 请重新扫描。")
                        return
                    }
                    if HK365Provisioning.connected(code) {
                        finishHK365(confirmed: true)
                        return
                    }
                }
                return
            }
            guard let response = try assembler.append(value) else { return }
            let identity = try CameraModuleProtocol.decodeResponse(response)
            request += 1
            pendingPackets.removeAll()
            password.stringValue = ""
            beginNetworkConnection(identity)
        } catch { fail("模块响应未通过校验，配置结果尚未确认，请重试。") }
    }

    private func finishHK365(confirmed: Bool) {
        guard let id = hk365ID else { return }
        request += 1
        busy = false
        configured = confirmed
        ready = false
        let previous = selected
        selected = nil
        if let previous, previous.state != .disconnected { manager?.cancelPeripheralConnection(previous) }
        do {
            try hk365Store.save(deviceID: id, address: nil)
            modules.removeAll { $0.identifier == previous?.identifier }
            rebuildModulePicker(selecting: "hk365:\(id)")
            selectModule()
            status.stringValue = confirmed ? "X8 已连接 Wi-Fi。请输入相机的 IP 地址。" : "X8 配置已发送，联网待确认。请输入相机的 IP 地址。"
        } catch {
            status.stringValue = "X8 配置已发送，但未能保存设备编号。"
        }
        updateControls()
    }

    private func beginNetworkConnection(_ identity: CameraModuleIdentity) {
        localPeer.stop()
        configuredIdentity = identity
        manager?.stopScan()
        networkScanner.stop()
        networkScanning = false
        scanning = false
        networkConnecting = true
        busy = true
        status.stringValue = "正在查找已配网的模块并验证连接…"
        updateControls()
        onConfigured?(identity)
    }

    func networkConnectionFinished(_ result: Result<CameraModuleNetworkDevice, Error>) {
        defer { pendingPassword = nil }
        networkConnecting = false
        busy = false
        switch result {
        case .success(let device):
            configured = true
            status.stringValue = "Wi-Fi 已连接 · \(device.address)"
            if savedHK365ID == device.deviceID, let pendingPassword {
                do {
                    guard let entry = HK365PasswordStore(deviceID: device.deviceID, address: device.address) else { throw CocoaError(.fileWriteInvalidFileName) }
                    try entry.save(pendingPassword, share: sharePhone.state == .on)
                    credential = entry
                    hasSavedPassword = true
                    savedAfterFirstFrame = true
                    onSharingChanged?()
                } catch {
                    showSaveError = true
                    showKeychainError(error, action: "保存")
                    status.stringValue = "画面已连接，密码未保存。" + status.stringValue
                }
            }
        case .failure(let error):
            configured = false
            status.stringValue = error.localizedDescription
        }
        updateControls()
    }

    func finishPreview() {
        if showSaveError { showSaveError = false; return }
        closePanel()
    }

    var awaitingLocalPassword: Bool {
        savedHK365ID != nil && panel.isVisible && !busy && devicePassword.isEnabled && !devicePassword.isHidden &&
            devicePassword.stringValue.isEmpty
    }

    func submitLocalTestPassword(_ code: String, mode: String) {
        guard awaitingLocalPassword, ProcessInfo.processInfo.environment["WIRECAMERA_X8_ISOLATED"] == "1" else { return }
        if mode == "share" && sharePhone.state != .on {
            guard !sharePhone.isHidden else { return }
            sharePhone.performClick(nil)
        }
        if mode == "remember" && !hasSavedPassword {
            guard !rememberPassword.isHidden else { return }
            rememberPassword.performClick(nil)
            guard rememberPassword.state == .on else { return }
        }
        devicePassword.stringValue = code
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: devicePassword))
        guard connectButton.isEnabled else { return }
        connectButton.performClick(nil)
    }

    private func fail(_ message: String) {
        pendingPassword = nil
        localPeer.stop()
        request += 1
        scanRequest += 1
        ready = false
        busy = false
        manualSearching = false
        networkConnecting = false
        pendingPackets.removeAll()
        if hk365ID != nil {
            devicePassword.stringValue = ""
            password.stringValue = ""
            hk365Replies = HK365Provisioning.Replies()
            let previous = selected
            selected = nil
            if let previous { manager?.cancelPeripheralConnection(previous) }
        }
        manager?.stopScan()
        networkScanner.stop()
        networkScanning = false
        scanning = false
        status.stringValue = message
        updateControls()
    }

    @objc private func closePanel() {
        localPeer.stop()
        presented = false
        request += 1
        scanRequest += 1
        wifiRequest += 1
        manager?.stopScan()
        networkScanner.stop()
        networkScanning = false
        scanning = false
        ready = false
        busy = false
        manualSearching = false
        if networkConnecting { onCancelNetwork?() }
        networkConnecting = false
        resetBluetoothConfiguration()
        let previous = selected
        selected = nil
        if let previous { manager?.cancelPeripheralConnection(previous) }
        if let parent = panel.sheetParent { parent.endSheet(panel) }
        panel.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { closePanel(); return true }

    func runE2E(to directory: URL) {
        testOpenedFromMainWindow = panel.sheetParent != nil && panel.isVisible
        let started = Date()
        testTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            if let first = self.modules.first(where: { !CameraModuleDiscovery.isHK365(self.moduleNames[$0.identifier] ?? "") }),
               self.selected?.identifier != first.identifier,
               let index = self.modulePicker.itemArray.firstIndex(where: { $0.representedObject as? String == "bluetooth:\(first.identifier.uuidString)" }) {
                self.modulePicker.selectItem(at: index)
                self.selectModule()
            }
            guard (self.ready && self.hk365ID == nil && self.wifiName.numberOfItems > 0) || Date().timeIntervalSince(started) > 110 else { return }
            timer.invalidate()
            self.wifiName.stringValue = ""
            self.password.stringValue = ""
            self.updateControls()
            let rejectedEmpty = !self.connectButton.isEnabled
            self.wifiName.stringValue = "WireCamera-E2E"
            self.password.stringValue = "WireCamera-E2E-not-a-password"
            self.updateControls()
            let valid = self.connectButton.isEnabled
            let checks: [[String: Any]] = [
                ["name": "main_window_action", "passed": self.testOpenedFromMainWindow],
                ["name": "module_discovered", "passed": self.selected != nil],
                ["name": "module_gatt_verified", "passed": self.ready && self.writeCharacteristic?.uuid == CBUUID(string: "FF01")],
                ["name": "wifi_field_editable", "passed": self.wifiName.isEditable],
                ["name": "wifi_networks_discovered", "passed": self.wifiName.numberOfItems > 0],
                ["name": "password_field_secure", "passed": self.password.isKind(of: NSSecureTextField.self)],
                ["name": "empty_ssid_rejected", "passed": rejectedEmpty],
                ["name": "credentials_validated", "passed": valid],
                ["name": "no_configuration_sent", "passed": self.writes == 0]
            ]
            let report: [String: Any] = ["passed": checks.allSatisfy { $0["passed"] as? Bool == true }, "checks": checks, "moduleName": self.selected.flatMap { self.moduleNames[$0.identifier] ?? $0.name } ?? "", "moduleIdentifier": self.selected?.identifier.uuidString ?? "", "status": self.status.stringValue, "timestamp": ISO8601DateFormatter().string(from: Date())]
            do {
                if let root = self.panel.contentView {
                    root.layoutSubtreeIfNeeded()
                    if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                        root.cacheDisplay(in: root.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("connection.png"))
                    }
                }
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("app-result.json"), options: .atomic)
            } catch { NSLog("Module E2E report failed: %@", error.localizedDescription) }
            self.closePanel()
            NSApp.terminate(nil)
        }
    }

    func runDiscoveryE2E() {
        testTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            guard let device = self.networkModules.first,
                  let index = self.modulePicker.itemArray.firstIndex(where: { $0.representedObject as? String == "network:\(device.deviceID)" }) else { return }
            self.modulePicker.selectItem(at: index)
            self.modulePicker.sendAction(self.modulePicker.action, to: self.modulePicker.target)
            guard self.connectButton.isEnabled else { return }
            timer.invalidate()
            self.connectButton.performClick(nil)
        }
    }

    func runManualE2E(address: String, directory: URL) {
        var checks: [[String: Any]] = []
        for value in ["", "camera.local", "127.0.0.1", "192.0.2.1:20190"] {
            ipAddress.stringValue = value
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ipAddress))
            checks.append(["name": "invalid_input_\(checks.count)", "passed": !findButton.isEnabled])
        }
        ipAddress.stringValue = address
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ipAddress))
        checks.append(["name": "valid_input_enabled", "passed": findButton.isEnabled])
        findButton.performClick(nil)
        checks.append(["name": "duplicate_lookup_disabled", "passed": !findButton.isEnabled && !ipAddress.isEnabled && cancelButton.isEnabled])
        testTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            guard self.selectedNetworkCandidate?.address == address, self.manualAddresses[self.selectedNetworkCandidate?.deviceID ?? ""] == address, !self.busy else { return }
            timer.invalidate()
            checks.append(["name": "manual_module_selected", "passed": self.connectButton.isEnabled && self.connectButton.title == "打开画面" && !self.wifiName.isEnabled && !self.password.isEnabled])
            if let root = self.panel.contentView {
                root.layoutSubtreeIfNeeded()
                checks.append(["name": "controls_inside_window", "passed": [self.ipAddress, self.findButton, self.status, self.connectButton].allSatisfy { root.bounds.contains($0.frame) } && self.ipAddress.frame.minY > self.status.frame.maxY && self.status.frame.minY > self.connectButton.frame.maxY])
                if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                    root.cacheDisplay(in: root.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("manual-window.png"))
                }
            }
            let report: [String: Any] = ["passed": checks.allSatisfy { $0["passed"] as? Bool == true }, "checks": checks]
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("manual-controls.json"))
            self.connectButton.performClick(nil)
        }
    }
}
