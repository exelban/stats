//
//  Date.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 28/12/2026.
//  Using Swift 6.0.
//  Running on macOS 27.3.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public class DateWidget: WidgetWrapper {
    private let preview: Bool
    private var weekdayState: String = "hidden"
    private var boxState: Bool = true
    private var frameState: Bool = false
    
    private var day: String = ""
    private var weekday: String = ""
    
    private var boxSettingsView: NSSwitch? = nil
    private var frameSettingsView: NSSwitch? = nil
    
    public init(title: String, preview: Bool = false) {
        self.preview = preview
        
        super.init(.date, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: 25 + (2*Constants.Widget.margin.x),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        
        if preview {
            self.day = "30"
            self.weekday = "MON"
            self.weekdayState = "above"
        } else {
            self.weekdayState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_weekday", defaultValue: self.weekdayState)
            self.boxState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_box", defaultValue: self.boxState)
            self.frameState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_frame", defaultValue: self.frameState)
        }
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        var day: String = ""
        var weekday: String = ""
        self.stateLock.withLock {
            day = self.day
            weekday = self.weekday
        }
        
        guard !day.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let color = !self.preview && self.isDarkMode ? NSColor.white : NSColor.black
        let rect = self.bounds.insetBy(dx: Constants.Widget.margin.x, dy: max(0, (self.bounds.height-20)/2))
        
        let cutout = self.boxState && !self.preview
        if cutout {
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        
        if self.boxState || self.frameState {
            let inset: CGFloat = self.frameState ? 0.5 : 0
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: 4, yRadius: 4)
            color.set()
            if self.boxState {
                box.fill()
            } else {
                box.lineWidth = 1
                box.stroke()
            }
        }
        
        if cutout {
            ctx.setBlendMode(.destinationOut)
        }
        let textColor = self.preview ? NSColor.white : color
        let scale = rect.height / 20
        if self.weekdayState == "hidden" || weekday.isEmpty {
            self.drawText(day, size: 14*scale, y: rect.midY, color: textColor)
        } else {
            let direction: CGFloat = self.weekdayState == "above" ? 1 : -1
            let dayScale = self.frameState ? scale*0.85 : scale
            self.drawText(day, size: 12*dayScale, y: rect.midY - direction*3.5*dayScale, color: textColor)
            self.drawText(weekday, size: 7*scale, y: rect.midY + direction*5*scale, color: textColor)
        }
        
        if cutout {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }
    
    private func drawText(_ value: String, size: CGFloat, y: CGFloat, color: NSColor) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .regular),
            .foregroundColor: color
        ]
        let width = self.bounds.width - (2*Constants.Widget.margin.x) - 4
        var textSize = value.size(withAttributes: attributes)
        if textSize.width > width {
            attributes[.font] = NSFont.systemFont(ofSize: size*width/textSize.width, weight: .regular)
            textSize = value.size(withAttributes: attributes)
        }
        value.draw(at: CGPoint(x: self.bounds.midX - textSize.width/2, y: y - textSize.height/2), withAttributes: attributes)
    }
    
    public func setValue(day: String, weekday: String) {
        let updated = self.stateLock.withLock { () -> Bool in
            guard self.day != day || self.weekday != weekday else { return false }
            self.day = day
            self.weekday = weekday
            return true
        }
        guard updated else { return }
        self.redraw()
    }
    
    // MARK: - Settings
    
    public override func settings() -> NSView {
        let view = SettingsContainerView()
        
        let weekday = self.selectView(
            action: #selector(self.toggleWeekday),
            items: [
                KeyValue_t(key: "hidden", value: "Hidden"),
                KeyValue_t(key: "above", value: "Above"),
                KeyValue_t(key: "below", value: "Below")
            ],
            selected: self.weekdayState
        )
        weekday.selectItem(at: weekday.indexOfItem(withRepresentedObject: self.weekdayState))
        
        let box = self.switchView(
            action: #selector(self.toggleBox),
            state: self.boxState
        )
        self.boxSettingsView = box
        let frame = self.switchView(
            action: #selector(self.toggleFrame),
            state: self.frameState
        )
        self.frameSettingsView = frame
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Weekday"), component: weekday),
            PreferencesRow(localizedString("Box"), component: box),
            PreferencesRow(localizedString("Frame"), component: frame)
        ]))
        
        return view
    }
    
    @objc private func toggleWeekday(_ sender: NSPopUpButton) {
        guard let key = sender.selectedItem?.representedObject as? String else { return }
        self.weekdayState = key
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_weekday", value: key)
        self.redraw()
    }
    
    @objc private func toggleBox(_ sender: NSControl) {
        self.boxState = controlState(sender)
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_box", value: self.boxState)
        
        if self.frameState {
            self.frameSettingsView?.state = .off
            self.frameState = false
            Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_frame", value: self.frameState)
        }
        
        self.redraw()
    }
    
    @objc private func toggleFrame(_ sender: NSControl) {
        self.frameState = controlState(sender)
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_frame", value: self.frameState)
        
        if self.boxState {
            self.boxSettingsView?.state = .off
            self.boxState = false
            Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_box", value: self.boxState)
        }
        
        self.redraw()
    }
}
