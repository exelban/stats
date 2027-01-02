//
//  SystemStats.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 16/03/2025
//  Using Swift 6.0
//  Running on macOS 15.3
//
//  Copyright © 2025 Serhiy Mytrovtsiy. All rights reserved.
//
// swiftlint:disable file_length

import Foundation
import Cocoa
import Carbon
import CoreAudio
import Security
import LocalAuthentication

public protocol RemoteType {
    func remote() -> String?
}

public enum AccountPlan: String, Codable {
    case free
    case pro
    case organization
}

public class SystemStats {
    public static let shared = SystemStats()
    static public var host = URL(string: "https://api.system-stats.com")!
    static public var authHost = URL(string: "https://oauth.system-stats.com")!
    static public var brokerHost = URL(string: "wss://broker.system-stats.com:8084/mqtt")!
    static public var appHost = URL(string: "https://app.system-stats.com")!
    
    public var monitoring: Bool {
        get { Store.shared.bool(key: "remote_monitoring", defaultValue: true) }
        set {
            Store.shared.set(key: "remote_monitoring", value: newValue)
            if !newValue {
                self.mqtt.discardMetrics()
            }
            if newValue {
                self.start()
                self.registerDevice(omitCooldown: true)
            } else if !self.control && !self.update {
                self.stop()
            }
        }
    }
    public var control: Bool {
        get { Store.shared.bool(key: "remote_control", defaultValue: false) }
        set {
            Store.shared.set(key: "remote_control", value: newValue)
            if newValue {
                self.start()
                self.registerDevice(omitCooldown: true)
            } else if !self.monitoring && !self.update {
                self.stop()
            }
        }
    }
    public var update: Bool {
        get { Store.shared.bool(key: "remote_update", defaultValue: false) }
        set {
            Store.shared.set(key: "remote_update", value: newValue)
            if newValue {
                self.start()
                self.registerDevice(omitCooldown: true)
            } else if !self.monitoring && !self.control {
                self.stop()
            }
        }
    }
    fileprivate var remoteEnabled: Bool {
        self.monitoring || self.control || self.update
    }
    public let id: UUID
    public var auth: RemoteAuth = RemoteAuth()
    
    private let accountLock = NSLock()
    private var _isAuthorized: Bool = false
    public var isAuthorized: Bool {
        get { self.accountLock.withLock { self._isAuthorized } }
        set { self.accountLock.withLock { self._isAuthorized = newValue } }
    }
    private var _plan: AccountPlan?
    public var plan: AccountPlan? {
        get { self.accountLock.withLock { self._plan } }
        set { self.accountLock.withLock { self._plan = newValue } }
    }
    
    private let log: NextLog
    private var mqtt: MQTTManager = MQTTManager()
    public let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()
    
    private static let keyCodes = [
        "up": kVK_UpArrow,
        "down": kVK_DownArrow,
        "left": kVK_LeftArrow,
        "right": kVK_RightArrow,
        "enter": kVK_Return,
        "esc": kVK_Escape
    ]
    private var lastSleepTime: Date?
    private var lastRegisterTime: Date?
    private var sensorNames: [String: String]?
    private var sensorNamesPending = false
    private var registeringSensorNames = false
    private var sensorNamesRetryAfter = Date.distantPast
    fileprivate let cooldownLock = NSLock()
    
    struct Details: Codable {
        let client: Client
        let system: System
        let hardware: Hardware
    }
    
    struct Client: Codable {
        let version: String
        let control: Bool
        let update: Bool
    }
    
    struct OS: Codable {
        let name: String?
        let version: String?
        let build: String?
    }
    
    struct System: Codable {
        let platform: String
        let vendor: String?
        let model: String?
        let modelID: String?
        let os: OS
        let arch: String?
    }
    
    struct Hardware: Codable {
        let cpu: cpu_s?
        let gpu: [gpu_s]?
        let ram: [dimm_s]?
        let disk: [disk_s]?
        let sensors: [String: String]?
    }
    
    public init() {
        self.log = NextLog.shared.copy(category: "Remote")
        
        let id: UUID
        if Store.shared.exist(key: "remote_id"),
           let existing = UUID(uuidString: Store.shared.string(key: "remote_id", defaultValue: "")) {
            id = existing
            if Store.shared.exist(key: "telemetry_id") {
                Store.shared.remove("telemetry_id")
            }
        } else if Store.shared.exist(key: "telemetry_id"),
                  let migrated = UUID(uuidString: Store.shared.string(key: "telemetry_id", defaultValue: "")) {
            id = migrated
            Store.shared.set(key: "remote_id", value: id.uuidString)
            Store.shared.remove("telemetry_id")
        } else {
            id = UUID()
            Store.shared.set(key: "remote_id", value: id.uuidString)
        }
        self.id = id
        
        self.mqtt.commandCallback = { [weak self] cmd, payload in
            self?.command(cmd: cmd, payload: payload)
        }
        self.mqtt.registerCallback = { [weak self] in
            self?.registerDevice()
        }
        self.mqtt.unregisterHandler = { [weak self] in
            guard let self else { return }
            info("Unregistered from MQTT broker, stopping Remote...", log: self.log)
            self.logout()
        }
        
        if self.auth.hasCredentials() {
            info("Found auth credentials for Stats Remote", log: self.log)
            self.start()
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.successLogin), name: .remoteLoginSuccess, object: nil)
    }
    
    deinit {
        self.mqtt.disconnect()
        NotificationCenter.default.removeObserver(self, name: .remoteLoginSuccess, object: nil)
    }
    
    public func login() {
        self.auth.login { url in
            guard let url else {
                error("Empty url when try to login", log: self.log)
                return
            }
            debug("Open \(url) to login to Stats Remote", log: self.log)
            NSWorkspace.shared.open(url)
        }
    }
    
    public func logout() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.logout() }
            return
        }
        guard self.auth.logout() else { return }
        self.cooldownLock.lock()
        self.sensorNamesPending = self.sensorNames != nil
        self.registeringSensorNames = false
        self.sensorNamesRetryAfter = .distantPast
        self.lastRegisterTime = nil
        self.cooldownLock.unlock()
        self.mqtt.disconnect()
        self.accountLock.withLock {
            self._plan = nil
            self._isAuthorized = false
        }
        debug("Logout successfully from Stats Remote", log: self.log)
        NotificationCenter.default.post(name: .remoteState, object: nil, userInfo: ["auth": self.isAuthorized])
    }
    
    public func deregister() {
        guard let url = URL(string: "\(SystemStats.host)/v1/machine/\(SystemStats.shared.id.uuidString)/deregister") else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(SystemStats.shared.auth.accessToken)", forHTTPHeaderField: "Authorization")
        
        self.authorizedData(for: request) { [weak self] data, response, error in
            guard let self else { return }
            if error is CancellationError { return }
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                debug("Deregistered device: \(SystemStats.shared.id.uuidString)", log: self.log)
            } else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bodyString = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                debug("Deregister remote failed (\(statusCode)): \(bodyString)", log: self.log)
            }
            self.logout()
        }
    }
    
    public func send(key: String, value: Any) {
        guard let v = value as? RemoteType, self.shouldSendMetric(key: key) else { return }
        self.mqtt.publishMetric(key: key, value: v)
    }
    
    public func isMonitoringEnabled(for module: String) -> Bool {
        Store.shared.bool(key: "\(module)_system_stats", defaultValue: true)
    }
    
    public func setMonitoring(_ enabled: Bool, for module: String) {
        Store.shared.set(key: "\(module)_system_stats", value: enabled)
        if !enabled {
            self.mqtt.discardMetrics(for: module)
        }
    }
    
    fileprivate func shouldSendMetric(key: String) -> Bool {
        guard key != "Disk@SMARTReader" else { return false }
        let (authorized, plan) = self.accountLock.withLock { (self._isAuthorized, self._plan) }
        guard authorized && self.monitoring, let module = key.split(separator: "@").first else { return false }
        guard module != "Sensors" || plan == .pro || plan == .organization else { return false }
        return self.isMonitoringEnabled(for: String(module))
    }
    
    @objc private func successLogin() {
        self.isAuthorized = true
        NotificationCenter.default.post(name: .remoteState, object: nil, userInfo: ["auth": self.isAuthorized])
        self.start()
        debug("Login successfully on Stats Remote", log: self.log)
    }
    
    public func start() {
        if self.remoteEnabled {
            self.mqtt.connect()
        } else {
            self.fetchAccount()
        }
    }
    
    fileprivate func authorize(rejectedToken: String? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        let generation = self.auth.generation
        self.auth.authorize(rejectedToken: rejectedToken) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.auth.generation == generation else {
                    completion(.failure(CancellationError()))
                    return
                }
                let authorized: Bool?
                switch result {
                case .success: authorized = true
                case .failure(RemoteAuthError.unauthorized): authorized = false
                case .failure: authorized = nil
                }
                if let authorized, self.isAuthorized != authorized {
                    self.isAuthorized = authorized
                    NotificationCenter.default.post(name: .remoteState, object: nil, userInfo: ["auth": authorized])
                }
                completion(result)
            }
        }
    }
    
    public func authorizedRequest(_ request: URLRequest, rejectedToken: String? = nil) async throws -> URLRequest {
        let generation = self.auth.generation
        let token: String = try await withCheckedThrowingContinuation { continuation in
            self.authorize(rejectedToken: rejectedToken) { continuation.resume(with: $0) }
        }
        try Task.checkCancellation()
        guard self.auth.generation == generation else { throw CancellationError() }
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
    
    public func authorizedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let generation = self.auth.generation
        var request = try await self.authorizedRequest(request)
        var result = try await self.session.data(for: request)
        guard self.auth.generation == generation else { throw CancellationError() }
        if (result.1 as? HTTPURLResponse)?.statusCode == 401 {
            let token = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))
            request = try await self.authorizedRequest(request, rejectedToken: token)
            result = try await self.session.data(for: request)
            guard self.auth.generation == generation else { throw CancellationError() }
        }
        return result
    }
    
    private func authorizedData(for request: URLRequest, completion: @escaping (Data?, URLResponse?, Error?) -> Void) {
        Task {
            do {
                let (data, response) = try await self.authorizedData(for: request)
                completion(data, response, nil)
            } catch {
                completion(nil, nil, error)
            }
        }
    }
    
    private func stop() {
        self.mqtt.disconnect()
        NotificationCenter.default.post(name: .remoteState, object: nil, userInfo: ["auth": self.isAuthorized])
    }
    
    public func terminate() {
        self.mqtt.disconnect()
    }
    
    public func setSensorNames(_ names: [String: String]) {
        self.cooldownLock.lock()
        defer { self.cooldownLock.unlock() }
        guard self.sensorNames != names else { return }
        self.sensorNames = names
        self.sensorNamesPending = true
    }
    
    fileprivate func registerPendingSensorNames() {
        self.cooldownLock.lock()
        defer { self.cooldownLock.unlock() }
        guard self.sensorNamesPending, !self.registeringSensorNames,
              Date() >= self.sensorNamesRetryAfter, let names = self.sensorNames else { return }
        self.sensorNamesPending = false
        self.registeringSensorNames = true
        let generation = self.auth.generation
        DispatchQueue.main.async {
            guard self.auth.generation == generation else { return }
            self.registerDevice(omitCooldown: true, sensorNames: names)
        }
    }
    
    private func registerDevice(omitCooldown: Bool = false, sensorNames: [String: String]? = nil) {
        guard self.remoteEnabled else {
            self.finishSensorRegistration(sensorNames, response: nil, generation: self.auth.generation)
            return
        }
        let oneHour: TimeInterval = 3600
        let now = Date()
        self.cooldownLock.lock()
        if let lastTime = self.lastRegisterTime, !omitCooldown && now.timeIntervalSince(lastTime) < oneHour {
            self.cooldownLock.unlock()
            debug("Device registration skipped: cooldown period not met", log: self.log)
            return
        }
        let generation = self.auth.generation
        if sensorNames != nil && !self.shouldSendMetric(key: "Sensors@SensorsReader") {
            self.registeringSensorNames = false
            self.sensorNamesPending = true
            self.cooldownLock.unlock()
            return
        }
        self.lastRegisterTime = now
        self.cooldownLock.unlock()
        
        guard let request = self.registrationRequest(sensorNames: sensorNames) else {
            self.finishSensorRegistration(sensorNames, response: nil, generation: generation)
            return
        }
        self.authorizedData(for: request) { [weak self] data, response, _ in
            guard let self else { return }
            let httpResponse = response as? HTTPURLResponse
            self.finishSensorRegistration(sensorNames, response: httpResponse, generation: generation)
            guard self.auth.generation == generation, let httpResponse else { return }
            if httpResponse.statusCode == 200 {
                debug("Registered device: \(SystemStats.shared.id.uuidString)", log: self.log)
                self.fetchAccount()
            } else {
                let bodyString = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                debug("Register remote failed (\(httpResponse.statusCode)): \(bodyString)", log: self.log)
            }
        }
    }
    
    private func finishSensorRegistration(_ names: [String: String]?, response: HTTPURLResponse?, generation: UInt) {
        guard names != nil else { return }
        self.cooldownLock.lock()
        defer { self.cooldownLock.unlock() }
        guard self.auth.generation == generation else { return }
        self.registeringSensorNames = false
        if response?.statusCode == 200 {
            self.sensorNamesRetryAfter = .distantPast
        } else {
            self.sensorNamesPending = true
            self.sensorNamesRetryAfter = Date().addingTimeInterval(60)
        }
    }
    
    private func registrationRequest(sensorNames: [String: String]?) -> URLRequest? {
        guard let url = URL(string: "\(SystemStats.host)/v1/machine") else { return nil }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(SystemStats.shared.auth.accessToken)", forHTTPHeaderField: "Authorization")
        
        struct RegisterPayload: Codable {
            let id: String
            let details: SystemStats.Details
        }
        
        let payload = RegisterPayload(
            id: SystemStats.shared.id.uuidString,
            details: SystemStats.Details(
                client: Client(
                    version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
                    control: SystemStats.shared.control,
                    update: SystemStats.shared.update,
                ),
                system: SystemStats.System(
                    platform: "macOS",
                    vendor: "Apple",
                    model: SystemKit.shared.device.model.name,
                    modelID: SystemKit.shared.device.model.id,
                    os: SystemStats.OS(
                        name: SystemKit.shared.device.os?.name,
                        version: SystemKit.shared.device.os?.version.getFullVersion(),
                        build: SystemKit.shared.device.os?.build
                    ),
                    arch: SystemKit.shared.device.arch
                ),
                hardware: SystemStats.Hardware(
                    cpu: SystemKit.shared.device.info.cpu,
                    gpu: SystemKit.shared.device.info.gpu,
                    ram: SystemKit.shared.device.info.ram?.dimms,
                    disk: SystemKit.shared.device.info.disk,
                    sensors: sensorNames
                )
            )
        )
        
        guard let body = try? JSONEncoder().encode(payload) else { return nil }
        request.httpBody = body
        return request
    }
    
    private func fetchAccount() {
        guard let url = URL(string: "\(SystemStats.host)/v1/account") else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        
        struct AccountResponse: Codable {
            let plan: AccountPlan
        }
        
        self.authorizedData(for: request) { [weak self] data, response, _ in
            guard let self, let httpResponse = response as? HTTPURLResponse else { return }
            if httpResponse.statusCode == 200, let data,
               let account = try? JSONDecoder().decode(AccountResponse.self, from: data) {
                SystemStats.shared.plan = account.plan
                debug("Remote plan: \(account.plan.rawValue)", log: self.log)
                NotificationCenter.default.post(name: .remoteAuthenticated, object: nil)
            } else {
                let bodyString = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                debug("Fetch account failed (\(httpResponse.statusCode)): \(bodyString)", log: self.log)
            }
        }
    }
    
    private func command(cmd: String, payload: Data?) {
        if cmd == "update" {
            guard self.update else { return }
            debug("received update command", log: self.log)
            self.triggerUpdate()
            self.mqtt.controlAck(cmd)
            return
        }
        
        guard self.control else { return }
        
        debug("received command '\(cmd)' with payload: \(String(data: payload ?? Data(), encoding: .utf8) ?? "")", log: self.log)
        
        switch cmd {
        case "disable":
            self.disableControl()
        case "sleep":
            self.mqtt.controlAck(cmd) {
                DispatchQueue.main.async {
                    self.sleep()
                }
            }
            return
        case "restart-client":
            self.mqtt.controlAck(cmd) {
                DispatchQueue.main.async {
                    restartApp(self)
                }
            }
            return
        case "key":
            guard let payload, let key = String(data: payload, encoding: .utf8),
                  let code = Self.keyCodes[key] else { return }
            guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
                debug("Remote key press requires permission to post keyboard events", log: self.log)
                return
            }
            let keyCode = CGKeyCode(code)
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return }
            down.flags = []
            up.flags = []
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        case "volume":
            guard let payload else { return }
            let value = String(data: payload, encoding: .utf8)
            let step: Float32 = 0.0625
            switch value {
            case "up":
                if let current = self.getSystemVolume() {
                    if self.isSystemMuted() {
                        self.setSystemMute(false)
                    } else {
                        self.setSystemVolume(min(current + step, 1.0))
                    }
                }
            case "down":
                if let current = self.getSystemVolume() {
                    if self.isSystemMuted() {
                        self.setSystemMute(false)
                    } else {
                        self.setSystemVolume(max(current - step, 0.0))
                    }
                }
            case "mute":
                self.setSystemMute(true)
            case "unmute":
                self.setSystemMute(false)
            default: return
            }
        default: return
        }
        
        self.mqtt.controlAck(cmd)
    }
}

// MARK: - Audio helpers

extension SystemStats {
    func disableControl() {
        self.control = false
    }
    
    func triggerUpdate() {
        debug("received remote update command, checking for a new version...", log: self.log)
        NotificationCenter.default.post(name: .remoteUpdate, object: nil)
    }
    
    func sleep() {
        let minInterval: TimeInterval = 300
        let now = Date()
        self.cooldownLock.lock()
        if let last = self.lastSleepTime, now.timeIntervalSince(last) < minInterval {
            self.cooldownLock.unlock()
            debug("Sleep command ignored due to cooldown", log: self.log)
            return
        }
        self.lastSleepTime = now
        self.cooldownLock.unlock()
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["sleepnow"]
        do {
            try process.run()
        } catch {
            self.cooldownLock.lock()
            self.lastSleepTime = nil
            self.cooldownLock.unlock()
            debug("Failed to invoke pmset sleepnow: \(error.localizedDescription)", log: self.log)
        }
    }
    
    private func getDefaultOutputDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : nil
    }
    
    func isSystemMuted() -> Bool {
        guard let deviceID = self.getDefaultOutputDevice() else { return false }
        
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 0
        )
        var muteValue: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &propertyAddress, 0, nil, &size, &muteValue)
        return status == noErr && muteValue == 1
    }
    
    func setSystemMute(_ mute: Bool) {
        guard let deviceID = self.getDefaultOutputDevice() else { return }
        
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 0
        )
        var muteValue: UInt32 = mute ? 1 : 0
        AudioObjectSetPropertyData(deviceID, &propertyAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muteValue)
    }
    
    func getSystemVolume() -> Float32? {
        guard let deviceID = self.getDefaultOutputDevice() else { return nil }
        
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 0
        )
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &propertyAddress, 0, nil, &size, &volume)
        return status == noErr ? volume : nil
    }
    
    func setSystemVolume(_ volume: Float32) {
        guard let deviceID = self.getDefaultOutputDevice() else { return }
        
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 0
        )
        var vol = max(0.0, min(1.0, volume))
        AudioObjectSetPropertyData(deviceID, &propertyAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
    }
}

// MARK: - Auth

public enum RemoteAuthError: Error {
    case unauthorized
}

public class RemoteAuth {
    private let credentialLock = NSRecursiveLock()
    private var credentialGeneration: UInt = 0
    fileprivate var generation: UInt {
        self.credentialLock.lock()
        defer { self.credentialLock.unlock() }
        return self.credentialGeneration
    }
    public var accessToken: String {
        (try? RemoteKeychain.credentials())?.access_token ?? ""
    }
    private var clientID: String = "stats"
    
    private var deviceCode: String = ""
    private var userCode: String = ""
    private var interval: Int = 5
    private var repeater: Repeater?
    
    private var isRefreshing = false
    private var refreshCompletions: [(Result<String, Error>) -> Void] = []
    
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()
    
    private static let formAllowed: CharacterSet = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        
    private static func formBody(_ pairs: [(String, String)]) -> Data {
        let body = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
    
    private final class EnrollmentSession: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    
    public static func enroll(_ arguments: [String]) async throws -> String {
        try RemoteKeychain.disableEnrollmentPrompts()
        if arguments == ["credentials"] {
            if try RemoteKeychain.migrate() != nil { return "ready" }
            try RemoteKeychain.checkWritable()
            return "missing"
        }
        
        let session = URLSession(configuration: .ephemeral, delegate: EnrollmentSession(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        if arguments == ["poll"] {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let code = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines), !code.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var request = URLRequest(url: SystemStats.authHost.appendingPathComponent("token"), timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = self.formBody([
                ("client_id", "stats"),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                ("device_code", code)
            ])
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch is URLError {
                return "retry"
            }
            guard let http = result.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            switch http.statusCode {
            case 200:
                let tokens = try JSONDecoder().decode(TokenResponse.self, from: result.0)
                try RemoteKeychain.store(tokens)
                return "ready"
            case 400:
                let body = try JSONSerialization.jsonObject(with: result.0) as? [String: Any]
                let error = body?["error"] as? String ?? ""
                switch error.isEmpty || error == "BAD_REQUEST" ? body?["message"] as? String : error {
                case "authorization_pending": return "pending"
                case "slow_down": return "slow_down"
                default: throw RemoteAuthError.unauthorized
                }
            case 429: return "slow_down"
            case 500...599: return "retry"
            default: throw URLError(.badServerResponse)
            }
        }
        guard arguments.count == 2, arguments[0] == "status", let id = UUID(uuidString: arguments[1]) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        guard let tokens = try RemoteKeychain.credentials() else { throw RemoteAuthError.unauthorized }
        var request = URLRequest(url: SystemStats.host.appendingPathComponent("v1/machine"), timeoutInterval: 15)
        request.setValue("Bearer \(tokens.access_token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 403 { return "denied" }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        
        struct Machine: Decodable {
            let id: String
            let online: Bool
        }
        let machines = try JSONDecoder().decode([Machine].self, from: data)
        guard let machine = machines.first(where: { UUID(uuidString: $0.id) == id }) else { return "missing" }
        return machine.online ? "online" : "offline"
    }
    
    public init() {
        do {
            try RemoteKeychain.migrate()
        } catch {
            print("Remote credential migration failed: \(error.localizedDescription)")
        }
    }
    
    deinit {
        self.session.invalidateAndCancel()
    }
    
    public func isAuthorized(completion: @escaping (Bool) -> Void) {
        self.authorize { result in
            if case .success = result { completion(true) } else { completion(false) }
        }
    }
    public func hasCredentials() -> Bool {
        (try? RemoteKeychain.credentials()) != nil
    }
    
    public func login(completion: @escaping (URL?) -> Void) {
        let generation = self.generation
        self.registerDevice { [weak self] device in
            guard let self, self.generation == generation else {
                completion(nil)
                return
            }
            guard let device else {
                completion(nil)
                return
            }
            completion(device.verification_uri_complete)
            
            self.deviceCode = device.device_code
            self.userCode = device.user_code
            self.interval = device.interval ?? 5
            
            self.repeater = Repeater(seconds: self.interval) { [weak self] in
                guard let self, self.generation == generation else { return }
                self.pollForToken(generation: generation) { [weak self] error in
                    guard let self, self.generation == generation else { return }
                    guard error == nil else {
                        print(error?.localizedDescription ?? "error pooling for token")
                        self.repeater?.pause()
                        self.repeater = nil
                        return
                    }
                }
            }
            self.repeater?.start()
        }
    }
    
    fileprivate func logout() -> Bool {
        self.credentialLock.lock()
        do {
            try RemoteKeychain.clear()
        } catch {
            self.credentialLock.unlock()
            print("Could not remove remote credentials: \(error.localizedDescription)")
            return false
        }
        self.credentialGeneration &+= 1
        let completions = self.refreshCompletions
        self.refreshCompletions.removeAll()
        self.isRefreshing = false
        self.credentialLock.unlock()
        self.repeater?.pause()
        self.repeater = nil
        completions.forEach { $0(.failure(CancellationError())) }
        return true
    }
    
    fileprivate func authorize(rejectedToken: String? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        self.credentialLock.lock()
        let tokens: TokenResponse
        do {
            guard let stored = try RemoteKeychain.credentials() else { throw RemoteAuthError.unauthorized }
            tokens = stored
        } catch {
            self.credentialLock.unlock()
            completion(.failure(error))
            return
        }
        // Another request may already have replaced the token rejected by the server.
        if rejectedToken != tokens.access_token && !self.isTokenExpired(tokens.access_token) {
            self.credentialLock.unlock()
            completion(.success(tokens.access_token))
            return
        }
        self.refreshCompletions.append(completion)
        guard !self.isRefreshing else {
            self.credentialLock.unlock()
            return
        }
        self.isRefreshing = true
        let generation = self.credentialGeneration
        self.credentialLock.unlock()
        
        var request = URLRequest(url: SystemStats.authHost.appendingPathComponent("token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = RemoteAuth.formBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", tokens.refresh_token),
            ("device_id", SystemStats.shared.id.uuidString)
        ])
        
        self.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let result: Result<TokenResponse, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 401 {
                result = .failure(RemoteAuthError.unauthorized)
            } else if let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data, let token = try? JSONDecoder().decode(TokenResponse.self, from: data),
                      !token.access_token.isEmpty, !token.refresh_token.isEmpty {
                result = .success(token)
            } else {
                result = .failure(URLError(.badServerResponse))
            }
            self.completeRefresh(result, generation: generation)
        }.resume()
    }
    
    private func completeRefresh(_ result: Result<TokenResponse, Error>, generation: UInt) {
        self.credentialLock.lock()
        guard generation == self.credentialGeneration else {
            self.credentialLock.unlock()
            return
        }
        let authorization: Result<String, Error>
        switch result {
        case .success(let token):
            authorization = Result {
                try RemoteKeychain.store(token)
                return token.access_token
            }
        case .failure(let error):
            authorization = .failure(error)
        }
        let completions = self.refreshCompletions
        self.refreshCompletions.removeAll()
        self.isRefreshing = false
        self.credentialLock.unlock()
        completions.forEach { $0(authorization) }
    }
    
    private func registerDevice(completion: @escaping (DeviceResponse?) -> Void) {
        guard let url = URL(string: "\(SystemStats.authHost)/device") else {
            completion(nil)
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        
        request.httpBody = RemoteAuth.formBody([
            ("client_id", self.clientID),
            ("device_id", SystemStats.shared.id.uuidString)
        ])
        
        self.session.dataTask(with: request) { data, response, error in
            guard error == nil, let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200,
                  let data = data, let resp = try? JSONDecoder().decode(DeviceResponse.self, from: data) else {
                completion(nil)
                return
            }
            completion(resp)
        }.resume()
    }
    
    private func pollForToken(generation: UInt, completion: @escaping (Error?) -> Void) {
        guard let url = URL(string: "\(SystemStats.authHost)/token") else {
            completion(nil)
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        
        request.httpBody = RemoteAuth.formBody([
            ("client_id", self.clientID),
            ("device_code", self.deviceCode),
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
        ])
        
        self.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else {
                completion(nil)
                return
            }
            guard self.generation == generation else {
                completion(CancellationError())
                return
            }
            if let error = error {
                completion(error)
                return
            }
            
            guard let httpResponse = response as? HTTPURLResponse else {
                completion(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response"]))
                return
            }
            
            if httpResponse.statusCode == 200 {
                guard let data = data else {
                    completion(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "No data returned"]))
                    return
                }
                
                do {
                    let result = try JSONDecoder().decode(TokenResponse.self, from: data)
                    self.credentialLock.lock()
                    guard self.credentialGeneration == generation else {
                        self.credentialLock.unlock()
                        completion(CancellationError())
                        return
                    }
                    do {
                        defer { self.credentialLock.unlock() }
                        try RemoteKeychain.store(result)
                    }
                    self.repeater?.pause()
                    self.repeater = nil
                    DispatchQueue.main.async {
                        guard self.generation == generation else { return }
                        NotificationCenter.default.post(name: .remoteLoginSuccess, object: nil)
                    }
                    completion(nil)
                } catch {
                    completion(error)
                }
            } else if httpResponse.statusCode == 400 {
                guard let data = data, let responseString = String(data: data, encoding: .utf8) else {
                    completion(NSError(domain: "", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Bad request"]))
                    return
                }
                
                if responseString.contains("authorization_pending") {
                    completion(nil)
                } else if responseString.contains("expired_token") {
                    completion(NSError(domain: "", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Device code expired, please re-register"]))
                } else if responseString.contains("slow_down") {
                    self.interval += 5
                    self.repeater?.reset(seconds: self.interval)
                    self.repeater?.start()
                    completion(nil)
                } else {
                    completion(NSError(domain: "", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: responseString]))
                }
            } else {
                let errorMessage = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Unknown error"
                completion(NSError(domain: "", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Failed to get token (\(httpResponse.statusCode)): \(errorMessage)"]))
            }
        }.resume()
    }
    
    private func isTokenExpired(_ token: String) -> Bool {
        let parts = token.components(separatedBy: ".")
        guard parts.count == 3 else { return true }
        
        let payload = parts[1]
        var base64 = payload
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            
        while base64.count % 4 != 0 {
            base64 += "="
        }
        
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = json["exp"] as? TimeInterval else {
            return true
        }
        
        return Date().timeIntervalSince1970 >= exp
    }
}

// MARK: - MQTT

final class RemoteMetricBatch {
    private let queue: DispatchQueue
    private let isEnabled: (String) -> Bool
    private let publish: (Data) -> Void
    private var pending: [String: String] = [:]
    private var flush: DispatchWorkItem?
    private var lastSensorWindow: Int?
    
    init(queue: DispatchQueue, isEnabled: @escaping (String) -> Bool = { _ in true }, publish: @escaping (Data) -> Void) {
        self.queue = queue
        self.isEnabled = isEnabled
        self.publish = publish
    }
    
    deinit {
        self.flush?.cancel()
    }
    
    func append(key: String, value: RemoteType) {
        guard self.isEnabled(key) else { return }
        if key == "Sensors@SensorsReader" {
            let window = Int(ProcessInfo.processInfo.systemUptime / 3)
            guard self.lastSensorWindow != window else { return }
            self.lastSensorWindow = window
            SystemStats.shared.registerPendingSensorNames()
        }
        guard let metric = value.remote() else { return }
        
        self.pending[key] = metric
        guard self.flush == nil else { return }
        
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            
            let metrics = self.pending.filter { self.isEnabled($0.key) }
            self.pending.removeAll(keepingCapacity: true)
            self.flush = nil
            if !metrics.isEmpty, let data = try? JSONEncoder().encode(metrics) {
                self.publish(data)
            }
        }
        self.flush = work
        self.queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: work)
    }
    
    func remove(module: String) {
        if module == "Sensors" {
            self.lastSensorWindow = nil
        }
        self.pending = self.pending.filter { !$0.key.hasPrefix("\(module)@") }
        if self.pending.isEmpty {
            self.flush?.cancel()
            self.flush = nil
        }
    }
    
    func cancel() {
        self.lastSensorWindow = nil
        self.flush?.cancel()
        self.flush = nil
        self.pending.removeAll()
    }
}

enum MQTTPacketType: UInt8 {
    case connect = 1
    case connack = 2
    case publish = 3
    case puback = 4
    case subscribe = 8
    case suback = 9
    case pingreq = 12
    case pingresp = 13
    case disconnect = 14
}

class MQTTManager: NSObject {
    public var registerCallback: (() -> Void)? = nil
    public var commandCallback: ((String, Data?) -> Void)? = nil
    public var unregisterHandler: (() -> Void)? = nil
    
    private var webSocket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var isConnected = false
    private var isConnecting = false
    private var isDisconnected = false
    private var isReconnecting = false
    private var connectionGeneration: UInt = 0
    private var connectionToken: String?
    private var reconnectAttempts = 0
    private var maxReconnectDelay: TimeInterval = 60.0
    private var pingTimer: DispatchSourceTimer?
    private var reachability: Reachability = Reachability(start: true)
    private let log: NextLog
    private var packetIdentifier: UInt16 = 1
    
    private let stateQueue = DispatchQueue(label: "eu.exelban.Stats.Remote.MQTT")
    private static let stateQueueKey = DispatchSpecificKey<Void>()
    
    private lazy var metrics = RemoteMetricBatch(
        queue: self.stateQueue,
        isEnabled: { SystemStats.shared.shouldSendMetric(key: $0) },
        publish: { [weak self] data in
            guard let self, SystemStats.shared.monitoring && SystemStats.shared.isAuthorized else { return }
            
            self.publish(topic: "stats/\(SystemStats.shared.id.uuidString)/metrics", data: data)
        }
    )
    
    override init() {
        self.log = NextLog.shared.copy(category: "Remote MQTT")
        
        super.init()
        
        self.stateQueue.setSpecific(key: MQTTManager.stateQueueKey, value: ())
        
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = self.stateQueue
        self.session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
        
        self.reachability.reachable = { [weak self] in
            if SystemStats.shared.auth.hasCredentials() {
                self?.connect()
            }
        }
        self.reachability.unreachable = { [weak self] in
            self?.disconnect()
        }
    }
    
    private func onStateQueue(_ block: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: MQTTManager.stateQueueKey) != nil {
            block()
        } else {
            self.stateQueue.async(execute: block)
        }
    }
    
    deinit {
        self.session?.invalidateAndCancel()
        self.session = nil
    }
    
    public func connect(rejectedToken: String? = nil) {
        self.onStateQueue {
            guard SystemStats.shared.remoteEnabled, !self.isConnected && !self.isConnecting else { return }
            self.isDisconnected = false
            self.isConnecting = true
            let generation = self.connectionGeneration
            let authGeneration = SystemStats.shared.auth.generation
            
            SystemStats.shared.authorize(rejectedToken: rejectedToken) { [weak self = self] result in
                guard let self else { return }
                
                self.onStateQueue {
                    guard generation == self.connectionGeneration,
                          authGeneration == SystemStats.shared.auth.generation, !self.isDisconnected else { return }
                    switch result {
                    case .success(let token):
                        self.connectionToken = token
                        self.webSocket?.cancel(with: .normalClosure, reason: nil)
                        self.webSocket = self.session?.webSocketTask(with: SystemStats.brokerHost, protocols: ["mqtt"])
                        self.webSocket?.resume()
                        self.receiveMessage()
                        debug("MQTT WebSocket connecting...", log: self.log)
                    case .failure(let error):
                        self.isConnecting = false
                        if error is RemoteAuthError || error is CancellationError { return }
                        debug("Authorization failed, retrying connection...", log: self.log)
                        self.reconnect()
                    }
                }
            }
        }
    }
    
    public func disconnect() {
        self.onStateQueue {
            self.metrics.cancel()
            self.connectionGeneration &+= 1
            self.isDisconnected = true
            self.isConnecting = false
            self.isReconnecting = false
            self.reconnectAttempts = 0
            
            self.sendStatus(false)
            self.sendDisconnect()
            
            self.webSocket?.cancel(with: .normalClosure, reason: nil)
            self.webSocket = nil
            self.isConnected = false
            self.stopPingTimer()
            debug("MQTT disconnected gracefully", log: self.log)
        }
    }
    
    private func reconnect() {
        guard !self.isDisconnected && !self.isReconnecting else { return }
        
        self.isReconnecting = true
        
        let delays: [TimeInterval] = [1, 3, 5, 10, 20, 40]
        let delayIndex = min(self.reconnectAttempts, delays.count - 1)
        let delay = self.reconnectAttempts >= delays.count ? self.maxReconnectDelay : delays[delayIndex]
        
        debug("Waiting \(delay) seconds before next MQTT reconnection attempt...", log: self.log)
        let generation = self.connectionGeneration
        
        self.stateQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connectionGeneration == generation else { return }
            
            self.isReconnecting = false
            
            guard !self.isDisconnected && !self.isConnected else {
                self.reconnectAttempts = 0
                return
            }
            
            self.reconnectAttempts += 1
            debug("Attempting MQTT reconnection #\(self.reconnectAttempts)", log: self.log)
            self.connect()
        }
    }
    
    public func sendStatus(_ value: Bool) {
        let status = value ? "online" : "offline"
        let topic = "stats/\(SystemStats.shared.id.uuidString)/status"
        if let payload = status.data(using: .utf8) {
            self.publish(topic: topic, data: payload)
        }
    }
    
    private func sendConnect() {
        guard let token = self.connectionToken else { return }
        let connectPacket = self.createConnectPacket(username: SystemStats.shared.id.uuidString, password: token)
        self.webSocket?.send(.data(connectPacket)) { error in
            if let error = error {
                print("Error sending MQTT CONNECT: \(error)")
            }
        }
    }
    
    private func sendDisconnect() {
        let disconnectPacket = Data([MQTTPacketType.disconnect.rawValue << 4, 0])
        self.webSocket?.send(.data(disconnectPacket)) { _ in }
    }
    
    private func sendPingRequest() {
        let pingPacket = Data([MQTTPacketType.pingreq.rawValue << 4, 0])
        self.webSocket?.send(.data(pingPacket)) { error in
            if let error = error {
                print("Error sending MQTT PINGREQ: \(error)")
            }
        }
    }
    
    public func controlAck(_ cmd: String, completion: (() -> Void)? = nil) {
        let topic = "stats/\(SystemStats.shared.id.uuidString)/control-ack"
        self.publish(topic: topic, data: Data(cmd.utf8), completion: completion)
    }
    
    public func publish(topic: String, data: Data, retain: Bool = false, completion: (() -> Void)? = nil) {
        self.onStateQueue {
            guard self.isConnected, let socket = self.webSocket else {
                completion?()
                return
            }
            
            let publishPacket = self.createPublishPacket(topic: topic, payload: data, retain: retain)
            socket.send(.data(publishPacket)) { error in
                if let error = error {
                    print("Error publishing MQTT message: \(error)")
                }
                completion?()
            }
        }
    }
    
    public func publishMetric(key: String, value: RemoteType) {
        self.onStateQueue {
            guard self.isConnected && SystemStats.shared.shouldSendMetric(key: key) else { return }
            
            self.metrics.append(key: key, value: value)
        }
    }
    
    public func discardMetrics() {
        self.onStateQueue {
            self.metrics.cancel()
        }
    }
    
    public func discardMetrics(for module: String) {
        self.onStateQueue {
            self.metrics.remove(module: module)
        }
    }
    
    private func subscribe(to topic: String) {
        guard self.isConnected else { return }
        
        let subscribePacket = self.createSubscribePacket(topic: topic)
        self.webSocket?.send(.data(subscribePacket)) { error in
            if let error = error {
                print("Error subscribing to MQTT topic: \(error)")
            }
        }
    }
    
    private func createConnectPacket(username: String, password: String) -> Data {
        var packet = Data()
        
        let fixedHeaderByte = MQTTPacketType.connect.rawValue << 4
        
        var variableHeader = Data()
        variableHeader.append(contentsOf: self.encodeString("MQTT"))
        variableHeader.append(4)
        
        var connectFlags: UInt8 = 0x00
        connectFlags |= 0x80
        connectFlags |= 0x40
        variableHeader.append(connectFlags)
        variableHeader.append(contentsOf: [0x03, 0x84])
        
        var payload = Data()
        payload.append(contentsOf: self.encodeString("stats-\(username)"))
        payload.append(contentsOf: self.encodeString(username))
        payload.append(contentsOf: self.encodeString(password))
        
        let remainingLength = variableHeader.count + payload.count
        packet.append(fixedHeaderByte)
        packet.append(contentsOf: self.encodeRemainingLength(remainingLength))
        packet.append(variableHeader)
        packet.append(payload)
        
        return packet
    }
    
    private func createPublishPacket(topic: String, payload: Data, retain: Bool = false) -> Data {
        var packet = Data()
        
        let fixedHeaderByte = (MQTTPacketType.publish.rawValue << 4) | (retain ? 0x01 : 0x00)
        
        var variableHeader = Data()
        variableHeader.append(contentsOf: self.encodeString(topic))
        
        let remainingLength = variableHeader.count + payload.count
        
        packet.append(fixedHeaderByte)
        packet.append(contentsOf: self.encodeRemainingLength(remainingLength))
        packet.append(variableHeader)
        packet.append(payload)
        
        return packet
    }
    
    private func createSubscribePacket(topic: String) -> Data {
        var packet = Data()
        
        let fixedHeaderByte = (MQTTPacketType.subscribe.rawValue << 4) | 0x02
        
        var variableHeader = Data()
        
        let packetId = self.getNextPacketId()
        variableHeader.append(contentsOf: [UInt8(packetId >> 8), UInt8(packetId & 0xFF)])
        
        var payload = Data()
        payload.append(contentsOf: self.encodeString(topic))
        payload.append(0x00)
        
        let remainingLength = variableHeader.count + payload.count
        
        packet.append(fixedHeaderByte)
        packet.append(contentsOf: self.encodeRemainingLength(remainingLength))
        packet.append(variableHeader)
        packet.append(payload)
        
        return packet
    }
    
    private func encodeString(_ string: String) -> [UInt8] {
        let data = string.data(using: .utf8) ?? Data()
        let length = data.count
        return [UInt8(length >> 8), UInt8(length & 0xFF)] + Array(data)
    }
    
    private func encodeRemainingLength(_ length: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var remainingLength = length
        
        repeat {
            var byte = UInt8(remainingLength % 128)
            remainingLength /= 128
            if remainingLength > 0 {
                byte |= 128
            }
            bytes.append(byte)
        } while remainingLength > 0
        
        return bytes
    }
    
    private func getNextPacketId() -> UInt16 {
        self.packetIdentifier &+= 1
        if self.packetIdentifier == 0 {
            self.packetIdentifier = 1
        }
        return self.packetIdentifier
    }
    
    private func handleMQTTPacket(_ data: Data) {
        guard data.count >= 2 else { return }
        
        let packetType = MQTTPacketType(rawValue: (data[0] >> 4) & 0x0F)
        
        switch packetType {
        case .connack:
            self.handleConnAck(data)
        case .pingresp:
            break
        case .suback:
            break
        case .publish:
            self.handlePublish(data)
        default:
            break
        }
    }
    
    private func handleConnAck(_ data: Data) {
        guard data.count >= 4 else { return }
        
        self.isConnecting = false
        
        let returnCode = data[3]
        if returnCode == 0 {
            self.isConnected = true
            self.isReconnecting = false
            self.reconnectAttempts = 0
            self.startPingTimer()
            self.subscribeToTopics()
            self.sendStatus(true)
            debug("MQTT connected successfully", log: self.log)
            DispatchQueue.main.async {
                self.registerCallback?()
            }
        } else {
            debug("MQTT connection failed with code: \(returnCode)", log: self.log)
        }
    }
    
    private func subscribeToTopics() {
        self.subscribe(to: "stats/\(SystemStats.shared.id.uuidString)/control/+")
        self.subscribe(to: "stats/\(SystemStats.shared.id.uuidString)/unregister")
    }
    
    private func receiveMessage() {
        guard let socket = self.webSocket else { return }
        socket.receive { [weak self] result in
            guard let self else { return }
            
            self.onStateQueue {
                guard socket === self.webSocket else { return }
                switch result {
                case .failure:
                    self.metrics.cancel()
                    self.isConnected = false
                    self.isConnecting = false
                    self.handleWebSocketError()
                case .success(let message):
                    switch message {
                    case .data(let data):
                        self.handleMQTTPacket(data)
                    case .string:
                        break
                    @unknown default:
                        break
                    }
                    self.receiveMessage()
                }
            }
        }
    }
    
    private func startPingTimer() {
        self.stopPingTimer()
        let timer = DispatchSource.makeTimerSource(queue: self.stateQueue)
        timer.schedule(deadline: .now() + 450, repeating: 450)
        timer.setEventHandler { [weak self] in
            self?.sendPingRequest()
        }
        timer.resume()
        self.pingTimer = timer
    }
    
    private func stopPingTimer() {
        self.pingTimer?.cancel()
        self.pingTimer = nil
    }
    
    private func handleWebSocketError() {
        if let response = self.webSocket?.response as? HTTPURLResponse, response.statusCode == 401 {
            self.connect(rejectedToken: self.connectionToken)
        } else {
            self.reconnect()
        }
    }
    
    private func handlePublish(_ data: Data) {
        var offset = 1
        while offset < data.count && data[offset] & 0x80 != 0 { offset += 1 }
        guard offset < data.count else { return }
        offset += 1
        
        guard data.count > offset + 1 else { return }
        let topicLength = Int(data[offset]) << 8 | Int(data[offset + 1])
        offset += 2
        
        guard data.count >= offset + topicLength else { return }
        let topicData = data.subdata(in: offset..<(offset + topicLength))
        guard let topic = String(data: topicData, encoding: .utf8) else { return }
        offset += topicLength
        
        let base = "stats/\(SystemStats.shared.id.uuidString)/"
        if topic == base + "unregister" {
            self.publish(topic: topic, data: Data(), retain: true)
            DispatchQueue.main.async {
                self.unregisterHandler?()
            }
            return
        }
        
        let controlPrefix = base + "control/"
        guard topic.hasPrefix(controlPrefix) else { return }
        let commandName = String(topic.dropFirst(controlPrefix.count))
        guard !commandName.isEmpty, !commandName.contains("/") else { return }
        let payload = data.subdata(in: offset..<data.count)
        DispatchQueue.main.async {
            self.commandCallback?(commandName, payload)
        }
    }
}

extension MQTTManager: URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === self.webSocket else { return }
        debug("MQTT WebSocket opened, sending CONNECT", log: self.log)
        self.sendConnect()
    }
    
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === self.webSocket else { return }
        self.metrics.cancel()
        self.stopPingTimer()
        self.sendStatus(false)
        self.isConnected = false
        self.isConnecting = false
        debug("MQTT WebSocket closed", log: self.log)
        self.reconnect()
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.webSocket else { return }
        self.metrics.cancel()
        if let error = error {
            if let response = task.response as? HTTPURLResponse {
                debug("MQTT WebSocket failed: \(error.localizedDescription), status: \(response.statusCode)", log: self.log)
            } else {
                debug("MQTT WebSocket failed: \(error.localizedDescription)", log: self.log)
            }
        }
        self.stopPingTimer()
        self.isConnected = false
        self.isConnecting = false
        if !self.isDisconnected {
            self.reconnect()
        }
    }
}

// MARK: - Keychain

// SSH enrollment and existing credentials use the file-based login keychain and its application ACLs.
private protocol LoginKeychainAccess {
    static func disableInteraction() throws
    static func validate(_ ref: CFTypeRef) throws -> SecKeychainItem
}

enum RemoteKeychain {
    private static let service = (Bundle.main.bundleIdentifier ?? "eu.exelban.Stats") + ".remote"
    private static let account = "credentials"
    
    private static let access: LoginKeychainAccess.Type = RemoteKeychain.self
    
    static func disableEnrollmentPrompts() throws {
        try self.access.disableInteraction()
    }
    
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
            kSecAttrAccount as String: account
        ]
    }
    
    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    
    private static func read(_ account: String) throws -> Data? {
        var query = self.query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try self.check(status)
        guard let data = item as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
    
    private static func add(_ data: Data, account: String) -> OSStatus {
        var query = self.query(account)
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil)
    }
    
    private static func remove(_ account: String) throws {
        let status = SecItemDelete(self.query(account) as CFDictionary)
        if status != errSecItemNotFound { try self.check(status) }
    }
    
    private static func protectedItem() throws -> (reference: SecKeychainItem, data: Data)? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = self.query(self.account)
        query[kSecReturnRef as String] = true
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try self.check(status)
        guard let values = result as? [String: Any], let ref = values[kSecValueRef as String],
              let data = values[kSecValueData as String] as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return (try self.access.validate(ref as CFTypeRef), data)
    }
    
    static func store(_ tokens: TokenResponse) throws {
        guard !tokens.access_token.isEmpty, !tokens.refresh_token.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let data = try JSONEncoder().encode(tokens)
        let status = self.add(data, account: self.account)
        if status == errSecDuplicateItem {
            let attributes = [kSecValueData as String: data]
            var items = self.query(self.account)
            guard let item = try self.protectedItem() else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound)) }
            items[kSecMatchItemList as String] = [item.reference]
            try self.check(SecItemUpdate(items as CFDictionary, attributes as CFDictionary))
        } else {
            try self.check(status)
        }
    }
    
    static func credentials() throws -> TokenResponse? {
        guard let data = try self.protectedItem()?.data else { return try self.migrate() }
        let tokens = try JSONDecoder().decode(TokenResponse.self, from: data)
        return tokens.access_token.isEmpty || tokens.refresh_token.isEmpty ? nil : tokens
    }
    
    @discardableResult static func migrate() throws -> TokenResponse? {
        let defaults = UserDefaults.standard
        var stored = try self.protectedItem()?.data
        if stored == nil {
            func legacy(_ key: String) throws -> String {
                if let data = try self.read(key) {
                    guard let value = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
                    return value
                }
                return defaults.bool(forKey: "remote_tokens_migrated_to_keychain") ? "" : defaults.string(forKey: key) ?? ""
            }
            let tokens = try TokenResponse(access_token: legacy("access_token"), refresh_token: legacy("refresh_token"))
            guard !tokens.access_token.isEmpty || !tokens.refresh_token.isEmpty else { return nil }
            let data = try JSONEncoder().encode(tokens)
            // Adding a new item gives the signed app its own ACL. Updating an old item retains its CLI access.
            let status = self.add(data, account: self.account)
            if status != errSecDuplicateItem { try self.check(status) }
            stored = try self.protectedItem()?.data
            guard status == errSecDuplicateItem || stored == data else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard let stored else { throw CocoaError(.fileReadCorruptFile) }
        let tokens = try JSONDecoder().decode(TokenResponse.self, from: stored)
        try self.clearLegacy()
        return tokens.access_token.isEmpty || tokens.refresh_token.isEmpty ? nil : tokens
    }
    
    private static func clearLegacy() throws {
        for key in ["access_token", "refresh_token"] {
            try self.remove(key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(true, forKey: "remote_tokens_migrated_to_keychain")
    }
    
    static func clear() throws {
        try self.clearLegacy()
        try self.remove(self.account)
    }
    
    static func checkWritable() throws {
        let account = "install_probe_\(UUID().uuidString)"
        let probe = Data("probe".utf8)
        try self.check(self.add(probe, account: account))
        let result = Result { try self.read(account) }
        try self.remove(account)
        guard try result.get() == probe else { throw CocoaError(.fileReadCorruptFile) }
    }
}

extension RemoteKeychain: LoginKeychainAccess {
    @available(*, deprecated)
    fileprivate static func disableInteraction() throws {
        try self.check(SecKeychainSetUserInteractionAllowed(false))
    }
    
    @available(*, deprecated)
    fileprivate static func validate(_ ref: CFTypeRef) throws -> SecKeychainItem {
        guard CFGetTypeID(ref) == SecKeychainItemGetTypeID() else { throw CocoaError(.fileReadCorruptFile) }
        let item = ref as! SecKeychainItem
        var access: SecAccess?
        try self.check(SecKeychainItemCopyAccess(item, &access))
        guard let access, let entries = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL],
              entries.count == 1, let entry = entries.first,
              (SecAccessCopyMatchingACLList(access, kSecACLAuthorizationAny) as? [SecACL])?.isEmpty != false else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecAuthFailed))
        }
        var apps: CFArray?
        var description: CFString?
        var prompt = SecKeychainPromptSelector()
        try self.check(SecACLCopyContents(entry, &apps, &description, &prompt))
        // The noninteractive read above must succeed with a single trusted app.
        guard let apps, CFArrayGetCount(apps) == 1 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecAuthFailed))
        }
        return item
    }
}
