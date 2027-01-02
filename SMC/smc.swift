//
//  smc.swift
//  SMC
//
//  Created by Serhiy Mytrovtsiy on 25/05/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import IOKit

internal enum SMCDataType: String {
    case UI8 = "ui8 "
    case UI16 = "ui16"
    case UI32 = "ui32"
    case SP1E = "sp1e"
    case SP3C = "sp3c"
    case SP4B = "sp4b"
    case SP5A = "sp5a"
    case SPA5 = "spa5"
    case SP69 = "sp69"
    case SP78 = "sp78"
    case SP87 = "sp87"
    case SP96 = "sp96"
    case SPB4 = "spb4"
    case SPF0 = "spf0"
    case FLT = "flt "
    case FPE2 = "fpe2"
    case FP2E = "fp2e"
    case FDS = "{fds"
}

internal enum SMCKeys: UInt8 {
    case kernelIndex = 2
    case readBytes = 5
    case writeBytes = 6
    case readIndex = 8
    case readKeyInfo = 9
    case readPLimit = 11
    case readVers = 12
}

public enum FanMode: Int, Codable {
    case automatic = 0
    case forced = 1
    case auto3 = 3
    
    public var isAutomatic: Bool {
        self == .automatic || self == .auto3
    }
}

internal struct SMCKeyData_t {
    typealias SMCBytes_t = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8)
                            
    struct vers_t {
        var major: CUnsignedChar = 0
        var minor: CUnsignedChar = 0
        var build: CUnsignedChar = 0
        var reserved: CUnsignedChar = 0
        var release: CUnsignedShort = 0
    }
    
    struct LimitData_t {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }
    
    struct keyInfo_t {
        var dataSize: IOByteCount32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }
    
    var key: UInt32 = 0
    var vers = vers_t()
    var pLimitData = LimitData_t()
    var keyInfo = keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0))
}

internal struct SMCVal_t {
    var key: String
    var dataSize: UInt32 = 0
    var dataType: String = ""
    var bytes: [UInt8] = Array(repeating: 0, count: 32)
    
    init(_ key: String) {
        self.key = key
    }
}

extension FourCharCode {
    init(fromString str: String) {
        precondition(str.count == 4)
        
        self = str.utf8.reduce(0) { sum, character in
            return sum << 8 | UInt32(character)
        }
    }
    
    func toString() -> String {
        return String(describing: UnicodeScalar(self >> 24 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 16 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 8  & 0xff)!) +
               String(describing: UnicodeScalar(self       & 0xff)!)
    }
}

extension UInt16 {
    init(bytes: (UInt8, UInt8)) {
        self = UInt16(bytes.0) << 8 | UInt16(bytes.1)
    }
}

extension UInt32 {
    init(bytes: (UInt8, UInt8, UInt8, UInt8)) {
        self = UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
    }
}

extension Int {
    init(fromFPE2 bytes: (UInt8, UInt8)) {
        self = (Int(bytes.0) << 6) + (Int(bytes.1) >> 2)
    }
}

extension Float {
    init?(_ bytes: [UInt8]) {
        self = bytes.withUnsafeBytes {
            return $0.load(fromByteOffset: 0, as: Self.self)
        }
    }
    
    var bytes: [UInt8] {
        withUnsafeBytes(of: self, Array.init)
    }
}

public class SMC {
    public static let shared = SMC()
    private var conn: io_connect_t = 0
    private var _fanModeKeyIsLower: Bool?
    private let keyInfoLock = NSLock()
    private var keyInfoCache: [UInt32: SMCKeyData_t.keyInfo_t] = [:]
    
    public init() {
        var result: kern_return_t
        var iterator: io_iterator_t = 0
        let device: io_object_t
        
        let matchingDictionary: CFMutableDictionary = IOServiceMatching("AppleSMC")
        result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDictionary, &iterator)
        if result != kIOReturnSuccess {
            print("Error IOServiceGetMatchingServices(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
        
        device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        if device == 0 {
            print("Error IOIteratorNext(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
        
        result = IOServiceOpen(device, mach_task_self_, 0, &self.conn)
        IOObjectRelease(device)
        if result != kIOReturnSuccess {
            print("Error IOServiceOpen(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
    }
    
    deinit {
        let result = self.close()
        if result != kIOReturnSuccess {
            print("error close smc connection: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        }
    }
    
    public func close() -> kern_return_t {
        self.keyInfoLock.lock()
        defer { self.keyInfoLock.unlock() }
        self.keyInfoCache.removeAll()
        return IOServiceClose(self.conn)
    }
    
    public func getValue(_ key: String) -> Double? {
        var result: kern_return_t = 0
        var val: SMCVal_t = SMCVal_t(key)
        
        result = self.read(&val)
        if result == kIOReturnNotFound { return nil }
        if result != kIOReturnSuccess {
            print("Error read(\(key)): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return nil
        }
        
        if val.dataSize > 0 {
            if !val.bytes.contains(where: { $0 != 0 }) && val.key != "FS! " && val.key != "F0Md" && val.key != "F1Md" && val.key != "F0md" && val.key != "F1md" {
                return nil
            }
            
            switch val.dataType {
            case SMCDataType.UI8.rawValue:
                return Double(val.bytes[0])
            case SMCDataType.UI16.rawValue:
                return Double(UInt16(bytes: (val.bytes[0], val.bytes[1])))
            case SMCDataType.UI32.rawValue:
                return Double(UInt32(bytes: (val.bytes[0], val.bytes[1], val.bytes[2], val.bytes[3])))
            case SMCDataType.SP1E.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 16384)
            case SMCDataType.SP3C.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 4096)
            case SMCDataType.SP4B.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 2048)
            case SMCDataType.SP5A.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 1024)
            case SMCDataType.SP69.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 512)
            case SMCDataType.SP78.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 256)
            case SMCDataType.SP87.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 128)
            case SMCDataType.SP96.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 64)
            case SMCDataType.SPA5.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 32)
            case SMCDataType.SPB4.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 16)
            case SMCDataType.SPF0.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return intValue
            case SMCDataType.FLT.rawValue:
                let value: Float? = Float(val.bytes)
                if value != nil {
                    return Double(value!)
                }
                return nil
            case SMCDataType.FPE2.rawValue:
                return Double(Int(fromFPE2: (val.bytes[0], val.bytes[1])))
            default:
                return nil
            }
        }
        
        return nil
    }
    
    public func getStringValue(_ key: String) -> String? {
        var result: kern_return_t = 0
        var val: SMCVal_t = SMCVal_t(key)
        
        result = self.read(&val)
        if result == kIOReturnNotFound { return nil }
        if result != kIOReturnSuccess {
            print("Error read(\(key)): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return nil
        }
        
        if val.dataSize > 0 {
            if !val.bytes.contains(where: { $0 != 0 }) {
                return nil
            }
            
            switch val.dataType {
            case SMCDataType.FDS.rawValue:
                let c1  = String(UnicodeScalar(val.bytes[4]))
                let c2  = String(UnicodeScalar(val.bytes[5]))
                let c3  = String(UnicodeScalar(val.bytes[6]))
                let c4  = String(UnicodeScalar(val.bytes[7]))
                let c5  = String(UnicodeScalar(val.bytes[8]))
                let c6  = String(UnicodeScalar(val.bytes[9]))
                let c7  = String(UnicodeScalar(val.bytes[10]))
                let c8  = String(UnicodeScalar(val.bytes[11]))
                let c9  = String(UnicodeScalar(val.bytes[12]))
                let c10 = String(UnicodeScalar(val.bytes[13]))
                let c11 = String(UnicodeScalar(val.bytes[14]))
                let c12 = String(UnicodeScalar(val.bytes[15]))
                
                return (c1 + c2 + c3 + c4 + c5 + c6 + c7 + c8 + c9 + c10 + c11 + c12).trimmingCharacters(in: .whitespaces)
            default:
                print("unsupported data type \(val.dataType) for key: \(key)")
                return nil
            }
        }
        
        return nil
    }
    
    public func getAllKeys() -> [String] {
        var list: [String] = []
        
        let keysNum: Double? = self.getValue("#KEY")
        if keysNum == nil {
            print("ERROR no keys count found")
            return list
        }
        
        var result: kern_return_t = 0
        var input: SMCKeyData_t = SMCKeyData_t()
        var output: SMCKeyData_t = SMCKeyData_t()
        
        for i in 0..<Int(keysNum!) {
            input = SMCKeyData_t()
            output = SMCKeyData_t()
            
            input.data8 = SMCKeys.readIndex.rawValue
            input.data32 = UInt32(i)
            
            result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
            if result != kIOReturnSuccess || output.result != 0 {
                continue
            }
            
            list.append(output.key.toString())
        }
        
        return list
    }
    
    public func write(_ key: String, _ newValue: Int) -> kern_return_t {
        guard (0...16383).contains(newValue) else { return kIOReturnBadArgument }
        var value = SMCVal_t(key)
        value.dataSize = 2
        value.bytes = [UInt8(newValue >> 6), UInt8((newValue << 2) ^ ((newValue >> 6) << 8)), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                       UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                       UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                       UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                       UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                       UInt8(0), UInt8(0)]
                       
        return self.write(value)
    }
    
    // MARK: - fans
    
    public func fanModeKey(_ id: Int) -> String {
        #if arch(arm64)
        if self._fanModeKeyIsLower == nil {
            var probe = SMCVal_t("F0md")
            self._fanModeKeyIsLower = self.read(&probe) == kIOReturnSuccess && probe.dataSize > 0
        }
        return self._fanModeKeyIsLower! ? "F\(id)md" : "F\(id)Md"
        #else
        return "F\(id)Md"
        #endif
    }
    
    public func getFanMode(_ id: Int) -> FanMode? {
        guard (0...9).contains(id) else { return nil }
        var value = SMCVal_t(self.fanModeKey(id))
        let result = self.read(&value)
        
        #if !arch(arm64)
        if result == kIOReturnNotFound {
            guard let mask = self.getValue("FS! "), let bits = UInt16(exactly: mask) else { return nil }
            return bits & (1 << id) == 0 ? .automatic : .forced
        }
        #endif
        
        guard result == kIOReturnSuccess, value.dataSize == 1, let mode = FanMode(rawValue: Int(value.bytes[0])) else { return nil }
        return mode.isAutomatic ? .automatic : mode
    }
    
    func fansAreAutomatic() -> Bool {
        var count = SMCVal_t("FNum")
        guard self.read(&count) == kIOReturnSuccess, count.dataSize == 1, count.bytes[0] <= 10 else { return false }
        if count.bytes[0] == 0 { return true }
        
        #if arch(arm64)
        var test = SMCVal_t("Ftst")
        let result = self.read(&test)
        if result != kIOReturnNotFound {
            guard result == kIOReturnSuccess, test.dataSize > 0, test.bytes[0] == 0 else { return false }
        }
        #else
        var mask = SMCVal_t("FS! ")
        let result = self.read(&mask)
        if result != kIOReturnNotFound {
            guard result == kIOReturnSuccess, mask.dataSize == 2, mask.bytes[0] == 0, mask.bytes[1] == 0 else { return false }
        }
        #endif
        
        for id in 0..<Int(count.bytes[0]) {
            var mode = SMCVal_t(self.fanModeKey(id))
            let status = self.read(&mode)
            #if !arch(arm64)
            if status == kIOReturnNotFound && result == kIOReturnSuccess { continue }
            #endif
            guard status == kIOReturnSuccess, mode.dataSize > 0, FanMode(rawValue: Int(mode.bytes[0]))?.isAutomatic == true else { return false }
        }
        return true
    }
    
    @discardableResult
    public func setFanMode(_ id: Int, mode: FanMode) -> Bool {
        guard (0...9).contains(id) else {
            print("Error: invalid fan id \(id)")
            return false
        }
        #if arch(arm64)
        if mode == .forced {
            if !self.unlockFanControl(fanId: id) { return false }
        } else {
            let modeKey = self.fanModeKey(id)
            let targetKey = "F\(id)Tg"
            
            if self.getValue(modeKey) != nil {
                var modeVal = SMCVal_t(modeKey)
                let readResult = self.read(&modeVal)
                guard readResult == kIOReturnSuccess else {
                    print(self.smcError("read", key: modeKey, result: readResult))
                    return false
                }
                if modeVal.bytes[0] != 0 {
                    modeVal.bytes[0] = 0
                    if !self.writeWithRetry(modeVal) { return false }
                }
            }
            
            var targetValue = SMCVal_t(targetKey)
            let result = self.read(&targetValue)
            guard result == kIOReturnSuccess else {
                print(self.smcError("read", key: targetKey, result: result))
                return false
            }
            
            let bytes = Float(0).bytes
            targetValue.bytes[0] = bytes[0]
            targetValue.bytes[1] = bytes[1]
            targetValue.bytes[2] = bytes[2]
            targetValue.bytes[3] = bytes[3]
            
            if !self.writeWithRetry(targetValue) { return false }
        }
        #else
        // Intel
        if self.getValue("F\(id)Md") != nil {
            var result: kern_return_t = 0
            var value = SMCVal_t("F\(id)Md")
            
            result = self.read(&value)
            if result != kIOReturnSuccess {
                print("Error read fan mode: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
                return false
            }
            
            value.bytes = [UInt8(mode.rawValue), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                                   UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                                   UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                                   UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                                   UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                                   UInt8(0), UInt8(0)]
                                   
            result = self.write(value)
            if result != kIOReturnSuccess {
                print("Error write: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
                return false
            }
        }
        
        var result: kern_return_t = 0
        var value = SMCVal_t("FS! ")
        
        result = self.read(&value)
        if result != kIOReturnSuccess {
            print("Error read fan mode: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return false
        }
        
        let fansMode = UInt16(bytes: (value.bytes[0], value.bytes[1]))
        let fanBit = UInt16(1) << id
        let newMode = mode.isAutomatic ? fansMode & ~fanBit : fansMode | fanBit
        if fansMode == newMode { return true }
        value.bytes[0] = UInt8(newMode >> 8)
        value.bytes[1] = UInt8(newMode & 0xff)
        
        result = self.write(value)
        if result != kIOReturnSuccess {
            print("Error write: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return false
        }
        #endif
        return true
    }
    
    @discardableResult
    public func setFanSpeed(_ id: Int, speed: Int) -> Bool {
        guard (0...9).contains(id), speed >= 0 else {
            print("Error: invalid fan id or speed")
            return false
        }
        if let maxSpeed = self.getValue("F\(id)Mx"),
           speed > Int(maxSpeed) {
            return self.setFanSpeed(id, speed: Int(maxSpeed))
        }
        
        #if arch(arm64)
        var modeVal = SMCVal_t(self.fanModeKey(id))
        let modeResult = self.read(&modeVal)
        guard modeResult == kIOReturnSuccess else {
            print("Error read fan mode: " + (String(cString: mach_error_string(modeResult), encoding: String.Encoding.ascii) ?? "unknown error"))
            return false
        }
        if modeVal.bytes[0] != 1 {
            if !self.unlockFanControl(fanId: id) { return false }
        }
        #endif
        
        var result: kern_return_t = 0
        var value = SMCVal_t("F\(id)Tg")
        
        result = self.read(&value)
        if result != kIOReturnSuccess {
            print("Error read fan value: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return false
        }
        
        if value.dataType == "flt " {
            let bytes = Float(speed).bytes
            value.bytes[0] = bytes[0]
            value.bytes[1] = bytes[1]
            value.bytes[2] = bytes[2]
            value.bytes[3] = bytes[3]
        } else if value.dataType == "fpe2" {
            guard speed <= 16383 else {
                print("Error: fan speed exceeds fpe2 range")
                return false
            }
            value.bytes[0] = UInt8(speed >> 6)
            value.bytes[1] = UInt8((speed << 2) ^ ((speed >> 6) << 8))
            value.bytes[2] = UInt8(0)
            value.bytes[3] = UInt8(0)
        } else {
            print("Error: unsupported fan target type \(value.dataType)")
            return false
        }
        
        #if arch(arm64)
        if !self.writeWithRetry(value) {
            return false
        }
        #else
        result = self.write(value)
        if result != kIOReturnSuccess {
            print("Error write: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return false
        }
        #endif
        return true
    }
    
    // MARK: - Apple Silicon Fan Control
    
    #if arch(arm64)
    /// Format SMC error for logging with context
    private func smcError(_ operation: String, key: String, result: kern_return_t) -> String {
        let errorDesc = String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"
        return "[\(key)] \(operation) failed: \(errorDesc) (0x\(String(result, radix: 16)))"
    }
    
    private func writeWithRetry(_ value: SMCVal_t, maxAttempts: Int = 10, delayMicros: UInt32 = 50_000) -> Bool {
        let mutableValue = value
        var lastResult: kern_return_t = kIOReturnSuccess
        for attempt in 0..<maxAttempts {
            lastResult = self.write(mutableValue)
            if lastResult == kIOReturnSuccess {
                return true
            }
            if attempt < maxAttempts - 1 {
                usleep(delayMicros)
            }
        }
        print(self.smcError("write", key: value.key, result: lastResult))
        return false
    }
    
    private func unlockFanControl(fanId: Int) -> Bool {
        // Try direct mode write first (works on M5+ without Ftst)
        let modeKey = self.fanModeKey(fanId)
        var modeVal = SMCVal_t(modeKey)
        let modeRead = self.read(&modeVal)
        guard modeRead == kIOReturnSuccess else {
            print(self.smcError("read", key: modeKey, result: modeRead))
            return false
        }
        modeVal.bytes[0] = 1
        if self.write(modeVal) == kIOReturnSuccess {
            return true
        }
        
        // Direct failed; try Ftst unlock (M1-M4)
        var ftstVal = SMCVal_t("Ftst")
        let ftstResult = self.read(&ftstVal)
        guard ftstResult == kIOReturnSuccess, ftstVal.dataSize > 0 else {
            return false
        }
        
        if ftstVal.bytes[0] == 1 {
            return self.retryModeWrite(fanId: fanId, maxAttempts: 20)
        }
        
        ftstVal.bytes[0] = 1
        if !self.writeWithRetry(ftstVal, maxAttempts: 100) {
            return false
        }
        
        // Wait for thermalmonitord to yield control
        usleep(3_000_000)
        
        return self.retryModeWrite(fanId: fanId, maxAttempts: 300)
    }
    
    private func retryModeWrite(fanId: Int, maxAttempts: Int) -> Bool {
        let modeKey = self.fanModeKey(fanId)
        var modeVal = SMCVal_t(modeKey)
        let result = self.read(&modeVal)
        guard result == kIOReturnSuccess else {
            print(self.smcError("read", key: modeKey, result: result))
            return false
        }
        modeVal.bytes[0] = 1
        return self.writeWithRetry(modeVal, maxAttempts: maxAttempts, delayMicros: 100_000)
    }
    
    public func resetFanControl() -> Bool {
        var value = SMCVal_t("Ftst")
        let result = self.read(&value)
        if result == kIOReturnSuccess && value.dataSize > 0 {
            if value.bytes[0] == 0 { return true }
            value.bytes[0] = 0
            return self.writeWithRetry(value)
        }
        
        // Ftst absent (M5+): reset fan modes directly
        guard let count = self.getValue("FNum") else { return false }
        var success = true
        for i in 0..<Int(count) {
            let modeKey = self.fanModeKey(i)
            var modeVal = SMCVal_t(modeKey)
            let readResult = self.read(&modeVal)
            guard readResult == kIOReturnSuccess else {
                success = false
                continue
            }
            if modeVal.bytes[0] == 0 { continue }
            modeVal.bytes[0] = 0
            if !self.writeWithRetry(modeVal) { success = false }
        }
        return success
    }
    
    #endif
    
    // MARK: - internal functions
    
    private func read(_ value: UnsafeMutablePointer<SMCVal_t>) -> kern_return_t {
        guard value.pointee.key.count == 4, value.pointee.key.utf8.count == 4 else { return kIOReturnBadArgument }
        self.keyInfoLock.lock()
        defer { self.keyInfoLock.unlock() }
        
        var result: kern_return_t = 0
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        
        input.key = FourCharCode(fromString: value.pointee.key)
        let keyInfo: SMCKeyData_t.keyInfo_t
        var cacheable = true
        if let cached = self.keyInfoCache[input.key] {
            keyInfo = cached
        } else {
            input.data8 = SMCKeys.readKeyInfo.rawValue
            result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
            if result != kIOReturnSuccess {
                return result
            }
            // SMC reports an unavailable key as 0x84 during sensor probing.
            if output.result == 0x84 { return kIOReturnNotFound }
            if output.result != 0 { return kIOReturnError }
            keyInfo = output.keyInfo
            cacheable = output.result == 0 && keyInfo.dataSize > 0 && keyInfo.dataSize <= value.pointee.bytes.count && keyInfo.dataType != 0
        }
        
        value.pointee.dataSize = UInt32(keyInfo.dataSize)
        value.pointee.dataType = keyInfo.dataType.toString()
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = SMCKeys.readBytes.rawValue
        
        result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result == kIOReturnSuccess && output.result == 0 && cacheable {
            self.keyInfoCache[input.key] = keyInfo
        } else {
            self.keyInfoCache.removeValue(forKey: input.key)
        }
        if result != kIOReturnSuccess {
            return result
        }
        if output.result == 0x84 { return kIOReturnNotFound }
        if output.result != 0 { return kIOReturnError }
        
        memcpy(&value.pointee.bytes, &output.bytes, min(Int(value.pointee.dataSize), value.pointee.bytes.count))
        
        return kIOReturnSuccess
    }
    
    private func write(_ value: SMCVal_t) -> kern_return_t {
        guard value.key.count == 4, value.key.utf8.count == 4 else { return kIOReturnBadArgument }
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        
        input.key = FourCharCode(fromString: value.key)
        input.data8 = SMCKeys.writeBytes.rawValue
        input.keyInfo.dataSize = IOByteCount32(value.dataSize)
        input.bytes = (value.bytes[0], value.bytes[1], value.bytes[2], value.bytes[3], value.bytes[4], value.bytes[5],
                       value.bytes[6], value.bytes[7], value.bytes[8], value.bytes[9], value.bytes[10], value.bytes[11],
                       value.bytes[12], value.bytes[13], value.bytes[14], value.bytes[15], value.bytes[16], value.bytes[17],
                       value.bytes[18], value.bytes[19], value.bytes[20], value.bytes[21], value.bytes[22], value.bytes[23],
                       value.bytes[24], value.bytes[25], value.bytes[26], value.bytes[27], value.bytes[28], value.bytes[29],
                       value.bytes[30], value.bytes[31])
                       
        let result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result != kIOReturnSuccess {
            return result
        }
        
        // IOKit can return kIOReturnSuccess but SMC firmware may still reject the write.
        // Check SMC-level result code (0x00 = success, non-zero = error)
        if output.result != 0x00 {
            return kIOReturnError
        }
        
        return kIOReturnSuccess
    }
    
    private func call(_ index: UInt8, input: inout SMCKeyData_t, output: inout SMCKeyData_t) -> kern_return_t {
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        
        return IOConnectCallStructMethod(self.conn, UInt32(index), &input, inputSize, &output, &outputSize)
    }
}
