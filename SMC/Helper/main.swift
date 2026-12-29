//
//  main.swift
//  Helper
//
//  Created by Serhiy Mytrovtsiy on 17/11/2022
//  Using Swift 5.0
//  Running on macOS 13.0
//
//  Copyright © 2022 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import Security

let helper = Helper()
helper.run()

final class HelperConnectionState {
    private let lock = NSLock()
    private var connections = [NSXPCConnection]()
    private var hadConnection = false
    private var stopping = false
    
    func accept(_ connection: NSXPCConnection) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.stopping else { return false }
        self.connections.append(connection)
        self.hadConnection = true
        return true
    }
    
    func remove(_ connection: NSXPCConnection) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.connections.removeAll { $0 === connection }
    }
    
    func beginShutdownIfIdle() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.hadConnection && self.connections.isEmpty else { return false }
        self.stopping = true
        return true
    }
}

class Helper: NSObject, NSXPCListenerDelegate, HelperProtocol {
    private let listener: NSXPCListener
    private let smcQueue = DispatchQueue(label: "eu.exelban.Stats.SMC.Helper.smcQueue")
    
    private let connectionState = HelperConnectionState()
    private var shouldQuitCheckInterval = 1.0
    
    override init() {
        self.listener = NSXPCListener(machServiceName: "eu.exelban.Stats.SMC.Helper")
        super.init()
        self.listener.delegate = self
    }
    
    public func run() {
        let args = CommandLine.arguments.dropFirst()
        if !args.isEmpty && args.first == "uninstall" {
            NSLog("detected uninstall command")
            if let val = args.last, let pid: pid_t = Int32(val) {
                while kill(pid, 0) == 0 {
                    usleep(50000)
                }
            }
            self.uninstallHelper()
            exit(0)
        }
        
        self.listener.resume()
        while !self.connectionState.beginShutdownIfIdle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: self.shouldQuitCheckInterval))
        }
        self.listener.invalidate()
    }
    
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard CodesignCheck.isValid(newConnection) else {
            NSLog("invalid connection, dropping")
            return false
        }
        
        newConnection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            guard let connection = newConnection else { return }
            self?.connectionState.remove(connection)
        }
        
        guard self.connectionState.accept(newConnection) else { return false }
        newConnection.resume()
        
        return true
    }
    
    private func uninstallHelper() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.qualityOfService = QualityOfService.userInitiated
        process.arguments = ["unload", "/Library/LaunchDaemons/eu.exelban.Stats.SMC.Helper.plist"]
        do {
            try process.run()
            process.waitUntilExit()
            
            if process.terminationStatus != .zero {
                NSLog("termination code: \(process.terminationStatus)")
            }
            NSLog("unloaded from launchctl")
        } catch let err {
            NSLog("launchctl unload: \(err)")
        }
        
        do {
            try FileManager.default.removeItem(at: URL(fileURLWithPath: "/Library/LaunchDaemons/eu.exelban.Stats.SMC.Helper.plist"))
        } catch let err {
            NSLog("plist deletion: \(err)")
        }
        NSLog("property list deleted")
        
        do {
            try FileManager.default.removeItem(at: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/eu.exelban.Stats.SMC.Helper"))
        } catch let err {
            NSLog("helper deletion: \(err)")
        }
        NSLog("smc helper deleted")
    }
}

extension Helper {
    func version(completion: (String) -> Void) {
        completion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
    }
    
    private func hasFan(_ id: Int) -> Bool {
        guard (0...9).contains(id), let count = SMC.shared.getValue("FNum") else { return false }
        return Double(id) < count
    }
    
    func setFanMode(id: Int, mode: Int, completion: (String?) -> Void) {
        self.smcQueue.sync {
            guard let mode = FanMode(rawValue: mode), self.hasFan(id), SMC.shared.setFanMode(id, mode: mode) else {
                completion(nil)
                return
            }
            completion("")
        }
    }
    
    func setFanSpeed(id: Int, value: Int, completion: (String?) -> Void) {
        self.smcQueue.sync {
            completion(self.hasFan(id) && SMC.shared.setFanSpeed(id, speed: value) ? "" : nil)
        }
    }
    
    func resetFanControl(completion: (String?) -> Void) {
        self.smcQueue.sync {
            #if arch(arm64)
            completion(SMC.shared.resetFanControl() ? "" : nil)
            #else
            completion("")
            #endif
        }
    }
    
    func uninstall() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/eu.exelban.Stats.SMC.Helper")
        process.qualityOfService = QualityOfService.userInitiated
        process.arguments = ["uninstall", String(getpid())]
        do {
            try process.run()
        } catch let err {
            NSLog("uninstall: \(err)")
        }
        exit(0)
    }
}

private struct CodesignCheck {
    static func isValid(_ connection: NSXPCConnection) -> Bool {
        guard let clients = Bundle.main.object(forInfoDictionaryKey: "SMAuthorizedClients") as? [String],
              let requirementString = clients.first,
              var token = self.auditToken(for: connection) else {
            return false
        }
        
        var requirement: SecRequirement?
        var client: SecCode?
        var staticCode: SecStaticCode?
        let tokenData = withUnsafeBytes(of: &token) { Data($0) } as CFData
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecRequirementCreateWithString(requirementString as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &client) == errSecSuccess, let client,
              SecCodeCheckValidity(client, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(client, [], &staticCode) == errSecSuccess, let staticCode,
              SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess else {
            return false
        }
        
        if #available(macOS 13, *) {
            connection.setCodeSigningRequirement(requirementString)
        }
        return true
    }
    
    private static func auditToken(for connection: NSXPCConnection) -> audit_token_t? {
        let raw = connection.value(forKey: "auditToken")
        var token = audit_token_t()
        if let value = raw as? NSValue {
            withUnsafeMutableBytes(of: &token) { value.getValue($0.baseAddress!, size: $0.count) }
            return token
        }
        if let data = raw as? Data, data.count == MemoryLayout<audit_token_t>.size {
            _ = withUnsafeMutableBytes(of: &token) { data.copyBytes(to: $0) }
            return token
        }
        return nil
    }
}
