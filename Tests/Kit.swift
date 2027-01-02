//
//  Kit.swift
//  Tests
//
//  Created by Serhiy Mytrovtsiy on 04/07/2026.
//  Using Swift 6.0.
//  Running on macOS 26.5.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import XCTest
import Cocoa

@testable import Kit

class KitTests: XCTestCase {
    func testRepeaterRestartRunsOutsideSchedulingQueue() {
        let queue = DispatchQueue(label: "test.repeater")
        let key = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: key, value: true)
        let updated = self.expectation(description: "Immediate refresh on restart")
        let timer = Repeater(seconds: 60) {
            XCTAssertNil(DispatchQueue.getSpecific(key: key))
            updated.fulfill()
        }
        
        queue.sync {
            timer.start()
            timer.reset(seconds: 60, restart: true)
        }
        self.wait(for: [updated], timeout: 2)
        timer.pause()
    }
    
    func testStoreSnapshotPreservesPreferencesUntilNextRead() {
        let store = Store()
        let key = UUID().uuidString
        defer { store.remove(key) }
        
        store.set(key: key, value: true)
        let settings = store.snapshot()
        store.set(key: key, value: false)
        
        XCTAssertTrue(settings.bool(key: key, defaultValue: false))
        XCTAssertFalse(store.snapshot().bool(key: key, defaultValue: true))
    }
    
    func testStoreConcurrentUpdates() {
        let store = Store()
        let prefix = UUID().uuidString
        let group = DispatchGroup()
        for i in 0..<8 {
            DispatchQueue.global().async(group: group) {
                let key = "\(prefix)_\(i)"
                defer { store.remove(key) }
                for value in 0..<100 {
                    store.set(key: key, value: value)
                    XCTAssertEqual(store.int(key: key, defaultValue: -1), value)
                    XCTAssertTrue(store.exist(key: key))
                    store.remove(key)
                    XCTAssertFalse(store.exist(key: key))
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
    }
    
    func testIsNewestVersion_release() throws {
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.0", latestVersion: "v2.11.0"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0", latestVersion: "v2.11.1"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.1", latestVersion: "v2.11.0"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0", latestVersion: "v2.12.0"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.12.0", latestVersion: "v2.11.5"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0", latestVersion: "v3.0.0"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v3.0.0", latestVersion: "v2.99.99"))
    }
    
    func testIsNewestVersion_beta() throws {
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.0-beta1", latestVersion: "v2.11.0-beta1"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.0-beta2", latestVersion: "v2.11.0-beta1"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0-beta1", latestVersion: "v2.11.0-beta2"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0-beta1", latestVersion: "v2.11.0"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.0-beta1", latestVersion: "v2.10.9"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v2.11.0", latestVersion: "v2.11.1-beta1"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v2.11.0-beta1", latestVersion: "v2.11.1-beta1"))
    }
    
    func testIsNewestVersion_malformed() throws {
        XCTAssertFalse(isNewestVersion(currentVersion: "v3", latestVersion: "v3.0.0"))
        XCTAssertTrue(isNewestVersion(currentVersion: "v3", latestVersion: "v3.0.1"))
        XCTAssertFalse(isNewestVersion(currentVersion: "v3.0", latestVersion: "v3.0.0"))
        XCTAssertFalse(isNewestVersion(currentVersion: "", latestVersion: ""))
    }
    
    func testProcessList_truncatedUTF8() throws {
        let arguments = ["42 龙猫云-官\\346\\226 12.5\n43 Usługa 10.0\n"]
        XCTAssertNil(process(path: "/usr/bin/printf", arguments: arguments))
        let output = processList(path: "/usr/bin/printf", arguments: arguments)
        XCTAssertEqual(output, "42 龙猫云-官\u{FFFD} 12.5\n43 Usługa 10.0\n")
    }
    
    func testProcessList_truncatedUTF8WithTimeout() throws {
        let arguments = ["龙猫云-官\\346\\226.42,100,200\nSafari.43,300,400\n"]
        XCTAssertNil(process(path: "/usr/bin/printf", arguments: arguments, timeout: 5))
        let output = processList(path: "/usr/bin/printf", arguments: arguments, timeout: 5)
        XCTAssertEqual(output, "龙猫云-官\u{FFFD}.42,100,200\nSafari.43,300,400\n")
    }
    
    func testProcess_emptyOutput() throws {
        XCTAssertNil(process(path: "/usr/bin/printf", arguments: [""]))
        XCTAssertNil(processList(path: "/usr/bin/printf", arguments: [""]))
        XCTAssertNil(process(path: "/usr/bin/printf", arguments: [""], timeout: 5))
        XCTAssertNil(processList(path: "/usr/bin/printf", arguments: [""], timeout: 5))
    }
    
    func testProcess_closesOutputPipes() throws {
        func pipeCount() -> Int {
            var info = stat()
            return (0..<getdtablesize()).count { fd in
                fstat(fd, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO
            }
        }
        
        let before = pipeCount()
        let iterations = 10
        for _ in 0..<iterations {
            XCTAssertEqual(process(path: "/usr/bin/printf", arguments: ["ok"]), "ok")
            XCTAssertNil(processList(path: "/usr/bin/printf", arguments: [""]))
            XCTAssertNil(process(path: "/nonexistent", arguments: []))
        }
        // Other readers in the test host can open pipes during the loop.
        XCTAssertLessThan(pipeCount() - before, iterations)
    }
    
    func testProcess_environment() throws {
        let environment = ["STATS_TEST": "Usługa"]
        XCTAssertEqual(process(path: "/usr/bin/printenv", arguments: ["STATS_TEST"], environment: environment, timeout: 5), "Usługa\n")
    }
    
    func testProcessList_timeout() throws {
        let arguments = ["-c", "printf partial && exec /bin/sleep 5"]
        XCTAssertNil(processList(path: "/bin/sh", arguments: arguments, timeout: 1))
    }
    
    @MainActor
    func testStepperInput_usesTypedValue() throws {
        var values: [Int] = []
        let input = StepperInput(50, callback: { values.append($0) })
        let field = try XCTUnwrap(input.arrangedSubviews.first as? NSTextField)
        let stepper = try XCTUnwrap(input.arrangedSubviews.compactMap { $0 as? NSStepper }.first)
        
        field.stringValue = "80"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        stepper.doubleValue += stepper.increment
        stepper.sendAction(stepper.action, to: stepper.target)
        
        XCTAssertEqual(field.stringValue, "81")
        XCTAssertEqual(values, [80, 81])
    }
    
    func testTextWidgetParseText_overlappingVariables() throws {
        XCTAssertEqual(TextWidget.parseText("$upload $upload.total").map { $0.value }, ["total", ""])
        XCTAssertEqual(TextWidget.parseText("$download $download.total").map { $0.value }, ["total", ""])
        XCTAssertEqual(TextWidget.parseText("$addr.public $addr.publicV6").map { $0.value }, ["publicV6", "public"])
        XCTAssertEqual(TextWidget.parseText("$wifi.channel $wifi.channelWidth").map { $0.value }, ["channelWidth", "channel"])
        XCTAssertEqual(TextWidget.parseText("$upload.total $upload").map { $0.value }, ["total", ""])
    }
    
    func testUnitsGetReadableSpeed_byte() throws {
        XCTAssertEqual(Units(bytes: 0).getReadableSpeed(base: .byte), "0 KB/s")
        XCTAssertEqual(Units(bytes: 999).getReadableSpeed(base: .byte), "0 KB/s")
        XCTAssertEqual(Units(bytes: 1_000).getReadableSpeed(base: .byte), "1 KB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte), "500 KB/s")
        XCTAssertEqual(Units(bytes: 2_500_000).getReadableSpeed(base: .byte), "2.5 MB/s")
        XCTAssertEqual(Units(bytes: 150_000_000).getReadableSpeed(base: .byte), "150 MB/s")
        XCTAssertEqual(Units(bytes: 2_000_000_000).getReadableSpeed(base: .byte), "2.0 GB/s")
        XCTAssertEqual(Units(bytes: 2_000_000_000_000).getReadableSpeed(base: .byte), "2.0 TB/s")
        XCTAssertEqual(Units(bytes: -5).getReadableSpeed(base: .byte), "0 KB/s")
    }
    
    func testUnitsGetReadableSpeed_bit() throws {
        XCTAssertEqual(Units(bytes: 100).getReadableSpeed(base: .bit), "0 Kb/s")
        XCTAssertEqual(Units(bytes: 50_000).getReadableSpeed(base: .bit), "400 Kb/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .bit), "4.0 Mb/s")
        XCTAssertEqual(Units(bytes: 200_000_000).getReadableSpeed(base: .bit), "1.6 Gb/s")
        XCTAssertEqual(Units(bytes: 200_000_000_000).getReadableSpeed(base: .bit), "1.6 Tb/s")
    }
    
    func testUnitsGetReadableSpeed_fixedUnit() throws {
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte, unit: "KB"), "500.00 KB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte, unit: "MB"), "0.50 MB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .bit, unit: "MB"), "4.00 Mb/s")
        XCTAssertEqual(Units(bytes: 1_250_000_000).getReadableSpeed(base: .byte, unit: "GB"), "1.25 GB/s")
        XCTAssertEqual(Units(bytes: 1_250_000_000_000).getReadableSpeed(base: .byte, unit: "TB"), "1.25 TB/s")
    }
    
    func testUnitsGetReadableSpeed_fixedUnitZero() throws {
        for unit in ["KB", "MB", "GB", "TB"] {
            for base in [DataSizeBase.byte, .bit] {
                XCTAssertEqual(Units(bytes: 0).getReadableSpeed(base: base, unit: unit, omitUnits: true), "0.00")
                XCTAssertEqual(Units(bytes: 1).getReadableSpeed(base: base, unit: unit, omitUnits: true), base == .bit && unit == "KB" ? "0.01" : "0.00")
            }
        }
    }
    
    func testUnitsGetReadableSpeed_fixedUnitPrecision() throws {
        XCTAssertEqual(Units(bytes: 4_900).getReadableSpeed(unit: "MB"), "0.00 MB/s")
        XCTAssertEqual(Units(bytes: 5_100).getReadableSpeed(unit: "MB"), "0.01 MB/s")
        XCTAssertEqual(Units(bytes: 10_000).getReadableSpeed(unit: "MB"), "0.01 MB/s")
        XCTAssertEqual(Units(bytes: 350_000).getReadableSpeed(unit: "MB"), "0.35 MB/s")
        XCTAssertEqual(Units(bytes: 1_260_000).getReadableSpeed(unit: "MB"), "1.26 MB/s")
        XCTAssertEqual(Units(bytes: 9_999_000).getReadableSpeed(unit: "MB"), "10.00 MB/s")
        XCTAssertEqual(Units(bytes: 12_340_000).getReadableSpeed(unit: "MB"), "12.34 MB/s")
        XCTAssertEqual(Units(bytes: 99_999_000).getReadableSpeed(unit: "MB"), "100.00 MB/s")
        XCTAssertEqual(Units(bytes: 123_450_000).getReadableSpeed(unit: "MB"), "123.45 MB/s")
        XCTAssertEqual(Units(bytes: 1_000_000_000).getReadableSpeed(unit: "KB"), "1000000.00 KB/s")
    }
}
