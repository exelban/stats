//
//  module.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 09/04/2020.
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public struct module_c {
    public var name: String
    public var icon: NSImage?
    
    public var defaultState: Bool = false
    internal var defaultWidget: widget_t = .unknown
    internal var availableWidgets: [widget_t] = []
    
    internal var widgetsConfig: NSDictionary = NSDictionary()
    internal var settingsConfig: NSDictionary = NSDictionary()
    internal var previewConfig: NSDictionary = NSDictionary()
    internal var summaryConfig: NSDictionary = NSDictionary()
    
    public var hasPreview: Bool { self.previewConfig["available"] as? Bool ?? false }
    public var hasSummary: Bool { self.summaryConfig["menu_bar"] as? Bool ?? false }
    
    init(in path: String) {
        let dict: NSDictionary = NSDictionary(contentsOfFile: path)!
        
        if let name = dict["Name"] as? String {
            self.name = name
        } else {
            fatalError("failed to initialize module, name is missing")
        }
        
        if let state = dict["State"] as? Bool {
            self.defaultState = state
        }
        if let symbol = dict["Symbol"] as? String {
            self.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        if self.icon == nil, let symbol = dict["AlternativeSymbol"] as? String {
            self.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        
        if let widgetsDict = dict["Widgets"] as? NSDictionary {
            var list: [String: Int] = [:]
            self.widgetsConfig = widgetsDict
            
            for widgetName in widgetsDict.allKeys {
                if let widget = widget_t(rawValue: widgetName as! String) {
                    let widgetDict = widgetsDict[widgetName as! String] as! NSDictionary
                    if widgetDict["Default"] as! Bool {
                        self.defaultWidget = widget
                    }
                    var order = 0
                    if let o = widgetDict["Order"] as? Int {
                        order = o
                    }
                    
                    list[widgetName as! String] = order
                }
            }
            
            self.availableWidgets = list.sorted(by: { $0.1 < $1.1 }).map{ (widget_t(rawValue: $0.key) ?? .unknown) }
        }
        
        if let settingsDict = dict["Settings"] as? NSDictionary {
            self.settingsConfig = settingsDict
        }
        
        if let previewDict = dict["Preview"] as? NSDictionary {
            self.previewConfig = previewDict
        }
        
        if let summaryDict = dict["Summary"] as? NSDictionary {
            self.summaryConfig = summaryDict
        }
    }
}

open class Module {
    public var config: module_c
    
    public var available: Bool = false
    private let enabledLock = NSLock()
    private var _enabled: Bool = false
    public var enabled: Bool {
        get { self.enabledLock.withLock { self._enabled } }
        set { self.enabledLock.withLock { self._enabled = newValue } }
    }
    
    public var menuBar: MenuBar
    public var window: Window? = nil
    public let portal: Portal_p?
    public var portalVisible: Bool = false {
        didSet {
            if self.enabled {
                self.updateReaderVisibility()
            }
        }
    }
    
    public var name: String { self.config.name }
    public var combinedPosition: Int {
        get { Store.shared.int(key: "\(self.name)_position", defaultValue: 0) }
        set { Store.shared.set(key: "\(self.name)_position", value: newValue) }
    }
    public var userDefaults: UserDefaults? = UserDefaults(suiteName: "\(Bundle.main.object(forInfoDictionaryKey: "TeamId") as! String).eu.exelban.Stats.widgets")
    
    public var popupKeyboardShortcut: [UInt16] { self.popupView?.keyboardShortcut ?? [] }
    
    public let moduleType: ModuleType
    
    private var settingsView: Settings_v? = nil
    private var popup: PopupWindow? = nil
    private var popupView: Popup_p? = nil
    private var notificationsView: NotificationsWrapper? = nil
    private var previewView: PreviewWrapper? = nil
    
    private let log: NextLog
    private var readers: [Reader_p] = []
    private var popupVisible = false
    private var settingsVisible = false
    
    public var summaryCallback: ((ModuleType, Double?) -> Void)? = nil
    
    private var pauseState: Bool {
        get { Store.shared.bool(key: "pause", defaultValue: false) }
        set { Store.shared.set(key: "pause", value: newValue) }
    }
    
    public init(
        moduleType: ModuleType,
        popup: Popup_p? = nil,
        settings: Settings_v? = nil,
        portal: Portal_p? = nil,
        notifications: NotificationsWrapper? = nil,
        preview: PreviewWrapper? = nil
    ) {
        self.moduleType = moduleType
        self.portal = portal
        self.config = module_c(in: Bundle(for: type(of: self)).path(forResource: "config", ofType: "plist")!)
        
        self.log = NextLog.shared.copy(category: self.config.name)
        self.settingsView = settings
        self.popupView = popup
        self.notificationsView = notifications
        self.previewView = preview
        self.menuBar = MenuBar(moduleName: self.config.name)
        self.available = self.isAvailable()
        self.enabled = Store.shared.bool(key: "\(self.config.name)_state", defaultValue: self.config.defaultState)
        self.userDefaults?.set(self.enabled, forKey: "\(self.config.name)_state")
        
        if !self.available {
            debug("Module is not available", log: self.log)
            
            if self.enabled {
                self.enabled = false
                Store.shared.set(key: "\(self.config.name)_state", value: false)
            }
            
            return
        } else if self.pauseState {
            self.disable()
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForMouseDownInSettings), name: .clickInSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForModuleToggle), name: .toggleModule, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForPopupToggle), name: .togglePopup, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForToggleWidget), name: .toggleWidget, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForWindowOpen), name: .openWindow, object: nil)
        
        // swiftlint:disable empty_count
        if self.config.widgetsConfig.count != 0 {
            // swiftlint:enable empty_count
            self.initWidgets()
        } else {
            debug("Module started without widget", log: self.log)
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    // create the settings window when first opened
    public func ensureSettingsWindow() -> Window? {
        guard self.available else { return nil }
        if let window = self.window { return window }
        
        self.window = Window(
            config: self.config,
            widgets: self.menuBar.widgets,
            modulePreview: self.previewView,
            moduleSettings: self.settingsView,
            popupSettings: self.popupView,
            notificationsSettings: self.notificationsView
        )
        self.window?.setState(self.enabled)
        
        return self.window
    }
    
    // load function which call when app start
    public func mount() {
        guard self.enabled else { return }
        self.startReaders()
        self.menuBar.enable()
    }
    
    // disable module
    public func unmount() {
        self.enabled = false
        self.available = false
    }
    
    // terminate function which call before app termination
    public func terminate() {
        self.willTerminate()
        self.readers.forEach{
            $0.stop()
            $0.terminate()
        }
        self.menuBar.disable()
        debug("Module terminated", log: self.log)
    }
    
    // function to call before module terminate
    open func willTerminate() {}
    
    // set module state to enabled
    public func enable() {
        guard self.available else { return }
        
        self.enabled = true
        Store.shared.set(key: "\(self.config.name)_state", value: true)
        self.userDefaults?.set(true, forKey: "\(self.config.name)_state")
        self.startReaders()
        self.menuBar.enable()
        self.window?.setState(self.enabled)
        debug("Module enabled", log: self.log)
    }
    
    // set module state to disabled
    public func disable() {
        guard self.available else { return }
        
        self.enabled = false
        self.summaryCallback(nil)
        if !self.pauseState { // omit saving the disable state when toggle by pause, need for resume state restoration
            Store.shared.set(key: "\(self.config.name)_state", value: false)
            self.userDefaults?.set(false, forKey: "\(self.config.name)_state")
        }
        self.readers.forEach {
            $0.lock()
            $0.stop()
        }
        self.popupVisible = false
        self.menuBar.disable()
        self.window?.setState(self.enabled)
        self.popup?.setIsVisible(false)
        debug("Module disabled", log: self.log)
    }
    
    public func setReaders(_ list: [Reader_p?]) {
        self.readers = list.filter({ $0 != nil }).map({ $0! as Reader_p })
    }
    
    public func summaryCallback(_ value: Double?) {
        guard self.config.hasSummary else { return }
        
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.summaryCallback?(self.moduleType, value)
        }
    }
    
    // determine if module is available (can be overrided in module)
    open func isAvailable() -> Bool { return true }
    
    // load the widget and set up. Calls when module init
    private func initWidgets() {
        guard self.available else { return }
        
        self.config.availableWidgets.forEach { (widgetType: widget_t) in
            if let widget = widgetType.new(
                module: self.config.name,
                config: self.config.widgetsConfig,
                defaultWidget: self.config.defaultWidget,
                icon: self.config.icon
            ) {
                self.menuBar.append(widget)
            }
        }
    }
    
    // call when popup appear/disappear
    private func popupVisibilityCallback(_ state: Bool) {
        self.popupVisible = state
        self.updateReaderVisibility()
    }
    
    @objc private func listenForWindowOpen(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        self.settingsVisible = state && (notification.userInfo?["module"] as? String == self.config.name)
        self.updateReaderVisibility()
    }
    
    private func readerHasVisibleConsumer(_ reader: Reader_p) -> Bool {
        // Regular readers can enter sleep mode while a view is already open.
        let shared = reader.sleep || (!reader.popup && !reader.preview)
        return self.enabled && (
            (self.popupVisible && (reader.popup || shared)) ||
            (self.portalVisible && shared) ||
            (self.settingsVisible && (reader.preview || shared))
        )
    }
    
    private func startReaders() {
        self.readers.forEach { reader in
            reader.initStoreValues(title: self.config.name)
            if self.readerHasVisibleConsumer(reader) {
                reader.unlock()
            } else {
                reader.lock()
            }
            reader.start()
        }
    }
    
    private func updateReaderVisibility() {
        self.readers.forEach { reader in
            let visible = self.readerHasVisibleConsumer(reader)
            if visible {
                reader.unlock()
            } else {
                reader.lock()
            }
            guard reader.popup || reader.preview || reader.sleep else { return }
            
            if visible {
                reader.initStoreValues(title: self.config.name)
                reader.start()
            } else {
                reader.pause()
            }
        }
    }
    
    @objc private func listenForPopupToggle(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String,
              let buttonOrigin = notification.userInfo?["origin"] as? CGPoint,
              let buttonCenter = notification.userInfo?["center"] as? CGFloat,
              self.config.name == name else {
            return
        }
        
        if self.popup?.isVisible != true, let view = self.popupView as? PopupWrapper {
            view.prepareForDisplay()
        }
        if self.popup == nil {
            self.popup = PopupWindow(title: self.config.name, module: self.moduleType, view: self.popupView, visibilityCallback: self.popupVisibilityCallback)
        }
        guard let popup = self.popup else { return }
        
        var reopen: Bool = false
        if let widget = notification.userInfo?["widget"] as? widget_t {
            reopen = popup.openedBy != nil && popup.openedBy != widget
            popup.openedBy = widget
        }
        
        if !popup.occlusionState.contains(.visible) || reopen {
            popup.contentView?.invalidateIntrinsicContentSize()
            
            let windowCenter = popup.contentView!.intrinsicContentSize.width / 2
            var x = buttonOrigin.x - windowCenter + buttonCenter
            let y = buttonOrigin.y - popup.contentView!.intrinsicContentSize.height - 3
            
            let buttonPoint = NSPoint(x: buttonOrigin.x + buttonCenter, y: buttonOrigin.y)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(buttonPoint) }) ?? NSScreen.main {
                if x + popup.contentView!.intrinsicContentSize.width > screen.frame.maxX {
                    x = screen.frame.maxX - popup.contentView!.intrinsicContentSize.width - 3
                }
                if x < screen.frame.minX {
                    x = screen.frame.minX + 3
                }
            }
            
            popup.show(at: NSPoint(x: x, y: y))
        } else {
            popup.locked = false
            popup.openedBy = nil
            popup.setIsVisible(false)
        }
    }
    
    @objc private func listenForModuleToggle(_ notification: Notification) {
        if let name = notification.userInfo?["module"] as? String {
            if name == self.config.name {
                if let state = notification.userInfo?["state"] as? Bool {
                    if state && !self.enabled {
                        self.enable()
                    } else if !state && self.enabled {
                        self.disable()
                    }
                } else {
                    if self.enabled {
                        self.disable()
                    } else {
                        self.enable()
                    }
                }
            }
            
            if self.pauseState == true {
                self.pauseState = false
                NotificationCenter.default.post(name: .pause, object: nil, userInfo: ["state": false])
            }
        }
    }
    
    @objc private func listenForMouseDownInSettings() {
        if let popup = self.popup, popup.isVisible && !popup.locked {
            self.popup?.setIsVisible(false)
        }
    }
    
    @objc private func listenForToggleWidget(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String, name == self.config.name else {
            return
        }
        if !self.enabled && self.menuBar.widgets.contains(where: { $0.isActive }) {
            NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": self.config.name, "state": true])
        }
    }
}
