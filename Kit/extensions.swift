//
//  extensions.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 10/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Carbon

internal final class RegexCache {
    static let shared = RegexCache()
    
    private var cache: [String: NSRegularExpression] = [:]
    private let lock = NSLock()
    
    func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)"
        
        self.lock.lock()
        defer { self.lock.unlock() }
        
        if let cached = self.cache[key] {
            return cached
        }
        
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        self.cache[key] = regex
        return regex
    }
}

internal final class FormatterCache {
    static let shared = FormatterCache()
    
    private var byteCount: [ByteCountFormatter.CountStyle: ByteCountFormatter] = [:]
    private var number: [Int: NumberFormatter] = [:]
    private var measurement: [Int: MeasurementFormatter] = [:]
    private let lock = NSLock()
    
    func readableMemory(_ bytes: Int64, style: ByteCountFormatter.CountStyle) -> String {
        if bytes == 0 {
            return "0 KB"
        }
        
        self.lock.lock()
        defer { self.lock.unlock() }
        
        let formatter: ByteCountFormatter
        if let cached = self.byteCount[style] {
            formatter = cached
        } else {
            formatter = ByteCountFormatter()
            formatter.countStyle = style
            formatter.includesUnit = true
            formatter.isAdaptive = true
            self.byteCount[style] = formatter
        }
        return formatter.string(fromByteCount: bytes)
    }
    
    func decimal(_ value: Double, fractionDigits: Int) -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        
        let formatter: NumberFormatter
        if let cached = self.number[fractionDigits] {
            formatter = cached
        } else {
            formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.decimalSeparator = "."
            formatter.usesGroupingSeparator = false
            formatter.minimumFractionDigits = fractionDigits
            formatter.maximumFractionDigits = fractionDigits
            
            self.number[fractionDigits] = formatter
        }
        return formatter.string(from: NSNumber(value: value))
    }
    
    func temperature(_ measurement: Measurement<UnitTemperature>, fractionDigits: Int) -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        
        let formatter: MeasurementFormatter
        if let cached = self.measurement[fractionDigits] {
            formatter = cached
        } else {
            formatter = MeasurementFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberFormatter.maximumFractionDigits = fractionDigits
            if fractionDigits != 0 {
                formatter.numberFormatter.minimumFractionDigits = fractionDigits
            }
            formatter.unitOptions = .providedUnit
            self.measurement[fractionDigits] = formatter
        }
        return formatter.string(from: measurement)
    }
}

internal final class WidgetTextCache {
    struct Entry {
        let string: NSAttributedString
        let width: CGFloat
    }
    
    private var cache: [String: Entry] = [:]
    private let lock = NSLock()
    private let limit: Int
    
    init(limit: Int = 128) {
        self.limit = limit
    }
    
    func entry(_ value: String, key: String, attributes: () -> [NSAttributedString.Key: Any]) -> Entry {
        let cacheKey = "\(key)|\(value)"
        
        if let cached = self.lock.withLock({ self.cache[cacheKey] }) {
            return cached
        }
        
        let string = NSAttributedString(string: value, attributes: attributes())
        let entry = Entry(string: string, width: string.size().width)
        self.lock.withLock {
            if self.cache.count >= self.limit {
                self.cache.removeAll(keepingCapacity: true)
            }
            self.cache[cacheKey] = entry
        }
        return entry
    }
    
    func invalidate() {
        self.lock.lock()
        self.cache.removeAll(keepingCapacity: true)
        self.lock.unlock()
    }
}

public final class ProcessIconCache {
    public static let shared = ProcessIconCache()
    
    private let cache = NSCache<NSNumber, NSImage>()
    
    init() {
        self.cache.countLimit = 256
    }
    
    public func icon(for pid: Int) -> NSImage {
        let key = NSNumber(value: pid)
        if let cached = self.cache.object(forKey: key) {
            return cached
        }
        let icon = NSRunningApplication(processIdentifier: pid_t(pid))?.icon ?? Constants.defaultProcessIcon
        self.cache.setObject(icon, forKey: key)
        return icon
    }
}

extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }
    
    public var digits: String {
        return self.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
    }
    
    public func widthOfString(usingFont font: NSFont) -> CGFloat {
        let fontAttributes = [NSAttributedString.Key.font: font]
        let size = self.size(withAttributes: fontAttributes)
        return size.width
    }
    
    public func condenseWhitespace() -> String {
        let components = self.components(separatedBy: .whitespacesAndNewlines)
        return components.filter { !$0.isEmpty }.joined(separator: " ")
    }
    
    public func findAndCrop(pattern: String) -> (cropped: String, remain: String) {
        guard let regex = RegexCache.shared.regex(pattern) else {
            return ("", self)
        }
        let range = NSRange(self.startIndex..., in: self)
        
        if let match = regex.firstMatch(in: self, options: [], range: range) {
            if let range = Range(match.range, in: self) {
                let cropped = String(self[range]).trimmingCharacters(in: .whitespaces)
                var remaining = self
                remaining.removeSubrange(range)
                return (cropped, remaining.trimmingCharacters(in: .whitespaces))
            }
        }
        
        return ("", self)
    }
    
    public func find(pattern: String) -> String {
        guard let regex = RegexCache.shared.regex(pattern) else {
            return ""
        }
        let stringRange = NSRange(self.startIndex..., in: self)
        
        if let searchRange = regex.firstMatch(in: self, options: [], range: stringRange),
           let matchRange = Range(searchRange.range, in: self) {
            return String(self[matchRange]).trimmingCharacters(in: .whitespaces)
        }
        
        return ""
    }
    
    public var trimmed: String {
        var buf = [UInt8]()
        var trimming = true
        for c in self.utf8 {
            if trimming && c < 33 { continue }
            trimming = false
            buf.append(c)
        }
        
        while let last = buf.last, last < 33 {
            buf.removeLast()
        }
        
        buf.append(0)
        return String(cString: buf)
    }
    
    public func matches(_ regex: String) -> Bool {
        return self.range(of: regex, options: .regularExpression, range: nil, locale: nil) != nil
    }
    
    public func removedRegexMatches(pattern: String, replaceWith: String = "") -> String {
        guard let regex = RegexCache.shared.regex(pattern, options: .caseInsensitive) else {
            return self
        }
        let range = NSRange(location: 0, length: self.count)
        return regex.stringByReplacingMatches(in: self, options: [], range: range, withTemplate: replaceWith)
    }
    
    func removingWhitespaces() -> String {
        return self.components(separatedBy: .whitespaces).joined()
    }
}

public extension Double {
    func roundTo(decimalPlaces: Int) -> String {
        return NSString(format: "%.\(decimalPlaces)f" as NSString, self) as String
    }
    
    func rounded(toPlaces places: Int) -> Double {
        let divisor = pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
    
    func usageColor(zones: colorZones = (0.6, 0.8), reversed: Bool = false) -> NSColor {
        let firstColor: NSColor = NSColor.systemBlue
        let secondColor: NSColor = NSColor.orange
        let thirdColor: NSColor = NSColor.red
        
        if reversed {
            switch self {
            case 0...zones.orange:
                return thirdColor
            case zones.orange...zones.red:
                return secondColor
            default:
                return firstColor
            }
        } else {
            switch self {
            case 0...zones.orange:
                return firstColor
            case zones.orange...zones.red:
                return secondColor
            default:
                return thirdColor
            }
        }
    }
    
    func batteryColor(color: Bool = false, lowPowerMode: Bool? = nil) -> NSColor {
        if let mode = lowPowerMode, mode {
            return NSColor.systemOrange
        }
        
        switch self {
        case 0.2...0.4:
            if !color {
                return NSColor.textColor
            }
            return NSColor.systemOrange
        case 0.4...1:
            if self == 1 {
                return NSColor.textColor
            }
            if !color {
                return NSColor.textColor
            }
            return NSColor.systemGreen
        default:
            return NSColor.systemRed
        }
    }
    
    func batteryColorV2(lowPowerMode: Bool = false) -> NSColor {
        if lowPowerMode {
            return NSColor.systemOrange
        }
        switch self {
        case 0.2...0.4:
            return NSColor.systemOrange
        case 0.4...1:
            return NSColor.systemGreen
        default:
            return NSColor.systemRed
        }
    }
    
    func secondsToHoursMinutesSeconds() -> (Int, Int) {
        let mins = (self.truncatingRemainder(dividingBy: 3600)) / 60
        return (Int(self / 3600), Int(mins))
    }
    
    func printSecondsToHoursMinutesSeconds(short: Bool = false) -> String {
        let (h, m) = self.secondsToHoursMinutesSeconds()
        
        if self == 0 || h < 0 || m < 0 {
            return "n/a"
        }
        
        let minutes = m > 9 ? "\(m)" : "0\(m)"
        
        if short {
            return "\(h):\(minutes)"
        }
        
        if h == 0 {
            return "\(minutes)min"
        } else if m == 0 {
            return "\(h)h"
        }
        
        return "\(h)h \(minutes)min"
    }
    
    func power(_ unit: String) -> Double {
        switch unit {
        case "mJ":
            return self / 1e3
        case "uJ":
            return self / 1e6
        case "nJ":
            return self / 1e9
        default:
            return 0
        }
    }
}

public extension NSView {
    var isDarkMode: Bool {
        switch self.effectiveAppearance.name {
        case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
            return true
        default:
            return false
        }
    }
    
    func selectView(action: Selector, items: [KeyValue_p], selected: String) -> NSPopUpButton {
        let select: NSPopUpButton = NSPopUpButton(frame: NSRect(x: 0, y: 4, width: 50, height: 28))
        select.target = self
        select.action = action
        
        let menu = NSMenu()
        items.forEach { (item) in
            if item.key.contains("separator") {
                menu.addItem(NSMenuItem.separator())
            } else {
                let interfaceMenu = NSMenuItem(title: localizedString(item.value), action: nil, keyEquivalent: "")
                interfaceMenu.representedObject = item.key
                menu.addItem(interfaceMenu)
                if selected == item.key {
                    interfaceMenu.state = .on
                }
            }
        }
        select.menu = menu
        
        return select
    }
    
    func colorSelectView(action: Selector, items: [SColor], selected: String) -> NSView {
        return SColorSelectView(target: self, action: action, items: items, selected: selected)
    }
    
    func switchView(action: Selector, state: Bool) -> NSSwitch {
        let s = NSSwitch()
        s.heightAnchor.constraint(equalToConstant: 25).isActive = true
        s.controlSize = .mini
        s.state = state ? .on : .off
        s.action = action
        s.target = self
        return s
    }
    
    func buttonView(_ action: Selector, text: String) -> NSButton {
        let button = NSButton()
        button.title = text
        button.contentTintColor = .labelColor
        button.action = action
        button.target = self
        return button
    }
    
    func buttonIconView(_ action: Selector, icon: NSImage, height: CGFloat = 22) -> NSButton {
        let button = NSButton()
        button.heightAnchor.constraint(equalToConstant: height).isActive = true
        button.bezelStyle = .regularSquare
        button.translatesAutoresizingMaskIntoConstraints = false
        button.imageScaling = .scaleNone
        button.image = icon
        button.contentTintColor = .labelColor
        button.isBordered = false
        button.action = action
        button.target = self
        button.focusRingType = .none
        return button
    }
    
    func textView(_ value: String, alignment: NSTextAlignment = .natural) -> NSTextField {
        let field: NSTextField = TextView()
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.stringValue = value
        field.isSelectable = true
        field.alignment = alignment
        return field
    }
    
    func sliderView(action: Selector, value: Int, initialValue: String, min: Double = 1, max: Double = 100, valueWidth: CGFloat = 40) -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .horizontal
        view.widthAnchor.constraint(equalToConstant: 195).isActive = true
        
        let valueField: NSTextField = LabelField(initialValue)
        valueField.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        valueField.textColor = .textColor
        valueField.alignment = .center
        valueField.widthAnchor.constraint(equalToConstant: valueWidth).isActive = true
        
        let slider = NSSlider()
        slider.controlSize = .small
        slider.minValue = min
        slider.maxValue = max
        slider.intValue = Int32(value)
        slider.target = self
        slider.isContinuous = true
        slider.action = action
        slider.sizeToFit()
        
        view.addArrangedSubview(slider)
        view.addArrangedSubview(valueField)
        
        return view
    }
}

private class SColorSelectView: NSStackView {
    private static let customKey = "custom"
    
    private weak var callbackTarget: NSObject?
    private let callbackAction: Selector
    private let select: NSPopUpButton = NSPopUpButton(frame: NSRect(x: 0, y: 4, width: 50, height: 28))
    private let colorWell: NSColorWell = NSColorWell(frame: NSRect(x: 0, y: 0, width: 28, height: 24))
    private var customItem: NSMenuItem?
    
    init(target: NSObject, action: Selector, items: [SColor], selected: String) {
        self.callbackTarget = target
        self.callbackAction = action
        
        super.init(frame: .zero)
        
        let selectedColor = SColor.fromString(selected)
        self.orientation = .horizontal
        self.alignment = .centerY
        self.spacing = 6
        
        self.select.target = self
        self.select.action = #selector(self.selectColor)
        self.select.menu = self.menu(items: items, selected: selectedColor)
        self.select.sizeToFit()
        
        if selectedColor.isCustom {
            self.select.select(self.customItem)
        }
        
        self.colorWell.color = selectedColor.additional as? NSColor ?? NSColor.controlAccentColor
        self.colorWell.target = self
        self.colorWell.action = #selector(self.changeCustomColor)
        self.colorWell.widthAnchor.constraint(equalToConstant: 28).isActive = true
        self.colorWell.heightAnchor.constraint(equalToConstant: 24).isActive = true
        
        self.addArrangedSubview(self.select)
        self.addArrangedSubview(self.colorWell)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func menu(items: [SColor], selected: SColor) -> NSMenu {
        let menu = NSMenu()
        items.forEach { (item) in
            if item.key.contains("separator") {
                menu.addItem(NSMenuItem.separator())
            } else {
                let menuItem = NSMenuItem(title: localizedString(item.value), action: nil, keyEquivalent: "")
                menuItem.representedObject = item.key
                menuItem.state = selected.key == item.key ? .on : .off
                menu.addItem(menuItem)
            }
        }
        
        menu.addItem(NSMenuItem.separator())
        let customItem = NSMenuItem(title: localizedString("Custom..."), action: nil, keyEquivalent: "")
        customItem.representedObject = SColorSelectView.customKey
        customItem.state = selected.isCustom ? .on : .off
        menu.addItem(customItem)
        self.customItem = customItem
        
        return menu
    }
    
    @objc private func selectColor(_ sender: NSPopUpButton) {
        guard let key = sender.selectedItem?.representedObject as? String else { return }
        if key == SColorSelectView.customKey {
            self.updateMenuState(selectedKey: key)
            self.select.select(self.customItem)
            self.colorWell.activate(true)
            NSColorPanel.shared.orderFront(nil)
            return
        }
        
        let color = SColor.fromString(key)
        if let nsColor = color.additional as? NSColor {
            self.colorWell.color = nsColor
        }
        self.updateMenuState(selectedKey: key)
        self.send(key)
    }
    
    @objc private func changeCustomColor(_ sender: NSColorWell) {
        self.updateMenuState(selectedKey: SColorSelectView.customKey)
        self.select.select(self.customItem)
        self.send(SColor.custom(sender.color).key)
    }
    
    private func updateMenuState(selectedKey: String) {
        self.select.menu?.items.forEach { (item) in
            guard let key = item.representedObject as? String else { return }
            item.state = key == selectedKey ? .on : .off
        }
    }
    
    private func send(_ key: String) {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.representedObject = key
        _ = self.callbackTarget?.perform(self.callbackAction, with: item)
    }
}

public class NSButtonWithPadding: NSButton {
    public var horizontalPadding: CGFloat = 0
    public var verticalPadding: CGFloat = 0
    
    public override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += self.horizontalPadding
        size.height += self.verticalPadding
        return size
    }
}

public class TextView: NSTextField {
    public override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.wantsLayer = true
        self.textColor = .labelColor
        self.backgroundColor = .clear
        self.canDrawSubviewsIntoLayer = true
        self.alignment = .natural
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public extension OperatingSystemVersion {
    func getFullVersion(separator: String = ".") -> String {
        return "\(self.majorVersion)\(separator)\(self.minorVersion)\(separator)\(self.patchVersion)"
    }
}

extension URL {
    func checkFileExist() -> Bool {
        return FileManager.default.fileExists(atPath: self.path)
    }
}

public extension NSColor {
    convenience init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard value.count == 6 || value.count == 8, let intValue = UInt32(value, radix: 16) else {
            return nil
        }
        
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat
        if value.count == 8 {
            red = CGFloat((intValue >> 24) & 0xff) / 255
            green = CGFloat((intValue >> 16) & 0xff) / 255
            blue = CGFloat((intValue >> 8) & 0xff) / 255
            alpha = CGFloat(intValue & 0xff) / 255
        } else {
            red = CGFloat((intValue >> 16) & 0xff) / 255
            green = CGFloat((intValue >> 8) & 0xff) / 255
            blue = CGFloat(intValue & 0xff) / 255
            alpha = 1
        }
        
        self.init(deviceRed: red, green: green, blue: blue, alpha: alpha)
    }
    
    var hexString: String {
        guard let color = self.usingColorSpace(.deviceRGB) else {
            return "#000000FF"
        }
        
        let red = Int((color.redComponent * 255).rounded())
        let green = Int((color.greenComponent * 255).rounded())
        let blue = Int((color.blueComponent * 255).rounded())
        let alpha = Int((color.alphaComponent * 255).rounded())
        return String(format: "#%02X%02X%02X%02X", red, green, blue, alpha)
    }
    
    func grayscaled() -> NSColor {
        guard let space = CGColorSpace(name: CGColorSpace.extendedGray),
              let cg = self.cgColor.converted(to: space, intent: .perceptual, options: nil),
              let color = NSColor.init(cgColor: cg) else {
            return self
        }
        return color
    }
}

public class FlippedStackView: NSStackView {
    public override var isFlipped: Bool { return true }
}

open class ScrollableStackView: NSView {
    public var stackView: NSStackView = FlippedStackView()
    
    private let clipView: NSClipView = NSClipView()
    private let scrollView: NSScrollView = NSScrollView()
    
    public var scrollWidth: CGFloat? {
        self.scrollView.verticalScroller?.frame.size.width
    }
    
    public init(frame: NSRect = NSRect.zero, orientation: NSUserInterfaceLayoutOrientation = .vertical) {
        super.init(frame: frame)
        
        self.clipView.drawsBackground = false
        
        self.stackView.orientation = orientation
        self.stackView.setHuggingPriority(.defaultHigh, for: orientation == .vertical ? .horizontal : .vertical)
        self.stackView.translatesAutoresizingMaskIntoConstraints = false
        
        self.scrollView.translatesAutoresizingMaskIntoConstraints = false
        if orientation == .vertical {
            self.scrollView.hasVerticalScroller = true
            self.scrollView.hasHorizontalScroller = false
            self.scrollView.autohidesScrollers = true
            self.scrollView.horizontalScrollElasticity = .none
        } else {
            self.scrollView.hasVerticalScroller = false
            self.scrollView.hasHorizontalScroller = true
            self.scrollView.autohidesScrollers = true
            self.scrollView.verticalScrollElasticity = .none
        }
        self.scrollView.drawsBackground = false
        self.scrollView.contentView = self.clipView
        self.scrollView.documentView = self.stackView
        
        self.addSubview(self.scrollView)
        
        NSLayoutConstraint.activate([
            self.scrollView.leftAnchor.constraint(equalTo: self.leftAnchor),
            self.scrollView.rightAnchor.constraint(equalTo: self.rightAnchor),
            self.scrollView.topAnchor.constraint(equalTo: self.topAnchor),
            self.scrollView.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            
            self.stackView.leftAnchor.constraint(equalTo: self.clipView.leftAnchor),
            self.stackView.topAnchor.constraint(equalTo: self.clipView.topAnchor)
        ])
        
        if orientation == .vertical {
            self.stackView.rightAnchor.constraint(equalTo: self.clipView.rightAnchor).isActive = true
        } else {
            self.stackView.bottomAnchor.constraint(equalTo: self.clipView.bottomAnchor).isActive = true
        }
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// https://stackoverflow.com/a/54492165
extension NSTextView {
    override open func performKeyEquivalent(with event: NSEvent) -> Bool {
        let commandKey = NSEvent.ModifierFlags.command.rawValue
        let commandShiftKey = NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue
        if event.type == NSEvent.EventType.keyDown {
            if (event.modifierFlags.rawValue & NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue) == commandKey {
                switch event.charactersIgnoringModifiers ?? "" {
                case "x":
                    if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                case "c":
                    if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                case "v":
                    if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                case "z":
                    if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                case "a":
                    if NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self) { return true }
                default:
                    break
                }
            } else if (event.modifierFlags.rawValue & NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue) == commandShiftKey {
                if event.charactersIgnoringModifiers == "Z" {
                    if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

public extension Data {
    var socketAddress: sockaddr {
        return self.withUnsafeBytes { $0.load(as: sockaddr.self) }
    }
}

public extension Date {
    func convertToTimeZone(_ timeZone: TimeZone) -> Date {
        return self.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: self) - TimeZone.current.secondsFromGMT(for: self)))
    }
    
    func currentTimeSeconds() -> Int {
        return Int(self.timeIntervalSince1970)
    }
}

public extension TimeZone {
    init(from: String) {
        if let tz = TimeZone(identifier: from) {
            self = tz
            return
        }
        
        if from == "local" {
            self = TimeZone.current
            return
        }
        
        let arr = from.split(separator: ":")
        guard !arr.isEmpty else {
            self = TimeZone.current
            return
        }
        
        var secondsFromGMT = 0
        if arr.indices.contains(0), let h = Int(arr[0]) {
            secondsFromGMT += h*3600
        }
        if arr.indices.contains(1), let m = Int(arr[1]) {
            if secondsFromGMT < 0 {
                secondsFromGMT -= m*60
            } else {
                secondsFromGMT += m*60
            }
        }
        
        if let tz = TimeZone(secondsFromGMT: secondsFromGMT) {
            self = tz
        } else {
            self = TimeZone.current
        }
    }
}

extension CGFloat {
    func roundedUpToNearestTen() -> CGFloat {
        return ceil(self / 10) * 10
    }
}

public class KeyboardShartcutView: NSStackView {
    internal static let recordingChanged = Notification.Name("popupShortcutRecordingChanged")
    
    private let callback: (_ value: [UInt16]) -> Void
    private let modifierKeys: [UInt16]?
    
    private var startIcon: NSImage { iconFromSymbol(name: "record.circle", scale: .large) }
    private var stopIcon: NSImage { iconFromSymbol(name: "stop.circle.fill", scale: .large) }
    
    private var valueField: NSTextField? = nil
    private var startButton: NSButton? = nil
    private var stopButton: NSButton? = nil
    
    private var keyCodes: [UInt16] = []
    private var value: [UInt16] = []
    private var pendingValue: [UInt16] = []
    private var monitor: Any? = nil
    
    public init(callback: @escaping (_ value: [UInt16]) -> Void, value: [UInt16], modifierKeys: [UInt16]? = nil) {
        self.callback = callback
        self.value = value
        self.modifierKeys = modifierKeys
        
        super.init(frame: NSRect.zero)
        self.orientation = .horizontal
        
        let stringValue = value.isEmpty ? localizedString("Disabled") : self.parseValue(value)
        let valueField: NSTextField = LabelField(stringValue)
        valueField.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        valueField.textColor = .textColor
        valueField.alignment = .center
        
        let startButton = self.buttonIconView(#selector(self.startListening), icon: self.startIcon, height: 15)
        let stopButton = self.buttonIconView(#selector(self.stopListening), icon: self.stopIcon, height: 15)
        
        self.addArrangedSubview(valueField)
        self.addArrangedSubview(startButton)
        
        self.valueField = valueField
        self.startButton = startButton
        self.stopButton = stopButton
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.removeMonitor()
    }
    
    public override func viewDidHide() {
        super.viewDidHide()
        self.cancelListening()
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if self.window == nil { self.cancelListening() }
    }
    
    @objc private func startListening() {
        guard let window = self.window, self.monitor == nil else { return }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, event.window == self.window else { return event }
            self.handleKeyEvent(event)
            return self.modifierKeys == nil && event.type == .keyDown ? nil : event
        }
        guard let monitor else { return }
        self.monitor = monitor
        NotificationCenter.default.addObserver(self, selector: #selector(self.cancelListening), name: NSWindow.didResignKeyNotification, object: window)
        if self.modifierKeys == nil {
            NotificationCenter.default.post(name: Self.recordingChanged, object: true)
        }
        if let btn = self.stopButton {
            self.startButton?.removeFromSuperview()
            self.addArrangedSubview(btn)
        }
        self.valueField?.stringValue = localizedString("Listening...")
        self.keyCodes = []
        self.pendingValue = []
    }
    
    @objc private func stopListening() {
        self.value = self.pendingValue
        self.callback(self.value)
        self.cancelListening()
    }
    
    @objc private func cancelListening() {
        guard self.monitor != nil else { return }
        self.removeMonitor()
        if let btn = self.startButton {
            self.stopButton?.removeFromSuperview()
            self.addArrangedSubview(btn)
        }
        self.valueField?.stringValue = self.value.isEmpty ? localizedString("Disabled") : self.parseValue(self.value)
    }
    
    private func removeMonitor() {
        guard let monitor = self.monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if self.modifierKeys == nil {
            NotificationCenter.default.post(name: Self.recordingChanged, object: false)
        }
    }
    
    private func handleKeyEvent(_ event: NSEvent) {
        if self.pendingValue.isEmpty { self.pendingValue = self.value }
        if self.modifierKeys != nil && event.type != .flagsChanged { return }
        
        let previousCount = self.keyCodes.count
        self.keyCodes = []
        if event.modifierFlags.contains(.control) { self.keyCodes.append(59) }
        if event.modifierFlags.contains(.shift) { self.keyCodes.append(60) }
        if event.modifierFlags.contains(.command) { self.keyCodes.append(55) }
        if event.modifierFlags.contains(.option) { self.keyCodes.append(58) }
        
        if let modifierKeys = self.modifierKeys {
            if !self.keyCodes.isEmpty && self.keyCodes.count >= previousCount && self.keyCodes.allSatisfy({ modifierKeys.contains($0) }) {
                self.pendingValue = self.keyCodes
            }
        } else if event.type == .keyDown {
            self.keyCodes.append(event.keyCode)
            guard PopupHotKey(self.keyCodes) != nil else {
                self.pendingValue = self.value
                self.valueField?.stringValue = localizedString("Unavailable")
                return
            }
            self.pendingValue = self.keyCodes
        }
        
        let list = self.modifierKeys != nil || self.keyCodes.isEmpty ? self.pendingValue : self.keyCodes
        self.valueField?.stringValue = self.parseValue(list)
    }
    
    private func parseValue(_ list: [UInt16]) -> String {
        return list.compactMap { self.keyName(virtualKeyCode: $0) }.joined(separator: " + ")
    }
    
    private func keyName(virtualKeyCode: UInt16) -> String? {
        if virtualKeyCode == 59 {
            return "Control"
        } else if virtualKeyCode == 60 {
            return "Shift"
        } else if virtualKeyCode == 55 {
            return "Command"
        } else if virtualKeyCode == 58 {
            return "Option"
        }
        
        let maxNameLength = 4
        var nameBuffer = [UniChar](repeating: 0, count: maxNameLength)
        var nameLength = 0
        
        let modifierKeys = UInt32(alphaLock >> 8) & 0xFF // Caps Lock
        var deadKeys: UInt32 = 0
        let keyboardType = UInt32(LMGetKbdType())
        
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            NSLog("Could not get keyboard layout data")
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let osStatus = layoutData.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress, virtualKeyCode, UInt16(kUCKeyActionDown),
                           modifierKeys, keyboardType, UInt32(kUCKeyTranslateNoDeadKeysMask),
                           &deadKeys, maxNameLength, &nameLength, &nameBuffer)
        }
        guard osStatus == noErr else {
            NSLog("Code: 0x%04X  Status: %+i", virtualKeyCode, osStatus)
            return nil
        }
        
        return  String(utf16CodeUnits: nameBuffer, count: nameLength)
    }
}
