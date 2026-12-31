//
//  main.swift
//  GPU
//
//  Created by Serhiy Mytrovtsiy on 17/08/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public typealias GPU_type = String
public enum GPU_types: GPU_type {
    case unknown = ""
    
    case integrated = "i"
    case external = "e"
    case discrete = "d"
}

public struct GPU_Info: Codable {
    public let id: String
    public let type: GPU_type
    
    public let IOClass: String
    public let model: String
    
    public var state: Bool = true
    
    public var utilization: Double? = nil
    public var renderUtilization: Double? = nil
    public var tilerUtilization: Double? = nil
    public var aneUtilization: Double? = nil
    
    public var fps: Double? = nil
    
    public var memory: Double? = nil
    public var memoryLimit: Double? = nil
    
    var historyID: String {
        self.id.isEmpty ? "\(self.IOClass):\(self.model)" : self.id
    }
    
    init(id: String, type: GPU_type, IOClass: String, model: String, utilization: Double? = nil, render: Double? = nil, tiler: Double? = nil) {
        self.id = id
        self.type = type
        self.IOClass = IOClass
        self.model = model
        self.utilization = utilization
        self.renderUtilization = render
        self.tilerUtilization = tiler
    }
    
    public func remote() -> String {
        var id = self.id
        if self.id.isEmpty {
            id = "0"
        }
        let memory = self.memory.flatMap { UInt64(exactly: $0) }.map(String.init) ?? ""
        return "\(id),1,\(self.utilization ?? 0),\(self.renderUtilization ?? 0),\(self.tilerUtilization ?? 0),,\(memory)"
    }
}

public class GPUs: Codable, RemoteType, HistoryValues {
    private var queue: DispatchQueue = DispatchQueue(label: "eu.exelban.Stats.GPU.SynchronizedArray")
    
    private var _list: [GPU_Info] = []
    public var list: [GPU_Info] {
        get { self.queue.sync { self._list } }
        set { self.queue.sync { self._list = newValue } }
    }
    
    enum CodingKeys: String, CodingKey {
        case list
    }
    
    required public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.list = try container.decode(Array<GPU_Info>.self, forKey: CodingKeys.list)
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.list, forKey: .list)
    }
    
    init() {}
    
    internal func active() -> [GPU_Info] {
        return self.list.filter{ $0.state && $0.utilization != nil }.sorted{ $0.utilization ?? 0 > $1.utilization ?? 0 }
    }
    
    public var historyValues: [String: Double] {
        var values: [String: Double] = [:]
        for gpu in self.active() {
            let id = gpu.historyID
            values["\(id).utilization"] = gpu.utilization
            values["\(id).ane"] = gpu.aneUtilization
            values["\(id).memory"] = gpu.memory
            values["\(id).fps"] = gpu.fps.map { $0/100 }
        }
        return values
    }
    
    public func remote() -> String? {
        let list = self.list
        var string = "\(list.count)"
        for v in list {
            string += ",\(v.remote())"
        }
        string += "$"
        return string
    }
}

public class GPU: Module {
    private let popupView: Popup
    private let settingsView: Settings
    private let portalView: Portal
    private let notificationsView: Notifications
    private let previewView: Preview
    
    private var infoReader: InfoReader? = nil
    private var processReader: ProcessReader? = nil
    
    private var selectedGPU: String = ""
    
    private var showType: Bool {
        Store.shared.bool(key: "\(self.config.name)_showType", defaultValue: false)
    }
    
    private var systemWidgetsUpdatesState: Bool {
        self.userDefaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false
    }
    
    private var textValue: String {
        Store.shared.string(key: "\(self.name)_textWidgetValue", defaultValue: "$usage - $fps")
    }
    
    public init() {
        self.popupView = Popup(.GPU)
        self.settingsView = Settings(.GPU)
        self.portalView = Portal(.GPU, height: 70)
        self.notificationsView = Notifications(.GPU)
        self.previewView = Preview(.GPU)
        
        super.init(
            moduleType: .GPU,
            popup: self.popupView,
            settings: self.settingsView,
            portal: self.portalView,
            notifications: self.notificationsView,
            preview: self.previewView,
        )
        guard self.available else { return }
        
        self.infoReader = InfoReader(.GPU, history: true) { [weak self] value in
            self?.infoCallback(value)
        }
        #if arch(arm64)
        self.processReader = ProcessReader(.GPU) { [weak self] value in
            self?.popupView.processCallback(value)
            self?.previewView.processCallback(value)
        }
        #endif
        self.selectedGPU = Store.shared.string(key: "\(self.config.name)_gpu", defaultValue: self.selectedGPU)
        
        self.settingsView.selectedGPUHandler = { [weak self] value in
            self?.selectedGPU = value
            self?.infoReader?.read()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.infoReader?.setInterval(value)
        }
        self.settingsView.callback = { [weak self] in
            self?.infoReader?.read()
        }
        self.settingsView.callbackWhenUpdateNumberOfProcesses = { [weak self] in
            guard let self else { return }
            self.popupView.numberOfProcessesUpdated()
            self.previewView.numberOfProcessesUpdated()
            DispatchQueue.global(qos: .background).async { [weak self] in
                self?.processReader?.read()
            }
        }
        self.settingsView.setTopInterval = { [weak self] value in
            self?.processReader?.setInterval(value)
        }
        
        self.setReaders([self.infoReader, self.processReader])
    }
    
    private func infoCallback(_ raw: GPUs?) {
        guard let value = raw, !value.list.isEmpty, self.enabled else {
            self.summaryCallback(nil)
            return
        }
        
        self.settingsView.setList(value)
        
        let activeGPUs = value.active()
        guard let activeGPU = activeGPUs.first(where: { $0.state }) ?? activeGPUs.first else {
            self.summaryCallback(nil)
            return
        }
        let selectedGPU: GPU_Info = activeGPUs.first{ $0.model == self.selectedGPU } ?? activeGPU
        guard let utilization = selectedGPU.utilization else {
            self.summaryCallback(nil)
            return
        }
        self.summaryCallback(utilization)
        
        self.popupView.loadCallback(selectedGPU)
        self.portalView.callback(selectedGPU)
        self.notificationsView.usageCallback(utilization)
        self.previewView.loadCallback(selectedGPU)
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                widget.setValue(utilization)
                widget.setTitle(self.showType ? "\(selectedGPU.type)GPU" : nil)
            case let widget as LineChart: widget.setValue(utilization)
            case let widget as BarChart: widget.setValue([[ColorValue(utilization)]])
            case let widget as Tachometer:
                widget.setValue([
                    ColorValue(utilization, color: NSColor.systemBlue)
                ])
            case let widget as TextWidget:
                var text = "\(self.textValue)"
                let pairs = TextWidget.parseText(text)
                pairs.forEach { pair in
                    var replacement: String? = nil
                    
                    switch pair.key {
                    case "$usage": replacement = "\(Int(utilization*100))%"
                    case "$render": replacement = "\(Int((selectedGPU.renderUtilization ?? 0)*100))%"
                    case "$tiler": replacement = "\(Int((selectedGPU.tilerUtilization ?? 0)*100))%"
                    case "$ane": replacement = "\(Int((selectedGPU.aneUtilization ?? 0)*100))%"
                    case "$memory": replacement = Units(bytes: Int64(selectedGPU.memory ?? 0)).getReadableMemory(style: .memory)
                    case "$fps": replacement = "\(Int((selectedGPU.fps ?? 0).rounded()))"
                    default: return
                    }
                    
                    if let replacement {
                        let key = pair.value.isEmpty ? pair.key : "\(pair.key).\(pair.value)"
                        text = text.replacingOccurrences(of: key, with: replacement)
                    }
                }
                widget.setValue(text)
            default: break
            }
        }
        
        if self.systemWidgetsUpdatesState {
            SystemWidgetUpdates.shared.update(selectedGPU, key: "GPU@InfoReader", kinds: [GPU_entry.kind, "UnitedWidget"], defaults: self.userDefaults)
        }
    }
}
