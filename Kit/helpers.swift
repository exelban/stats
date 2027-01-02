//
//  helpers.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 29/09/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//
// swiftlint:disable file_length

import Cocoa
import Carbon
import ServiceManagement
import UserNotifications
import WebKit
import Metal
import IOKit.pwr_mgt
import WidgetKit

public let machHostPort: mach_port_t = mach_host_self()

public struct LaunchAtLogin {
    private static let id = "\(Bundle.main.bundleIdentifier!).LaunchAtLogin"
    
    public static var isEnabled: Bool {
        get {
            if #available(macOS 13, *) {
                return isEnabledNext
            } else {
                return isEnabledLegacy
            }
        }
        set {
            if #available(macOS 13, *) {
                isEnabledNext = newValue
            } else {
                isEnabledLegacy = newValue
            }
        }
    }
    
    private static var isEnabledLegacy: Bool {
        get {
            guard let jobs = (LaunchAtLogin.self as DeprecationWarningWorkaround.Type).jobsDict else {
                return false
            }
            let job = jobs.first { $0["Label"] as! String == id }
            return job?["OnDemand"] as? Bool ?? false
        }
        set {
            SMLoginItemSetEnabled(id as CFString, newValue)
        }
    }
    
    @available(macOS 13, *)
    private static var isEnabledNext: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    if SMAppService.mainApp.status == .enabled {
                        try? SMAppService.mainApp.unregister()
                    }
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                print("failed to \(newValue ? "enable" : "disable") launch at login: \(error.localizedDescription)")
            }
        }
    }
    
    public static func migrate() {
        guard #available(macOS 13, *), !Store.shared.exist(key: "LaunchAtLoginNext") else {
            return
        }
        
        Store.shared.set(key: "LaunchAtLoginNext", value: true)
        isEnabledNext = isEnabledLegacy
        isEnabledLegacy = false
        try? SMAppService.loginItem(identifier: id).unregister()
    }
}

private protocol DeprecationWarningWorkaround {
    static var jobsDict: [[String: AnyObject]]? { get }
}

extension LaunchAtLogin: DeprecationWarningWorkaround {
    @available(*, deprecated)
    static var jobsDict: [[String: AnyObject]]? {
        SMCopyAllJobDictionaries(kSMDomainUserLaunchd)?.takeRetainedValue() as? [[String: AnyObject]]
    }
}

public protocol KeyValue_p {
    var key: String { get }
    var value: String { get }
}

public struct KeyValue_t: KeyValue_p, Codable {
    public let key: String
    public let value: String
    public let additional: Any?
    
    private enum CodingKeys: String, CodingKey {
        case key, value
    }
    
    public init(key: String, value: String, additional: Any? = nil) {
        self.key = key
        self.value = value
        self.additional = additional
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try container.decode(String.self, forKey: .key)
        self.value = try container.decode(String.self, forKey: .value)
        self.additional = nil
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.key, forKey: .key)
        try container.encode(self.value, forKey: .value)
    }
}

public struct Units {
    public let bytes: Int64
    
    public init(bytes: Int64) {
        self.bytes = bytes
    }
    
    public var kilobytes: Double {
        return Double(self.bytes) / 1_000
    }
    public var megabytes: Double {
        return self.kilobytes / 1_000
    }
    public var gigabytes: Double {
        return self.megabytes / 1_000
    }
    public var terabytes: Double {
        return self.gigabytes / 1_000
    }
    
    public func getReadableTuple(base: DataSizeBase = .byte, unit: String = NetworkSpeedUnitAuto) -> (String, String) {
        let stringBase = base == .byte ? "B" : "b"
        let multiplier: Double = base == .byte ? 1 : 8
        
        if let fixedUnit = networkSpeedSizeUnit(from: unit), let speedPrefix = networkSpeedPrefix(from: unit) {
            let value = self.toUnit(fixedUnit) * multiplier
            return (self.formatSpeedValue(value), "\(speedPrefix)\(stringBase)/s")
        }
        
        let value: Double = Double(self.bytes) * multiplier
        switch value {
        case ..<1_000:
            return ("0", "K\(stringBase)/s")
        case 1_000..<1_000_000:
            return (String(format: "%.0f", value/1_000), "K\(stringBase)/s")
        case 1_000_000..<100_000_000:
            return (String(format: "%.1f", value/1_000_000), "M\(stringBase)/s")
        case 100_000_000..<1_000_000_000:
            return (String(format: "%.0f", value/1_000_000), "M\(stringBase)/s")
        case 1_000_000_000..<1_000_000_000_000:
            return (String(format: "%.1f", value/1_000_000_000), "G\(stringBase)/s")
        default:
            return (String(format: "%.1f", value/1_000_000_000_000), "T\(stringBase)/s")
        }
    }
    
    public func getReadableSpeed(base: DataSizeBase = .byte, unit: String = NetworkSpeedUnitAuto, omitUnits: Bool = false) -> String {
        let readable = self.getReadableTuple(base: base, unit: unit)
        return omitUnits ? readable.0 : "\(readable.0) \(readable.1)"
    }
    
    public func getReadableMemory(style: ByteCountFormatter.CountStyle = .file) -> String {
        return FormatterCache.shared.readableMemory(Int64(self.bytes), style: style)
    }
    
    public func toUnit(_ unit: SizeUnit) -> Double {
        switch unit {
        case .KB: return self.kilobytes
        case .MB: return self.megabytes
        case .GB: return self.gigabytes
        case .TB: return self.terabytes
        default: return Double(self.bytes)
        }
    }
    
    private func formatSpeedValue(_ value: Double) -> String {
        return FormatterCache.shared.decimal(value, fractionDigits: 2) ?? String(format: "%.2f", value)
    }
}

public struct DiskSize {
    public let value: Int64
    
    public init(_ size: Int64) {
        self.value = size
    }
    
    public var kilobytes: Double {
        return Double(self.value) / 1_000
    }
    public var megabytes: Double {
        return self.kilobytes / 1_000
    }
    public var gigabytes: Double {
        return self.megabytes / 1_000
    }
    public var terabytes: Double {
        return self.gigabytes / 1_000
    }
    
    public func getReadableMemory() -> String {
        switch self.value {
        case 0..<1_000:
            return "0 KB"
        case 1_000..<(1_000 * 1_000):
            return String(format: "%.0f KB", self.kilobytes)
        case 1_000..<(1_000 * 1_000 * 1_000):
            return String(format: "%.0f MB", self.megabytes)
        case 1_000..<(1_000 * 1_000 * 1_000 * 1_000):
            return String(format: "%.1f GB", self.gigabytes)
        case (1_000 * 1_000 * 1_000 * 1_000)...Int64.max:
            return String(format: "%.1f TB", self.terabytes)
        default:
            return String(format: "%.0f KB", self.kilobytes)
        }
    }
}

public class LabelField: NSTextField {
    public init(frame: NSRect = NSRect.zero, _ label: String = "", size: CGFloat = 12) {
        super.init(frame: frame)
        
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.wantsLayer = true
        self.backgroundColor = .clear
        self.canDrawSubviewsIntoLayer = true
        
        self.stringValue = label
        self.textColor = .secondaryLabelColor
        self.alignment = .natural
        self.font = NSFont.systemFont(ofSize: size, weight: .regular)
        
        self.cell?.truncatesLastVisibleLine = true
        self.cell?.usesSingleLineMode = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public class ValueField: NSTextField {
    public init(frame: NSRect = NSRect.zero, _ value: String = "", size: CGFloat = 13) {
        super.init(frame: frame)
        
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.wantsLayer = true
        self.backgroundColor = .clear
        self.canDrawSubviewsIntoLayer = true
        
        self.stringValue = value
        self.textColor = .textColor
        self.alignment = .trailing
        self.font = NSFont.systemFont(ofSize: size, weight: .medium)
        
        self.cell?.usesSingleLineMode = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public class StatusBadgeView: NSStackView {
    private var status: Bool?
    private let ok: String
    private let notOk: String
    private let minimumWidth: CGFloat
    private let labelField: NSTextField = LabelField("")
    
    public override var intrinsicContentSize: CGSize {
        return CGSize(width: max(self.minimumWidth, self.labelField.intrinsicContentSize.width + 8), height: self.bounds.height)
    }
    
    private var color: CGColor {
        if let status {
            return status ? NSColor.systemGreen.cgColor : NSColor.systemRed.cgColor
        }
        return NSColor.secondaryLabelColor.cgColor
    }
    private var label: String {
        if let status {
            return status ? localizedString(self.ok) : localizedString(self.notOk)
        }
        return ""
    }
    
    public init(frame: NSRect = NSRect(origin: .zero, size: NSSize(width: 50, height: 14)), _ status: Bool? = nil, ok: String = "Up", notOk: String = "Down") {
        self.status = status
        self.ok = ok
        self.notOk = notOk
        self.minimumWidth = frame.width
        
        super.init(frame: frame)
        
        self.orientation = .horizontal
        self.distribution = .fill
        self.spacing = 0
        self.wantsLayer = true
        self.layer?.cornerRadius = 4
        self.layer?.backgroundColor = self.color
        
        self.labelField.autoresizingMask = [.width, .height]
        self.labelField.alignment = .center
        self.labelField.textColor = .white
        self.labelField.stringValue = self.label
        self.labelField.font = NSFont.systemFont(ofSize: 11, weight: .light)
        
        self.addArrangedSubview(self.labelField)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setStatus(_ value: Bool?) {
        guard self.status != value else { return }
        self.status = value
        self.labelField.stringValue = self.label
        self.invalidateIntrinsicContentSize()
        self.layer?.backgroundColor = self.color
    }
}

public var isRTL: Bool {
    NSApp.userInterfaceLayoutDirection == .rightToLeft
}

public extension NSTextAlignment {
    static var trailing: NSTextAlignment {
        isRTL ? .left : .right
    }
}

public extension NSBezierPath {
    func addArrow(start: CGPoint, end: CGPoint, pointerLineLength: CGFloat, arrowAngle: CGFloat) {
        self.move(to: start)
        self.line(to: end)
        
        let startEndAngle = atan((end.y - start.y) / (end.x - start.x)) + ((end.x - start.x) < 0 ? CGFloat(Double.pi) : 0)
        let arrowLine1 = CGPoint(
            x: end.x + pointerLineLength * cos(CGFloat(Double.pi) - startEndAngle + arrowAngle),
            y: end.y - pointerLineLength * sin(CGFloat(Double.pi) - startEndAngle + arrowAngle)
        )
        let arrowLine2 = CGPoint(
            x: end.x + pointerLineLength * cos(CGFloat(Double.pi) - startEndAngle - arrowAngle),
            y: end.y - pointerLineLength * sin(CGFloat(Double.pi) - startEndAngle - arrowAngle)
        )
        
        self.line(to: arrowLine1)
        self.move(to: end)
        self.line(to: arrowLine2)
    }
}

public func separatorView(_ title: String, origin: NSPoint = NSPoint(x: 0, y: 0), width: CGFloat = 0, rightInset: CGFloat = 0) -> NSView {
    let view: NSView = NSView(frame: NSRect(x: origin.x, y: origin.y, width: width, height: 30))
    view.heightAnchor.constraint(equalToConstant: view.bounds.height).isActive = true
    
    let labelView = NSTextField(labelWithString: title)
    labelView.translatesAutoresizingMaskIntoConstraints = false
    labelView.alignment = .center
    labelView.font = .systemFont(ofSize: 11)
    labelView.textColor = .secondaryLabelColor
    labelView.alphaValue = 0.65
    labelView.setContentHuggingPriority(.required, for: .horizontal)
    labelView.setContentCompressionResistancePriority(.required, for: .horizontal)
    
    let leftLine = NSBox()
    leftLine.translatesAutoresizingMaskIntoConstraints = false
    leftLine.boxType = .separator
    
    let rightLine = NSBox()
    rightLine.translatesAutoresizingMaskIntoConstraints = false
    rightLine.boxType = .separator
    
    view.addSubview(leftLine)
    view.addSubview(labelView)
    view.addSubview(rightLine)
    
    let gap: CGFloat = 8
    NSLayoutConstraint.activate([
        labelView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        labelView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        
        leftLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        leftLine.trailingAnchor.constraint(equalTo: labelView.leadingAnchor, constant: -gap),
        leftLine.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        leftLine.heightAnchor.constraint(equalToConstant: 1),
        
        rightLine.leadingAnchor.constraint(equalTo: labelView.trailingAnchor, constant: gap),
        rightLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -rightInset),
        rightLine.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        rightLine.heightAnchor.constraint(equalToConstant: 1)
    ])
    
    return view
}

public func popupRow(_ view: NSView? = nil, title: String, value: String, multiline: Bool = false) -> (LabelField, ValueField, NSView) {
    let lines: CGFloat = CGFloat(multiline ? value.filter { $0 == "\n" }.count + 1 : 1)
    let width = view?.frame.width ?? 0
    let height = multiline ? ((lines*16) + (22-16)): 22
    
    let rowView: NSView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    
    let labelWidth = title.widthOfString(usingFont: .systemFont(ofSize: 12, weight: .regular)) + 4
    let labelView: LabelField = LabelField(frame: NSRect(x: isRTL ? width - labelWidth : 0, y: ((22-16)/2) + ((lines-1)*16), width: labelWidth, height: 16), title)
    let valueView: ValueField = ValueField(frame: NSRect(x: isRTL ? 0 : labelWidth, y: (22-16)/2, width: rowView.frame.width - labelWidth, height: multiline ? 16*lines : 16), value)
    
    if multiline {
        valueView.cell?.usesSingleLineMode = false
    }
    
    rowView.addSubview(labelView)
    rowView.addSubview(valueView)
    
    if let view = view as? NSStackView {
        rowView.heightAnchor.constraint(equalToConstant: rowView.bounds.height).isActive = true
        view.addArrangedSubview(rowView)
    } else if let view {
        view.addSubview(rowView)
    }
    
    return (labelView, valueView, rowView)
}

public func portalRow(_ v: NSStackView, title: String, value: String = "", isSelectable: Bool = false) -> (LabelField, ValueField, NSStackView) {
    let view: NSStackView = NSStackView()
    view.orientation = .horizontal
    view.distribution = .fillProportionally
    view.spacing = 1
    
    let labelView: LabelField = LabelField(title)
    labelView.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    
    let valueView: ValueField = ValueField(value)
    valueView.isSelectable = isSelectable
    valueView.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    
    view.addArrangedSubview(labelView)
    view.addArrangedSubview(NSView())
    view.addArrangedSubview(valueView)
    
    v.addArrangedSubview(view)
    
    view.widthAnchor.constraint(equalTo: v.widthAnchor).isActive = true
    
    return (labelView, valueView, view)
}

public func popupWithColorRow(_ view: NSView, color: NSColor, title: String, value: String) -> (ColorBlock, LabelField, ValueField) {
    let rowView: NSView = NSView(frame: NSRect(x: 0, y: 0, width: view.frame.width, height: 22))
    
    let width = rowView.frame.width
    let colorView: ColorBlock = ColorBlock(frame: NSRect(x: isRTL ? width - 13 : 3, y: 6, width: 10, height: 10), color: color)
    let labelWidth = min(180, title.widthOfString(usingFont: .systemFont(ofSize: 13, weight: .regular)) + 5)
    let labelView: LabelField = LabelField(frame: NSRect(x: isRTL ? width - 18 - labelWidth : 18, y: (22-16)/2, width: labelWidth, height: 16), title)
    let valueView: ValueField = ValueField(frame: NSRect(x: isRTL ? 0 : 18 + labelWidth, y: (22-16)/2, width: width - labelWidth - 18, height: 16), value)
    
    rowView.addSubview(colorView)
    rowView.addSubview(labelView)
    rowView.addSubview(valueView)
    
    if let view = view as? NSStackView {
        rowView.heightAnchor.constraint(equalToConstant: rowView.bounds.height).isActive = true
        view.addArrangedSubview(rowView)
    } else {
        view.addSubview(rowView)
    }
    
    return (colorView, labelView, valueView)
}

public func portalWithColorRow(_ v: NSStackView, color: NSColor, title: String) -> (NSView, ValueField) {
    let view: NSStackView = NSStackView()
    view.orientation = .horizontal
    view.distribution = .fillProportionally
    view.spacing = 1
    
    let colorView: ColorBlock = ColorBlock(frame: NSRect(x: 3, y: 6, width: 10, height: 10), color: color)
    
    let labelView: LabelField = LabelField(title)
    labelView.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    
    let valueView: ValueField = ValueField()
    valueView.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    
    view.addArrangedSubview(colorView)
    view.addArrangedSubview(labelView)
    view.addArrangedSubview(NSView())
    view.addArrangedSubview(valueView)
    
    v.addArrangedSubview(view)
    
    view.widthAnchor.constraint(equalTo: v.widthAnchor).isActive = true
    
    return (colorView, valueView)
}

public class PreviewHistoryControl: NSSegmentedControl {
    private let key: String
    private let readerKey: String
    private let callback: (PreviewHistory?) -> Void
    private var history: PreviewHistory?
    
    public init(_ module: ModuleType, reader: AnyClass, callback: @escaping (PreviewHistory?) -> Void) {
        self.key = "\(module.stringValue)_previewRange"
        self.readerKey = "\(module.stringValue)@\(readerName(reader))"
        self.callback = callback
        
        super.init(frame: .zero)
        
        let range = Store.shared.int(key: self.key, defaultValue: 0)
        self.segmentCount = PreviewRanges.count
        self.trackingMode = .selectOne
        for (i, item) in PreviewRanges.enumerated() {
            self.setLabel(localizedString(item.value), forSegment: i)
            self.setTag(Int(item.key) ?? 0, forSegment: i)
        }
        if !self.selectSegment(withTag: range) { self.selectedSegment = 0 }
        self.controlSize = .small
        self.target = self
        self.action = #selector(self.changeRange)
        self.setContentHuggingPriority(.required, for: .horizontal)
        self.setAccessibilityLabel(localizedString("Chart history"))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.updateHistory()
    }
    
    @objc private func changeRange() {
        Store.shared.set(key: self.key, value: self.selectedTag())
        self.history = nil
        self.updateHistory()
        if self.history == nil { self.callback(nil) }
    }
    
    public func updateHistory(refresh: Bool = false) {
        let hours = self.selectedTag()
        guard hours > 0, self.window != nil, !self.isHiddenOrHasHiddenAncestor else { return }
        
        let now = Date()
        var history = PreviewHistory(hours: hours, now: now)
        if self.history?.start == history.start {
            if refresh { self.callback(self.history) }
            return
        }
        if self.history == nil { self.callback(history) }
        self.history = history
        DB.shared.loadHistory(key: self.readerKey, from: history.start, to: now) { [weak self] buckets in
            guard let self, self.history?.start == history.start else { return }
            history.buckets = buckets
            self.history = history
            self.callback(history)
        }
    }
}

public func previewBadgeRow(_ view: NSStackView?, title: String, status: Bool? = nil, ok: String = "Up", notOk: String = "Down") -> StatusBadgeView {
    let row: NSStackView = NSStackView(frame: NSRect.zero)
    row.heightAnchor.constraint(equalToConstant: 22).isActive = true
    row.orientation = .horizontal
    row.distribution = .fill
    row.spacing = 1
    
    let labelView: LabelField = LabelField(title)
    labelView.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    
    let badgeView = StatusBadgeView(status, ok: ok, notOk: notOk)
    
    row.addArrangedSubview(labelView)
    row.addArrangedSubview(NSView())
    row.addArrangedSubview(badgeView)
    
    if let view {
        view.addArrangedSubview(row)
    }
    
    return badgeView
}

public func previewRow(_ view: NSStackView?, space: Bool = true, color: NSColor? = nil, title: String = "", value: String = "") -> ValueField {
    let row: NSStackView = NSStackView(frame: NSRect.zero)
    row.heightAnchor.constraint(equalToConstant: 22).isActive = true
    row.orientation = .horizontal
    row.distribution = .fill
    row.spacing = 1
    
    if let color {
        let colorView: NSView = NSView()
        colorView.widthAnchor.constraint(equalToConstant: 10).isActive = true
        colorView.heightAnchor.constraint(equalToConstant: 10).isActive = true
        colorView.wantsLayer = true
        colorView.layer?.backgroundColor = color.cgColor
        colorView.layer?.cornerRadius = 2
        
        row.addArrangedSubview(colorView)
    }
    
    let labelView: LabelField = LabelField(title)
    labelView.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    let valueView: ValueField = ValueField(value)
    valueView.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    
    row.addArrangedSubview(labelView)
    if space {
        row.addArrangedSubview(NSView())
    }
    row.addArrangedSubview(valueView)
    
    if let view {
        view.addArrangedSubview(row)
    }
    
    return valueView
}

public extension Array where Element: Hashable {
    func difference(from other: [Element]) -> [Element] {
        let thisSet = Set(self)
        let otherSet = Set(other)
        return Array(thisSet.symmetricDifference(otherSet))
    }
}

public func toggleNSControlState(_ control: NSControl?, state: NSControl.StateValue) {
    if let checkbox = control as? NSSwitch {
        checkbox.state = state
    }
}

public func syncShell(_ args: String) -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", args]
    let pipe = Pipe()
    
    task.standardOutput = pipe
    do {
        try task.run()
    } catch let err {
        error("syncShell: \(err.localizedDescription)")
        return ""
    }
    task.waitUntilExit()
    
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: data, encoding: .utf8) ?? ""
    
    return output
}

public func isNewestVersion(currentVersion: String, latestVersion: String) -> Bool {
    let current = Version(currentVersion)
    let latest = Version(latestVersion)
    if current.beta == nil && latest.beta != nil { return false }
    if latest.number != current.number { return latest.number > current.number }
    
    guard let currentBeta = current.beta else { return false }
    guard let latestBeta = latest.beta else { return true }
    return latestBeta > currentBeta
}

public func showNotification(title: String, subtitle: String? = nil, userInfo: [AnyHashable: Any] = [:], delegate: UNUserNotificationCenterDelegate? = nil) -> String {
    let id = UUID().uuidString
    
    let content = UNMutableNotificationContent()
    content.title = title
    if let value = subtitle {
        content.subtitle = value
    }
    content.userInfo = userInfo
    content.sound = UNNotificationSound.default
    
    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    let center = UNUserNotificationCenter.current()
    center.delegate = delegate
    
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    center.add(request) { (error: Error?) in
        if let err = error {
            print(err)
        }
    }
    
    return id
}

public func removeNotification(_ id: String) {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [id])
}

public struct TopProcess: Codable, Process_p {
    public var pid: Int
    public var name: String
    public var usage: Double
    public var icon: NSImage {
        get { ProcessIconCache.shared.icon(for: self.pid) }
    }
    
    public init(pid: Int, name: String, usage: Double) {
        self.pid = pid
        self.name = name
        self.usage = usage
    }
}

public func fetchIOService(_ name: String) -> [NSDictionary]? {
    var iterator: io_iterator_t = io_iterator_t()
    var obj: io_registry_entry_t = 1
    var list: [NSDictionary] = []
    
    let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator)
    if result != kIOReturnSuccess {
        print("Error IOServiceGetMatchingServices(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        return nil
    }
    
    while obj != 0 {
        obj = IOIteratorNext(iterator)
        if let props = getIOProperties(obj) {
            list.append(props)
        }
        IOObjectRelease(obj)
    }
    IOObjectRelease(iterator)
    
    return list.isEmpty ? nil : list
}

public func getIOProperties(_ entry: io_registry_entry_t) -> NSDictionary? {
    var properties: Unmanaged<CFMutableDictionary>? = nil
    
    if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) != kIOReturnSuccess {
        return nil
    }
    
    defer {
        properties?.release()
    }
    
    return properties?.takeUnretainedValue()
}

internal func getIOName(_ entry: io_registry_entry_t) -> String? {
    let pointer = UnsafeMutablePointer<io_name_t>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    
    let result = IORegistryEntryGetName(entry, pointer)
    if result != kIOReturnSuccess {
        print("Error IORegistryEntryGetName(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        return nil
    }
    
    return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
}

internal func convertCFDataToArr(_ data: CFData, _ isM4OrLater: Bool = false) -> [Int32] {
    let length = CFDataGetLength(data)
    var bytes = [UInt8](repeating: 0, count: length)
    CFDataGetBytes(data, CFRange(location: 0, length: length), &bytes)
    
    var multiplier: UInt32 = 1000 * 1000
    if isM4OrLater {
        multiplier = 1000
    }
    
    var arr: [Int32] = []
    var chunks = stride(from: 0, to: bytes.count, by: 8).map { Array(bytes[$0..<min($0 + 8, bytes.count)])}
    for chunk in chunks {
        let v = UInt32(chunk[0]) | UInt32(chunk[1]) << 8 | UInt32(chunk[2]) << 16 | UInt32(chunk[3]) << 24
        arr.append(Int32(v / multiplier))
    }
    bytes.removeAll()
    chunks.removeAll()
    
    return arr
}

public class ColorView: NSView {
    public var inactiveColor: NSColor = NSColor.lightGray.withAlphaComponent(0.75)
    
    private var color: NSColor
    private var state: Bool
    
    public init(frame: NSRect = NSRect.zero, color: NSColor, state: Bool = false, radius: CGFloat = 2) {
        self.color = color
        self.state = state
        
        super.init(frame: frame)
        
        self.wantsLayer = true
        self.layer?.backgroundColor = (state ? self.color : self.inactiveColor).cgColor
        self.layer?.cornerRadius = radius
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setState(_ newState: Bool) {
        if newState != self.state {
            self.layer?.backgroundColor = (newState ? self.color : self.inactiveColor).cgColor
            self.state = newState
        }
    }
    
    public func setColor(_ newColor: NSColor) {
        guard self.color != newColor else { return }
        self.color = newColor
        self.layer?.backgroundColor = newColor.cgColor
    }
}

public func localizedString(_ key: String, _ params: String..., comment: String = "") -> String {
    var string = NSLocalizedString(key, comment: comment)
    if !params.isEmpty {
        for (index, param) in params.enumerated() {
            string = string.replacingOccurrences(of: "%\(index)", with: param)
        }
    }
    return string
}

public extension UnitTemperature {
    private static let systemLock = NSLock()
    private static var systemCache: UnitTemperature? = nil
    private static let localeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
        UnitTemperature.systemLock.lock()
        UnitTemperature.systemCache = nil
        UnitTemperature.systemLock.unlock()
    }
    
    static var system: UnitTemperature {
        _ = self.localeObserver
        self.systemLock.lock()
        defer { self.systemLock.unlock() }
        if let cached = self.systemCache {
            return cached
        }
        let measureFormatter = MeasurementFormatter()
        let measurement = Measurement(value: 0, unit: UnitTemperature.celsius)
        let unit: UnitTemperature = measureFormatter.string(from: measurement).hasSuffix("C") ? .celsius : .fahrenheit
        self.systemCache = unit
        return unit
    }
    
    static var current: UnitTemperature {
        let stringUnit: String = Store.shared.string(key: "temperature_units", defaultValue: "system")
        var unit = UnitTemperature.system
        if stringUnit != "system" {
            if let value = TemperatureUnits.first(where: { $0.key == stringUnit }), let temperatureUnit = value.additional as? UnitTemperature {
                unit = temperatureUnit
            }
        }
        return unit
    }
}

public func temperature(_ value: Double, defaultUnit: UnitTemperature = UnitTemperature.celsius, fractionDigits: Int = 0, unit: UnitTemperature = .current) -> String {
    var measurement = Measurement(value: value, unit: defaultUnit)
    measurement.convert(to: unit)
    
    return FormatterCache.shared.temperature(measurement, fractionDigits: fractionDigits)
}

public func sysctlByName(_ name: String) -> Int64 {
    var num: Int64 = 0
    var size = MemoryLayout<Int64>.size
    
    if sysctlbyname(name, &num, &size, nil, 0) != 0 {
        print(POSIXError.Code(rawValue: errno).map { POSIXError($0) } ?? CocoaError(.fileReadUnknown))
    }
    
    return num
}

internal class WidgetLabelView: NSView {
    private var title: String
    
    internal init(_ title: String, height: CGFloat) {
        self.title = title
        
        super.init(frame: NSRect(
            x: 0,
            y: 0,
            width: 6,
            height: height
        ))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let stringAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 7, weight: .regular),
            NSAttributedString.Key.foregroundColor: NSColor.textColor,
            NSAttributedString.Key.paragraphStyle: style
        ]
        
        let title = String(self.title.prefix(3)).uppercased().reversed()
        let letterHeight = self.frame.height / 3
        let letterWidth: CGFloat = self.frame.height / CGFloat(title.count)
        
        var yMargin: CGFloat = 0
        for char in title {
            let rect = CGRect(x: 0, y: yMargin, width: letterWidth, height: letterHeight-1)
            let str = NSAttributedString.init(string: "\(char)", attributes: stringAttributes)
            str.draw(with: rect)
            yMargin += letterHeight
        }
    }
}

public func process(path: String, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval? = nil) -> String? {
    guard let data = processData(path: path, arguments: arguments, environment: environment, timeout: timeout) else { return nil }
    return String(data: data, encoding: .utf8)
}

public func processList(path: String, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval? = nil) -> String? {
    guard let data = processData(path: path, arguments: arguments, environment: environment, timeout: timeout) else { return nil }
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: data, as: UTF8.self)
}

private func processData(path: String, arguments: [String], environment: [String: String]?, timeout: TimeInterval?) -> Data? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = arguments
    if let environment {
        task.environment = environment
    }
    
    let outputPipe = Pipe()
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = outputPipe
    task.standardError = FileHandle.nullDevice
    
    let exited = DispatchSemaphore(value: 0)
    if timeout != nil {
        task.terminationHandler = { _ in exited.signal() }
    }
    
    do {
        try task.run()
    } catch let err {
        outputPipe.fileHandleForReading.closeFile()
        outputPipe.fileHandleForWriting.closeFile()
        debug("\(path): \(err.localizedDescription)")
        return nil
    }
    
    func readOutput() -> Data? {
        defer { outputPipe.fileHandleForReading.closeFile() }
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        return data.isEmpty ? nil : data
    }
    
    guard let timeout else { return readOutput() }
    
    var outputData: Data?
    let drain = DispatchSemaphore(value: 0)
    DispatchQueue.global().async(execute: DispatchWorkItem {
        outputData = readOutput()
        drain.signal()
    })
    
    var timedOut = false
    if exited.wait(timeout: .now() + timeout) == .timedOut {
        timedOut = true
        task.terminate()
        if exited.wait(timeout: .now() + 2) == .timedOut {
            kill(task.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 2)
        }
    }
    
    guard drain.wait(timeout: .now() + 2) == .success else {
        error("\(path) did not exit within \(Int(timeout))s and could not be killed")
        return nil
    }
    
    if timedOut {
        error("\(path) did not exit within \(Int(timeout))s, terminated")
        return nil
    }
    
    return outputData
}

public class SettingsContainerView: NSStackView {
    public init() {
        super.init(frame: NSRect.zero)
        self.translatesAutoresizingMaskIntoConstraints = false
        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public enum SMCHelperInstallState {
    case enabled
    case requiresApproval
    case failed
}

public class SMCHelper {
    public static let shared = SMCHelper()
    
    private let id: String = "eu.exelban.Stats.SMC.Helper"
    private let plistName: String = "eu.exelban.Stats.SMC.Helper.plist"
    
    public var isInstalled: Bool {
        if #available(macOS 13, *) {
            return SMAppService.daemon(plistName: self.plistName).status == .enabled
        }
        return self.legacyIsInstalled
    }
    
    public var requiresApproval: Bool {
        if #available(macOS 13, *) {
            return SMAppService.daemon(plistName: self.plistName).status == .requiresApproval
        }
        return false
    }
    
    public func openLoginItems() {
        if #available(macOS 13, *) {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
    
    private var legacyIsInstalled: Bool {
        syncShell("ls /Library/PrivilegedHelperTools/").contains(self.id)
    }
    
    private var connection: NSXPCConnection? = nil
    private var migrating = false
    
    public func setFanSpeed(_ id: Int, speed: Int) {
        guard !self.migrating, let helper = self.helper(nil) else { return }
        helper.setFanSpeed(id: id, value: speed) { result in
            if let result, !result.isEmpty {
                NSLog("set fan speed: \(result)")
            }
        }
    }
    
    public func setFanMode(_ id: Int, mode: Int, completion: ((Bool) -> Void)? = nil) {
        guard !self.migrating else {
            completion?(false)
            return
        }
        guard let helper = self.helper(completion) else { return }
        helper.setFanMode(id: id, mode: mode) { result in
            if let result, !result.isEmpty {
                NSLog("set fan mode: \(result)")
            }
            completion?(result != nil)
        }
    }
    
    public func resetFanControl() {
        guard let helper = self.helper(nil) else { return }
        helper.resetFanControl { _ in }
    }
    
    public func isActive() -> Bool {
        return self.connection != nil
    }
    
    public func checkForUpdate() {
        if #available(macOS 13, *) {
            guard self.cleanupLegacyInstall() else { return }
            let status = SMAppService.daemon(plistName: self.plistName).status
            guard status == .enabled else {
                print("SMC helper update check skipped: service status \(status.rawValue) for \(Bundle.main.bundleURL.path)")
                return
            }
        }
        
        let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/eu.exelban.Stats.SMC.Helper")
        guard let helperBundleInfo = CFBundleCopyInfoDictionaryForURL(helperURL as CFURL) as? [String: Any],
              let helperVersion = helperBundleInfo["CFBundleShortVersionString"] as? String else {
            print("SMC helper update check skipped: cannot read bundled helper version at \(helperURL.path)")
            return
        }
        guard let helper = self.helper(nil) else {
            print("SMC helper update check skipped: helper proxy unavailable")
            return
        }
        
        helper.version { installedHelperVersion in
            guard installedHelperVersion != helperVersion else { return }
            print("new version of SMC helper is detected (\(installedHelperVersion) -> \(helperVersion)), going to update...")
            DispatchQueue.main.async {
                self.reinstall(from: installedHelperVersion)
            }
        }
    }
    
    private func reinstall(from version: String) {
        guard !self.migrating else { return }
        self.migrating = true
        
        let replace: (Bool) -> Void = { ready in
            guard ready else {
                self.migrating = false
                return
            }
            self.install { state in
                self.migrating = false
                if case .enabled = state {
                    print("the new version of SMC helper was successfully installed")
                } else {
                    print("error when installing a new version of the SMC helper")
                    NotificationCenter.default.post(name: .fanHelperState, object: nil, userInfo: ["state": false])
                }
            }
        }
        
        guard version.compare("1.3.0", options: .numeric) == .orderedAscending else {
            self.uninstall(silent: true, completion: replace)
            return
        }
        
        self.prepareForMigration { ready in
            guard ready else {
                replace(false)
                return
            }
            if #available(macOS 13, *) {
                self.unregister(silent: true, completion: replace)
            } else {
                self.connection?.invalidate()
                self.connection = nil
                replace(true)
            }
        }
    }
    
    private func prepareForMigration(completion: @escaping (Bool) -> Void) {
        // Older helpers may have no SMC tool configured. Verify hardware state before giving up the connection.
        if SMC.shared.fansAreAutomatic() {
            completion(true)
            return
        }
        
        self.restoreFanModes { restored in
            guard restored, SMC.shared.fansAreAutomatic() else {
                self.migrationFailed()
                completion(false)
                return
            }
            completion(true)
        }
    }
    
    private func migrationFailed() {
        showAlert(localizedString("Could not confirm automatic fan control"),
                  localizedString("Reopen Stats to retry the fan helper update."), .warning)
    }
    
    public func install(completion: @escaping (_ state: SMCHelperInstallState) -> Void) {
        if #available(macOS 13, *) {
            guard self.cleanupLegacyInstall() else {
                completion(.failed)
                return
            }
            let service = SMAppService.daemon(plistName: self.plistName)
            if service.status == .enabled {
                completion(.enabled)
                return
            }
            
            do {
                try service.register()
            } catch {
                print("failed to register SMC helper daemon: \(error.localizedDescription)")
                if service.status == .requiresApproval {
                    print("SMC helper requires approval in System Settings > Login Items")
                    completion(.requiresApproval)
                    return
                }
                print("resetting and retrying")
                try? service.unregister()
                do {
                    try service.register()
                } catch {
                    print("failed to register SMC helper daemon after reset: \(error.localizedDescription)")
                    if service.status == .requiresApproval {
                        print("SMC helper requires approval in System Settings > Login Items")
                        completion(.requiresApproval)
                        return
                    }
                    completion(.failed)
                    return
                }
            }
            
            switch service.status {
            case .enabled:
                completion(.enabled)
            case .requiresApproval:
                print("SMC helper requires approval in System Settings > Login Items")
                completion(.requiresApproval)
            default:
                completion(.failed)
            }
            
            return
        }
        
        self.installLegacy(completion: completion)
    }
    
    @available(macOS 13, *)
    private func cleanupLegacyInstall() -> Bool {
        guard self.legacyIsInstalled else { return true }
        guard SMC.shared.fansAreAutomatic() else {
            self.migrationFailed()
            return false
        }
        guard let helper = self.helper(nil) else { return false }
        print("legacy SMC helper detected, removing it before registering the SMAppService daemon")
        helper.uninstall()
        self.connection?.invalidate()
        self.connection = nil
        return true
    }
    
    private func installLegacy(completion: @escaping (_ state: SMCHelperInstallState) -> Void) {
        var authRef: AuthorizationRef?
        var authStatus = AuthorizationCreate(nil, nil, [.preAuthorize], &authRef)
        
        guard authStatus == errAuthorizationSuccess else {
            print("Unable to get a valid empty authorization reference to load Helper daemon")
            completion(.failed)
            return
        }
        
        let authItem = kSMRightBlessPrivilegedHelper.withCString { authorizationString in
            AuthorizationItem(name: authorizationString, valueLength: 0, value: nil, flags: 0)
        }
        
        let pointer = UnsafeMutablePointer<AuthorizationItem>.allocate(capacity: 1)
        pointer.initialize(to: authItem)
        
        defer {
            pointer.deinitialize(count: 1)
            pointer.deallocate()
        }
        
        var authRights = AuthorizationRights(count: 1, items: pointer)
        
        let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
        authStatus = AuthorizationCreate(&authRights, nil, flags, &authRef)
        
        guard authStatus == errAuthorizationSuccess else {
            print("Unable to get a valid loading authorization reference to load Helper daemon")
            completion(.failed)
            return
        }
        
        var error: Unmanaged<CFError>?
        if SMJobBless(kSMDomainSystemLaunchd, "eu.exelban.Stats.SMC.Helper" as CFString, authRef, &error) == false {
            let blessError = error!.takeRetainedValue() as Error
            print("Error while installing the Helper: \(blessError.localizedDescription)")
            completion(.failed)
            return
        }
        
        AuthorizationFree(authRef!, [])
        completion(.enabled)
    }
    
    private func helperConnection() -> NSXPCConnection? {
        guard self.connection == nil else {
            return self.connection
        }
        
        let connection = NSXPCConnection(machServiceName: "eu.exelban.Stats.SMC.Helper", options: .privileged)
        connection.exportedObject = self
        connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.invalidationHandler = { [weak self, weak connection] in
            OperationQueue.main.addOperation { [weak self, weak connection] in
                guard let connection, self?.connection === connection else { return }
                self?.connection = nil
            }
        }
        
        self.connection = connection
        self.connection?.resume()
        
        return self.connection
    }
    
    private func helper(_ completion: ((Bool) -> Void)?) -> HelperProtocol? {
        guard let helper = self.helperConnection() else {
            completion?(false)
            return nil
        }
        guard let service = helper.remoteObjectProxyWithErrorHandler({ error in
            print(error)
            completion?(false)
        }) as? HelperProtocol else {
            completion?(false)
            return nil
        }
        
        return service
    }
    
    private func restoreFanModes(completion: @escaping (Bool) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.restoreFanModes(completion: completion) }
            return
        }
        guard let count = SMC.shared.getValue("FNum"), count > 0 else {
            completion(true)
            return
        }
        let ids = Array(0..<Int(count))
        var pending = Set(ids)
        var success = true
        let finish: (Int, Bool) -> Void = { id, restored in
            DispatchQueue.main.async {
                // An XPC error and a late reply must count as only one result.
                guard pending.remove(id) != nil else { return }
                success = success && restored
                if pending.isEmpty { completion(success) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard !pending.isEmpty else { return }
            pending.removeAll()
            completion(false)
        }
        for id in ids {
            guard let helper = self.helper({ connected in
                if !connected { finish(id, false) }
            }) else { continue }
            helper.setFanMode(id: id, mode: FanMode.automatic.rawValue) { result in
                finish(id, result != nil)
            }
        }
    }
    
    public func uninstall(silent: Bool = false, completion: @escaping (Bool) -> Void = { _ in }) {
        self.uninstall(confirmRemoval: { false }, silent: silent, completion: completion)
    }
    
    public func uninstall(confirmRemoval: @escaping () -> Bool, silent: Bool = false, completion: @escaping (Bool) -> Void = { _ in }) {
        self.restoreFanModes { restored in
            guard restored || confirmRemoval() else {
                print("failed to restore fan modes; SMC helper was not removed")
                completion(false)
                return
            }
            if #available(macOS 13, *) {
                self.unregister(silent: silent, completion: completion)
                return
            }
            guard let helper = self.helper(nil) else {
                completion(false)
                return
            }
            helper.uninstall()
            if !silent {
                NotificationCenter.default.post(name: .fanHelperState, object: nil, userInfo: ["state": false])
            }
            completion(true)
        }
    }
    
    @available(macOS 13, *)
    private func unregister(silent: Bool, completion: @escaping (Bool) -> Void) {
        SMAppService.daemon(plistName: self.plistName).unregister { error in
            DispatchQueue.main.async {
                if let error {
                    print("failed to unregister SMC helper daemon: \(error.localizedDescription)")
                    completion(false)
                    return
                }
                self.connection?.invalidate()
                self.connection = nil
                if !silent {
                    NotificationCenter.default.post(name: .fanHelperState, object: nil, userInfo: ["state": false])
                }
                completion(true)
            }
        }
    }
}

internal func grayscaleImage(_ image: NSImage) -> NSImage? {
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(ceil(image.size.width * scale)),
        pixelsHigh: Int(ceil(image.size.height * scale)),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        return nil
    }
    bitmap.size = image.size
    
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(bitmap.pixelsWide) / image.size.width, y: CGFloat(bitmap.pixelsHigh) / image.size.height)
    image.draw(in: NSRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    
    guard let grayscale = bitmap.converting(to: .genericGray, renderingIntent: .default) else {
        return nil
    }
    grayscale.size = image.size
    let greyImage = NSImage(size: image.size)
    greyImage.addRepresentation(grayscale)
    
    return greyImage
}

public class ViewCopy: CALayer {
    public init(_ view: NSView) {
        super.init()
        
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        
        self.frame = view.frame
        self.contents = bitmap.cgImage
    }
    
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public class EmptyView: NSStackView {
    public init(height: CGFloat = 120, isHidden: Bool = false, msg: String) {
        super.init(frame: NSRect())
        
        if height != 0 {
            self.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        
        self.translatesAutoresizingMaskIntoConstraints = true
        self.orientation = .vertical
        self.distribution = .fillEqually
        self.isHidden = isHidden
        self.identifier = NSUserInterfaceItemIdentifier(rawValue: "emptyView")
        
        let textView: NSTextView = NSTextView()
        if height != 0 {
            textView.heightAnchor.constraint(equalToConstant: ((height)/2)+6).isActive = true
        }
        textView.alignment = .center
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.string = msg
        
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(textView)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

internal func saveNSStatusItemPosition(id: String) {
    guard let position = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position \(id)") as? NSNumber else { return }
    Store.shared.set(key: "NSStatusItem Restore Position \(id)", value: position.intValue)
}
internal func restoreNSStatusItemPosition(id: String) {
    let prevPosition = Store.shared.int(key: "NSStatusItem Restore Position \(id)", defaultValue: -1)
    if prevPosition != -1 {
        Store.shared.set(key: "NSStatusItem Preferred Position \(id)", value: prevPosition)
        Store.shared.remove("NSStatusItem Restore Position \(id)")
    }
}

public class AppIcon: NSImageView {
    public static let size: CGSize = CGSize(width: 16, height: 16)
    
    public init() {
        super.init(frame: NSRect(x: 0, y: 3, width: AppIcon.size.width, height: AppIcon.size.height))
        
        self.image = NSImage(named: NSImage.Name("MenuBarIcon"))
        self.imageScaling = .scaleProportionallyDown
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public func controlState(_ sender: NSControl) -> Bool {
    let state: NSControl.StateValue = sender is NSSwitch ? (sender as! NSSwitch).state : .off
    return state == .on
}

public enum IconScale {
    case small, medium, large, xlarge
}

public func iconFromSymbol(name: String, scale: IconScale) -> NSImage {
    let config: NSImage.SymbolConfiguration
    switch scale {
    case .small:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .small)
    case .medium:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .medium)
    case .large:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .large)
    case .xlarge:
        config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular, scale: .large)
    }
    if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil), let icon = symbol.withSymbolConfiguration(config) {
        return icon
    }
    return NSImage()
}

public func showAlert(_ message: String, _ information: String? = nil, _ style: NSAlert.Style = .informational) {
    let show = {
        let alert = NSAlert()
        alert.messageText = message
        if let information = information {
            alert.informativeText = information
        }
        alert.addButton(withTitle: "OK")
        alert.alertStyle = style
        alert.runModal()
    }
    if Thread.isMainThread {
        show()
    } else {
        DispatchQueue.main.async(execute: show)
    }
}

var isDarkMode: Bool {
    switch NSAppearance.currentDrawing().name {
    case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
        return true
    default:
        return false
    }
}

public class PreferencesSection: NSStackView {
    private let container: NSStackView = NSStackView()
    private var subtitleField: NSTextField?
    
    public init(title: String = "", subtitle: String = "", accessory: NSView? = nil, id: String? = nil, _ components: [NSView] = []) {
        super.init(frame: .zero)
        
        self.orientation = .vertical
        self.setHuggingPriority(.required, for: .horizontal)
        self.spacing = 0
        if let id {
            self.identifier = NSUserInterfaceItemIdentifier(id)
        }
        
        if !title.isEmpty || !subtitle.isEmpty || accessory != nil {
            self.addHeader(title: title, subtitle: subtitle, accessory: accessory)
        }
        
        self.container.orientation = .vertical
        self.container.setHuggingPriority(.required, for: .horizontal)
        self.container.wantsLayer = true
        self.container.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.025).cgColor
        self.container.layer?.cornerRadius = Constants.Settings.margin
        self.container.edgeInsets = NSEdgeInsets(
            top: Constants.Settings.margin/1.25,
            left: Constants.Settings.margin,
            bottom: Constants.Settings.margin/1.25,
            right: Constants.Settings.margin
        )
        self.container.spacing = Constants.Settings.margin/1.25
        self.addArrangedSubview(self.container)
        
        for item in components {
            self.add(item)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func updateLayer() {
        self.container.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.025).cgColor
    }
    
    private func addHeader(title: String, subtitle: String, accessory: NSView?) {
        let view = NSStackView()
        view.heightAnchor.constraint(equalToConstant: 26).isActive = true
        
        let space = NSView()
        space.widthAnchor.constraint(equalToConstant: 4).isActive = true
        
        let firstField: NSTextField = TextView()
        firstField.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        firstField.stringValue = title
        
        let secondField: NSTextField = TextView()
        secondField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        secondField.textColor = .placeholderTextColor
        secondField.stringValue = subtitle
        self.subtitleField = secondField
        
        view.addArrangedSubview(space)
        view.addArrangedSubview(firstField)
        view.addArrangedSubview(NSView())
        view.addArrangedSubview(secondField)
        if let accessory {
            view.addArrangedSubview(accessory)
        }
        
        self.addArrangedSubview(view)
    }
    
    public func setSubtitle(_ value: String) {
        self.subtitleField?.stringValue = value
    }
    
    public func add(_ view: NSView) {
        if !self.container.subviews.isEmpty {
            self.container.addArrangedSubview(PreferencesSeparator())
        }
        self.container.addArrangedSubview(view)
    }
    
    public func delete(_ id: String) {
        let views = self.container.subviews
        views.enumerated().forEach { (i, v) in
            guard v.identifier?.rawValue == id else { return }
            if self.container.subviews.indices.contains(i-1) {
                let prev = self.container.subviews[i-1]
                if prev.identifier?.rawValue == "PreferencesSeparator" {
                    prev.removeFromSuperview()
                }
            }
            v.removeFromSuperview()
        }
    }
    
    public func contains(_ id: String) -> Bool {
        self.container.subviews.contains(where: { $0.identifier?.rawValue == id })
    }
    
    public func setRowVisibility(_ at: Int, newState: Bool) {
        if at == 0 {
            self.container.subviews[0].isHidden = !newState
            if self.container.subviews.count > 1 {
                self.container.subviews[1].isHidden = !newState
            }
            return
        }
        for i in self.container.subviews.indices where i/2 == at && Double(i).remainder(dividingBy: 2) == 0 {
            self.container.subviews[i-1].isHidden = !newState
            self.container.subviews[i].isHidden = !newState
        }
    }
    public func setRowVisibility(_ id: String, newState: Bool) {
        guard let at = self.container.subviews.firstIndex(where: { $0.identifier?.rawValue == id }) else { return }
        self.setRowVisibility(at/2, newState: newState)
    }
    public func setRowVisibility(_ row: PreferencesRow, newState: Bool) {
        guard let at = self.container.subviews.firstIndex(where: { $0 == row }) else { return }
        self.setRowVisibility(at/2, newState: newState)
    }
    
    public func findRow(_ id: String) -> PreferencesRow? {
        let rows: [PreferencesRow] = self.container.subviews.filter({ $0 is PreferencesRow }).compactMap({ $0 as? PreferencesRow })
        return rows.first(where: { $0.identifier?.rawValue == id })
    }
}

private class PreferencesSeparator: NSView {
    public init() {
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
        self.heightAnchor.constraint(equalToConstant: 1).isActive = true
        self.identifier = NSUserInterfaceItemIdentifier("PreferencesSeparator")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func updateLayer() {
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
    }
}

public class PreferencesRow: NSStackView {
    private var helpCallback: (() -> Void)?
    
    public init(_ title: String? = nil, _ description: String? = nil, id: String? = nil, component: NSView, help: (() -> Void)? = nil) {
        self.helpCallback = help
        
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.distribution = .fill
        self.alignment = .centerY
        self.edgeInsets = NSEdgeInsets(top: Constants.Settings.margin/2, left: 0, bottom: (Constants.Settings.margin/2) - 1, right: 0)
        self.spacing = 0
        if let id {
            self.identifier = NSUserInterfaceItemIdentifier(id)
        }
        
        self.addArrangedSubview(self.text(title, description))
        if help != nil {
            let helpBtn = NSButton()
            helpBtn.bezelStyle = .helpButton
            helpBtn.controlSize = .small
            helpBtn.title = ""
            helpBtn.action = #selector(self.help)
            helpBtn.target = self
            let space = NSView()
            space.widthAnchor.constraint(equalToConstant: 5).isActive = true
            self.addArrangedSubview(space)
            self.addArrangedSubview(helpBtn)
        }
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(component)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func replaceComponent(with view: NSView) {
        self.subviews.removeLast()
        self.addArrangedSubview(view)
    }
    
    fileprivate func text(_ title: String? = nil, _ description: String? = nil) -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.spacing = 0
        
        if let title {
            let field: NSTextField = TextView()
            field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            field.stringValue = title
            view.addArrangedSubview(field)
        }
        
        if let description {
            let field: NSTextField = TextView()
            field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            field.textColor = .secondaryLabelColor
            field.stringValue = description
            view.addArrangedSubview(field)
            view.addArrangedSubview(NSView())
            view.alignment = .leading
        }
        
        return view
    }
    
    @objc private func help() {
        self.helpCallback?()
    }
}

public func restartApp(_ sender: Any, afterDelay seconds: TimeInterval = 0.5) -> Never {
    let task = Process()
    task.launchPath = "/bin/sh"
    task.arguments = ["-c", "sleep \(seconds); open \"$1\"", "stats-restart", Bundle.main.bundlePath]
    task.launch()
    NSApp.terminate(sender)
    exit(0)
}

public class StepperInput: NSStackView, NSTextFieldDelegate, PreferencesSwitchWith_p {
    private var callback: ((Int) -> Void)
    private var unitCallback: ((KeyValue_p) -> Void)
    
    private let valueView: NSTextField = NSTextField()
    private let stepperView: NSStepper = NSStepper()
    private var symbolView: NSTextField? = nil
    private var unitsView: NSPopUpButton? = nil
    
    private let range: NSRange?
    private var units: [KeyValue_p]? = nil
    
    private var _isEnabled: Bool = true
    public var isEnabled: Bool {
        get { self._isEnabled }
        set {
            self.valueView.isEnabled = newValue
            self.stepperView.isEnabled = newValue
            self.symbolView?.isEnabled = newValue
            self.unitsView?.isEnabled = newValue
            self._isEnabled = newValue
        }
    }
    
    public init(
        _ value: Int,
        range: NSRange = NSRange(location: 1, length: 99),
        unit: String = "%",
        visibileUnit: Bool = true,
        units: [KeyValue_p]? = nil,
        callback: @escaping (Int) -> Void = {_ in },
        unitCallback: @escaping (KeyValue_p) -> Void = {_ in }
    ) {
        self.range = range
        self.callback = callback
        self.unitCallback = unitCallback
        
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.spacing = 2
        
        self.valueView.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        self.valueView.textColor = .textColor
        self.valueView.isEditable = true
        self.valueView.isSelectable = true
        self.valueView.usesSingleLineMode = true
        self.valueView.maximumNumberOfLines = 1
        self.valueView.focusRingType = .none
        self.valueView.delegate = self
        self.valueView.stringValue = "\(value)"
        self.valueView.translatesAutoresizingMaskIntoConstraints = false
        self.valueView.widthAnchor.constraint(greaterThanOrEqualToConstant: 35).isActive = true
        
        self.stepperView.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        self.stepperView.doubleValue = Double(value)/100
        self.stepperView.minValue = Double(range.lowerBound)/100
        self.stepperView.maxValue = Double(range.upperBound)/100
        self.stepperView.increment = 0.01
        self.stepperView.valueWraps = false
        self.stepperView.target = self
        self.stepperView.action = #selector(self.onStepperChange)
        
        self.addArrangedSubview(self.valueView)
        self.addArrangedSubview(self.stepperView)
        
        if units == nil {
            if unit == "%" {
                self.widthAnchor.constraint(equalToConstant: 80).isActive = true
            }
            if visibileUnit {
                let symbol: NSTextField = LabelField(unit)
                symbol.textColor = .textColor
                self.addArrangedSubview(symbol)
                self.symbolView = symbol
            }
        } else if let units {
            self.units = units
            self.unitsView = self.selectView(
                action: #selector(self.onUnitChange),
                items: units,
                selected: unit
            )
            self.addArrangedSubview(self.unitsView!)
            self.widthAnchor.constraint(greaterThanOrEqualToConstant: 124).isActive = true
            self.valueView.widthAnchor.constraint(equalToConstant: 50).isActive = true
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let filtered = field.stringValue.filter{"0123456789".contains($0)}
        if filtered != field.stringValue {
            field.stringValue = filtered
        }
        guard var v = Int(field.stringValue) else { return }
        
        if let range = self.range {
            if v > range.upperBound {
                field.stringValue = "\(range.upperBound)"
                v = range.upperBound
            } else if v < range.lowerBound {
                field.stringValue = "\(range.lowerBound)"
                v = range.lowerBound
            }
        }
        
        self.stepperView.doubleValue = Double(v)/100
        self.callback(v)
    }
    
    @objc private func onStepperChange(_ sender: NSStepper) {
        let value = Int((sender.doubleValue*100).rounded())
        self.valueView.stringValue = "\(value)"
        self.callback(value)
    }
    
    @objc private func onUnitChange(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let units = self.units,
              let value = units.first(where: { $0.key == key }) else { return }
        self.unitCallback(value)
    }
}

public protocol PreferencesSwitchWith_p: NSView {
    var isEnabled: Bool { get set }
}
extension NSPopUpButton: PreferencesSwitchWith_p {}
extension NSTextField: PreferencesSwitchWith_p {}
public class PreferencesSwitch: NSStackView {
    private let action: (_ sender: NSControl) -> Void
    private let with: PreferencesSwitchWith_p
    
    public init(action: @escaping (_ sender: NSControl) -> Void, state: Bool, with: PreferencesSwitchWith_p) {
        self.action = action
        self.with = with
        
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.spacing = Constants.Settings.margin
        
        let btn = self.switchView(action: #selector(self.callback), state: state)
        with.isEnabled = state
        
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(btn)
        self.addArrangedSubview(with)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc func callback(_ sender: NSControl) {
        self.action(sender)
        self.with.isEnabled = controlState(sender)
    }
}

public class HelpHUD: NSPanel {
    private let text: String
    
    public init(_ text: String, origin: CGPoint = CGPoint(x: 0, y: 0), size: CGSize = CGSize(width: 420, height: 300)) {
        self.text = text
        super.init(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.hudWindow, .utilityWindow, .titled, .closable],
            backing: .buffered, defer: false
        )
        self.isFloatingPanel = true
        self.isMovableByWindowBackground = true
        self.level = .floating
        self.title = "Help"
    }
    
    public func show() {
        if self.contentView as? WKWebView == nil {
            let webView = WKWebView()
            webView.underPageBackgroundColor = .clear
            let style = """
            :root { color-scheme: light dark; }
            body {
                margin: 10px;
                font-family: -apple-system, 'Helvetica Neue', sans-serif;
                color: #000000;
            }
            @media (prefers-color-scheme: dark) {
                body { color: #ffffff; }
            }
            """
            webView.loadHTMLString("<html><head><style>\(style)</style></head><body>\(self.text)</body></html>", baseURL: nil)
            self.contentView = webView
        }
        
        self.makeKeyAndOrderFront(self)
        self.center()
    }
}

public class VerticallyCenteredTextFieldCell: NSTextFieldCell {
    public override func titleRect(forBounds rect: NSRect) -> NSRect {
        var titleRect = super.titleRect(forBounds: rect)
        let textSize = self.attributedStringValue.size()
        let verticalOffset = (rect.size.height - textSize.height) / 2.0
        titleRect.origin.y += verticalOffset
        return titleRect
    }
    
    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let titleRect = self.titleRect(forBounds: cellFrame)
        self.attributedStringValue.draw(in: titleRect)
    }
}

public class CPUStressTest {
    public var isRunning: Bool = false
    
    private let type: coreType
    private var workers: [DispatchWorkItem] = []
    private let queue: DispatchQueue
    private let qos: qos_class_t
    
    public init(type: coreType) {
        self.type = type
        switch type {
        case .efficiency:
            self.queue = DispatchQueue.global(qos: .background)
            self.qos = QOS_CLASS_BACKGROUND
        case .performance where (SystemKit.shared.device.info.cpu?.sCores ?? 0) > 0:
            self.queue = DispatchQueue.global(qos: .utility)
            self.qos = QOS_CLASS_UTILITY
        default:
            self.queue = DispatchQueue.global(qos: .userInteractive)
            self.qos = QOS_CLASS_USER_INTERACTIVE
        }
    }
    
    public func start() {
        guard !self.isRunning else { return }
        self.isRunning = true
        
        let cpu = SystemKit.shared.device.info.cpu
        let count: Int
        switch self.type {
        case .efficiency: count = Int(cpu?.eCores ?? 2)
        case .super: count = Int(cpu?.sCores ?? 0)
        case .performance: count = Int(cpu?.pCores ?? 4) + Int(cpu?.sCores ?? 0)
        default: count = Int(cpu?.pCores ?? 4)
        }
        self.workers.removeAll()
        
        for _ in 0..<count {
            let worker = DispatchWorkItem { [weak self] in
                self?.test()
            }
            self.workers.append(worker)
            self.queue.async(execute: worker)
        }
    }
    
    public func stop() {
        self.isRunning = false
        self.workers.forEach { $0.cancel() }
        self.workers.removeAll()
    }
    
    private func test() {
        pthread_set_qos_class_self_np(self.qos, 0)
        var x: Double = 1.0
        while self.isRunning {
            x = sin(x) + cos(x)
            if x > 100000 { x = 1.0 }
            OSMemoryBarrier()
        }
    }
}

public class GPUStressTest {
    public var isRunning = false
    
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let dataSize = 50_000_000 // Large data size for GPU workload
    private var bufferA: MTLBuffer?
    private var bufferB: MTLBuffer?
    private var bufferC: MTLBuffer?
    
    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return nil
        }
        
        self.device = device
        self.commandQueue = queue
        
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void full_load_kernel(const device float* inA [[buffer(0)]],
                                      const device float* inB [[buffer(1)]],
                                      device float* outC [[buffer(2)]],
                                      uint id [[thread_position_in_grid]]) {
            outC[id] = (inA[id] * inB[id]) + sin(inA[id]) + cos(inB[id]) + tan(inA[id]) + log(inB[id]);
        }
        """
        
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let function = library.makeFunction(name: "full_load_kernel")!
            self.pipeline = try device.makeComputePipelineState(function: function)
        } catch {
            return nil
        }
    }
    
    private func allocateMemory() {
        guard self.bufferA == nil, self.bufferB == nil, self.bufferC == nil else { return }
        
        self.bufferA = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        self.bufferB = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        self.bufferC = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        
        let dataA = [Float](repeating: 1.0, count: self.dataSize)
        let dataB = [Float](repeating: 2.0, count: self.dataSize)
        
        memcpy(self.bufferA?.contents(), dataA, dataA.count * MemoryLayout<Float>.size)
        memcpy(self.bufferB?.contents(), dataB, dataB.count * MemoryLayout<Float>.size)
    }
    
    private func freeMemory() {
        self.bufferA = nil
        self.bufferB = nil
        self.bufferC = nil
    }
    
    public func start() {
        guard !self.isRunning else { return }
        self.isRunning = true
        self.allocateMemory()
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.test()
        }
    }
    
    public func stop() {
        self.isRunning = false
        self.freeMemory()
    }
    
    private func test() {
        let threadGroupSize = MTLSize(width: 256, height: 1, depth: 1)
        let gridSize = MTLSize(width: self.dataSize, height: 1, depth: 1)
        
        while self.isRunning {
            guard let commandBuffer = self.commandQueue.makeCommandBuffer(),
                  let commandEncoder = commandBuffer.makeComputeCommandEncoder(),
                  let bufferA = self.bufferA, let bufferB = self.bufferB, let bufferC = self.bufferC else {
                break
            }
            
            commandEncoder.setComputePipelineState(self.pipeline)
            commandEncoder.setBuffer(bufferA, offset: 0, index: 0)
            commandEncoder.setBuffer(bufferB, offset: 0, index: 1)
            commandEncoder.setBuffer(bufferC, offset: 0, index: 2)
            commandEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadGroupSize)
            commandEncoder.endEncoding()
            commandBuffer.commit()
            
            commandBuffer.waitUntilCompleted()
        }
    }
}

public final class SystemWidgetUpdates {
    public static let shared = SystemWidgetUpdates()
    
    private let queue = DispatchQueue(label: "eu.exelban.Stats.SystemWidgetUpdates", qos: .utility)
    private let encoder = JSONEncoder()
    private let interval: TimeInterval
    private var pending: [String: () -> [String]] = [:]
    private var configuredKinds: Set<String> = []
    private var nextConfigurationCheck: TimeInterval = 0
    private var checkingConfigurations = false
    
    init(interval: TimeInterval = 5) {
        self.interval = interval
        self.encoder.outputFormatting = .sortedKeys
    }
    
    public func update<T: Encodable>(_ value: T, key: String, kinds: [String], defaults: UserDefaults?) {
        guard let defaults else { return }
        self.queue.async {
            guard defaults.bool(forKey: "systemWidgetsUpdates_state") else { return }
            self.refreshConfigurations()
            guard !self.activeKinds(kinds, defaults: defaults).isEmpty else { return }
            
            let schedule = self.pending.isEmpty
            self.pending[key] = {
                guard defaults.bool(forKey: "systemWidgetsUpdates_state") else { return [] }
                let activeKinds = self.activeKinds(kinds, defaults: defaults)
                guard !activeKinds.isEmpty, let data = try? self.encoder.encode(value), data != defaults.data(forKey: key) else { return [] }
                defaults.set(data, forKey: key)
                return activeKinds
            }
            if schedule {
                self.queue.asyncAfter(deadline: .now() + self.interval) {
                    self.flush()
                }
            }
        }
    }
    
    private func activeKinds(_ kinds: [String], defaults: UserDefaults) -> [String] {
        kinds.filter { self.configuredKinds.contains($0) || SystemWidgetUpdates.isWidgetActive(defaults, [$0]) }
    }
    
    private func refreshConfigurations() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !self.checkingConfigurations, now >= self.nextConfigurationCheck else { return }
        self.checkingConfigurations = true
        self.nextConfigurationCheck = now + 60
        WidgetCenter.shared.getCurrentConfigurations { result in
            self.queue.async {
                self.checkingConfigurations = false
                if case let .success(configurations) = result {
                    self.configuredKinds = Set(configurations.map { $0.kind })
                }
            }
        }
    }
    
    private func flush() {
        let updates = self.pending
        self.pending.removeAll(keepingCapacity: true)
        var kinds: Set<String> = []
        for update in updates.values {
            kinds.formUnion(update())
        }
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }
    
    static func isWidgetActive(_ defaults: UserDefaults?, _ widgets: [String]) -> Bool {
        for name in widgets {
            guard let lastUpdate = defaults?.double(forKey: name) else { return false }
            let timeSinceUpdate = Date().timeIntervalSince1970 - lastUpdate
            if timeSinceUpdate < 60 {
                return true
            }
        }
        return false
    }
}

public func countryFlag(_ code: String) -> String? {
    let uppercased = code.uppercased()
    guard uppercased.count == 2 else { return nil }
    let scalars = uppercased.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }
    return scalars.count == 2 ? String(String.UnicodeScalarView(scalars)) : nil
}

public class DotView: NSView {
    private let size: CGFloat
    
    public init(color: NSColor, size: CGFloat = 8) {
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        
        self.translatesAutoresizingMaskIntoConstraints = false
        self.widthAnchor.constraint(equalToConstant: size).isActive = true
        
        let height = self.heightAnchor.constraint(equalToConstant: size)
        height.priority = .defaultHigh
        height.isActive = true
        
        self.wantsLayer = true
        self.layer?.cornerRadius = size / 2
        self.layer?.backgroundColor = color.cgColor
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setColor(_ color: NSColor) {
        self.layer?.backgroundColor = color.cgColor
    }
}

public class LinkButton: NSButton {
    private var url: URL
    
    public init(_ url: URL, size: CGFloat = 14) {
        self.url = url
        
        super.init(frame: .zero)
        self.target = self
        self.action = #selector(self.openURL)
        
        self.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: localizedString("Open in browser"))
        self.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        self.imagePosition = .imageOnly
        self.isBordered = false
        self.bezelStyle = .accessoryBar
        self.contentTintColor = .secondaryLabelColor
        self.toolTip = url.absoluteString
        self.translatesAutoresizingMaskIntoConstraints = false
        
        self.widthAnchor.constraint(equalToConstant: size).isActive = true
        self.heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func openURL() {
        (self.window as? PopupWindow)?.dismissIfUnlocked()
        NSWorkspace.shared.open(self.url)
    }
    
    public override func resetCursorRects() {
        self.addCursorRect(self.bounds, cursor: .pointingHand)
    }
}

public class ColorBlock: NSView {
    public init(frame: CGRect? = nil, toolTip: String? = nil, color: NSColor? = nil) {
        super.init(frame: frame != nil ? frame! : NSRect(x: 0, y: 0, width: 10, height: 10))
        
        self.wantsLayer = true
        self.layer?.backgroundColor = (color != nil ? color! : NSColor.lightGray.withAlphaComponent(0.75)).cgColor
        self.layer?.cornerRadius = 3
        
        if let toolTip {
            self.toolTip = toolTip
        }
        
        self.widthAnchor.constraint(equalToConstant: 10).isActive = true
        self.heightAnchor.constraint(equalToConstant: 10).isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func set(color: NSColor? = nil) {
        let resolved = color ?? .lightGray.withAlphaComponent(0.75)
        self.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = resolved.cgColor
        }
    }
    
    public func set(toolTip: String? = nil) {
        self.toolTip = toolTip
    }
}

public class PopupButton: NSButton {
    private var callback: (() -> Void)?
    
    public var currentState: Bool? = nil
    
    public init(toolTip: String? = nil, state: Bool? = nil, icon: String = "slider.horizontal.3", action: (() -> Void)? = nil) {
        self.callback = action
        self.currentState = state
        
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 16))
        
        self.translatesAutoresizingMaskIntoConstraints = false
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        self.contentTintColor = .lightGray
        self.layer?.backgroundColor = NSColor.clear.cgColor
        
        self.bezelStyle = .regularSquare
        self.isBordered = false
        self.imageScaling = .scaleProportionallyDown
        self.image = iconFromSymbol(name: icon, scale: .medium)
        
        self.action = #selector(self.click)
        self.target = self
        if let toolTip {
            self.toolTip = toolTip
        }
        
        self.updateAppearance()
        
        self.widthAnchor.constraint(equalToConstant: self.frame.width).isActive = true
        self.heightAnchor.constraint(equalToConstant: self.frame.height).isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func click() {
        self.callback?()
        if self.currentState != nil {
            self.currentState = !self.currentState!
        }
        self.updateAppearance()
    }
    
    private func updateAppearance() {
        guard let currentState else { return }
        
        if currentState {
            self.contentTintColor = .white
            self.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        } else {
            self.contentTintColor = .lightGray
            self.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

public class SeparatorView: NSStackView {
    public init(label: String, button: NSView? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: Constants.Popup.separatorHeight))
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.distribution = .fill
        self.spacing = Constants.Popup.margins
        self.translatesAutoresizingMaskIntoConstraints = false
        
        let labelView: NSTextField = NSTextField(labelWithString: label)
        labelView.alignment = .center
        labelView.font = .systemFont(ofSize: 11)
        labelView.textColor = .secondaryLabelColor
        labelView.alphaValue = 0.65
        labelView.setContentHuggingPriority(.required, for: .horizontal)
        labelView.setContentCompressionResistancePriority(.required, for: .horizontal)
        
        let leftLine = self.line()
        let rightLine = self.line()
        
        self.addArrangedSubview(leftLine)
        self.addArrangedSubview(labelView)
        self.addArrangedSubview(rightLine)
        
        if let button {
            self.addArrangedSubview(button)
        }
        
        NSLayoutConstraint.activate([
            self.heightAnchor.constraint(equalToConstant: Constants.Popup.separatorHeight),
            labelView.centerXAnchor.constraint(equalTo: self.centerXAnchor),
            labelView.centerYAnchor.constraint(equalTo: self.centerYAnchor)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func line() -> NSView {
        let view: NSView = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.separatorColor.cgColor
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }
}

public struct UserContext {
    public static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as NSDictionary? else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
    
    public static func secondsSinceLastInput() -> Double {
        let types: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
    
    public static func busyReason() -> String? {
        if self.isFocusEnabled() {
            return "focus is enabled"
        }
        if self.isDisplaySleepPrevented() {
            return "display sleep is prevented"
        }
        return nil
    }
    
    private static func isDisplaySleepPrevented() -> Bool {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&raw) == kIOReturnSuccess,
              let dict = raw?.takeRetainedValue() as? [String: Int] else { return false }
        let types = [kIOPMAssertionTypePreventUserIdleDisplaySleep as String, kIOPMAssertionTypeNoDisplaySleep as String]
        return types.contains { (dict[$0] ?? 0) > 0 }
    }
    
    private static func isFocusEnabled() -> Bool {
        let path = NSHomeDirectory() + "/Library/DoNotDisturb/DB/Assertions.json"
        if let data = FileManager.default.contents(atPath: path) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else { return false }
            return list.contains { entry in
                guard let records = entry["storeAssertionRecords"] as? [[String: Any]] else { return false }
                return !records.isEmpty
            }
        }
        return CFPreferencesCopyAppValue("NSStatusItem Visible FocusModes" as CFString, "com.apple.controlcenter" as CFString) as? Bool ?? false
    }
}

internal struct PopupHotKey: Hashable {
    let keyCode: UInt32
    let modifiers: UInt32
    
    private static let modifierFlags: [UInt16: Int] = [59: controlKey, 60: shiftKey, 55: cmdKey, 58: optionKey]
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]
    
    init?(_ binding: [UInt16]) {
        guard let key = binding.last, key < 128, !(54...63).contains(key) else { return nil }
        
        var flags = 0
        for code in binding.dropLast() {
            guard let flag = Self.modifierFlags[code], flags & flag == 0 else { return nil }
            flags |= flag
        }
        guard flags & (controlKey | cmdKey | optionKey) != 0 || Self.functionKeys.contains(Int(key)) else { return nil }
        
        self.keyCode = UInt32(key)
        self.modifiers = UInt32(flags)
    }
}

public final class PopupHotKeys {
    private static let signature: OSType = 0x53746174 // Stat
    private let modules: [Module]
    private var handler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var recording: Bool = false
    
    public init(modules: [Module]) {
        self.modules = modules
        
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let context, status == noErr, id.signature == PopupHotKeys.signature else { return OSStatus(eventNotHandledErr) }
            
            Unmanaged<PopupHotKeys>.fromOpaque(context).takeUnretainedValue().togglePopup(id.id)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &self.handler)
        guard status == noErr else {
            error("Failed to install popup hot key handler: \(status)")
            return
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.moduleChanged), name: .toggleModule, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.moduleChanged), name: .toggleWidget, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.moduleChanged), name: .pause, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.recordingChanged), name: KeyboardShartcutView.recordingChanged, object: nil)
        self.refresh()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        self.unregister()
        if let handler = self.handler {
            RemoveEventHandler(handler)
        }
    }
    
    @objc private func moduleChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refresh()
        }
    }
    
    @objc private func recordingChanged(_ notification: Notification) {
        guard let recording = notification.object as? Bool else { return }
        self.recording = recording
        self.refresh()
    }
    
    private func unregister() {
        self.hotKeys.forEach { UnregisterEventHotKey($0) }
        self.hotKeys.removeAll()
    }
    
    private func refresh() {
        self.unregister()
        guard self.handler != nil, !self.recording else { return }
        
        var registered: Set<PopupHotKey> = []
        for module in self.modules where module.enabled {
            guard let shortcut = PopupHotKey(module.popupKeyboardShortcut),
                  module.menuBar.widgets.contains(where: { $0.isActive }),
                  registered.insert(shortcut).inserted else { continue }
            
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(module.moduleType.rawValue))
            var hotKey: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
            guard status == noErr, let hotKey else {
                error("Failed to register \(module.name) popup hot key: \(status)")
                continue
            }
            self.hotKeys.append(hotKey)
        }
    }
    
    private func togglePopup(_ id: UInt32) {
        guard let module = self.modules.first(where: { $0.enabled && $0.moduleType.rawValue == Int(id) }),
              let widget = module.menuBar.widgets.first(where: { $0.isActive }),
              let window = widget.item.window else { return }
        
        NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
            "module": module.name,
            "widget": widget.type,
            "origin": window.frame.origin,
            "center": window.frame.width/2
        ])
    }
}

public class PopupDashboardDetailsRow: NSStackView {
    public let valueView: NSTextField
    
    public init(icon: String? = nil, title: String? = nil, dafaultValue: String = "") {
        self.valueView = NSTextField(labelWithString: dafaultValue)
        super.init(frame: NSRect.zero)
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.spacing = Constants.Popup.margins
        
        if let icon, let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil) {
            let image = NSImageView(image: symbol)
            image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            image.contentTintColor = .secondaryLabelColor
            image.widthAnchor.constraint(equalToConstant: 17).isActive = true
            self.addArrangedSubview(image)
        }
        
        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        
        self.valueView.font = .systemFont(ofSize: 12, weight: .semibold)
        labels.addArrangedSubview(self.valueView)
        
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 8)
            label.textColor = .secondaryLabelColor
            labels.addArrangedSubview(label)
        }
        
        self.addArrangedSubview(labels)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public class PopupValuesBlocks: NSStackView {
    public init() {
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.distribution = .fillEqually
        self.spacing = Constants.Popup.spacing
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func addBlock(title: String, value: String = "", color: NSColor? = nil) -> NSTextField {
        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .centerX
        block.spacing = Constants.Popup.spacing
        
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 4
        header.setHuggingPriority(.required, for: .horizontal)
        if let color {
            header.addArrangedSubview(ColorBlock(color: color))
        }
        
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = title
        header.addArrangedSubview(label)
        block.addArrangedSubview(header)
        
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: 16, weight: .semibold)
        field.alignment = .center
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel(title)
        block.addArrangedSubview(field)
        let first = self.arrangedSubviews.first
        self.addArrangedSubview(block)
        if let first {
            block.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
        }
        
        header.widthAnchor.constraint(lessThanOrEqualTo: block.widthAnchor).isActive = true
        field.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
        return field
    }
}
