//
//  main.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 17/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public class Sensors: Module {
    private var sensorsReader: SensorsReader?
    private let popupView: Popup
    private let settingsView: Settings
    private let portalView: Portal
    private let notificationsView: Notifications
    private let previewView: Preview
    
    public init() {
        self.settingsView = Settings(.sensors)
        self.popupView = Popup()
        self.portalView = Portal(.sensors)
        self.notificationsView = Notifications(.sensors)
        self.previewView = Preview(.sensors)
        
        super.init(
            moduleType: .sensors,
            popup: self.popupView,
            settings: self.settingsView,
            portal: self.portalView,
            notifications: self.notificationsView,
            preview: self.previewView
        )
        guard self.available else { return }
        
        self.sensorsReader = SensorsReader(.sensors, history: true) { [weak self] value in
            self?.usageCallback(value)
        }
        
        self.setupSensors()
        
        self.settingsView.callback = { [weak self] in
            self?.sensorsReader?.read()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.sensorsReader?.setInterval(value)
        }
        self.settingsView.HIDcallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.HIDCallback()
                DispatchQueue.main.async {
                    self?.setupSensors()
                }
            }
        }
        self.settingsView.unknownCallback = { [weak self] in
            DispatchQueue.main.async {
                self?.setupSensors()
            }
        }
        
        self.setReaders([self.sensorsReader])
    }
    
    public override func willTerminate() {
        guard SMCHelper.shared.isActive(), let reader = self.sensorsReader else { return }
        
        reader.list.sensors.filter({ $0 is Fan }).forEach { (s: Sensor_p) in
            if let f = s as? Fan, let mode = f.customMode {
                if !mode.isAutomatic {
                    SMCHelper.shared.setFanMode(f.id, mode: FanMode.automatic.rawValue)
                }
            }
        }
    }
    
    private func setupSensors() {
        let sensors = self.sensorsReader?.list.sensors
        self.settingsView.setList(sensors)
        self.popupView.setup(sensors)
        self.portalView.setup(sensors)
        self.notificationsView.setup(sensors)
    }
    
    private func usageCallback(_ raw: Sensors_List?) {
        guard let value = raw, self.enabled else { return }
        
        let sensors = value.sensors
        let settings = Store.shared.snapshot()
        let selectedSensor = settings.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: "Average System Total")
        let fanValueState = FanValue(rawValue: settings.string(key: "\(self.config.name)_fanValue", defaultValue: "percentage")) ?? .percentage
        
        self.popupView.usageCallback(sensors)
        self.previewView.usageCallback(Sensors_List.previewSensors(sensors, settings: settings))
        self.portalView.usageCallback(sensors)
        self.notificationsView.usageCallback(sensors, settings: settings)
        
        let activeWidgets = self.menuBar.activeWidgets
        self.sensorsReader?.sleepMode(state: activeWidgets.contains(where: {$0.item is Label}) && activeWidgets.count == 1)
        
        activeWidgets.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                if let active = sensors.first(where: { $0.key == selectedSensor }) {
                    var value: Double = active.localValue/100
                    var unit: String = active.miniUnit
                    if let fan = active as? Fan, fanValueState == .percentage {
                        value = Double(fan.percentage)/100
                        unit = "%"
                    }
                    if value > 999 {
                        unit = ""
                    }
                    widget.setValue(value)
                    widget.setSuffix(unit)
                }
            case let widget as StackWidget:
                var list: [Stack_t] = []
                
                sensors.forEach { (s: Sensor_p) in
                    if s.state(in: settings) {
                        var value = s.formattedMiniValue
                        if let f = s as? Fan {
                            if fanValueState == .percentage {
                                value = "\(f.percentage)%"
                            }
                        }
                        list.append(Stack_t(key: s.key, value: value))
                    }
                }
                
                widget.setValues(list)
            case let widget as BarChart:
                var flatList: [[ColorValue]] = []
                sensors.filter{ $0 is Fan }.forEach { (s: Sensor_p) in
                    if s.state(in: settings), let f = s as? Fan {
                        flatList.append([ColorValue(Double(f.percentage) / 100)])
                    }
                }
                widget.setValue(flatList)
            case let widget as IconWidget:
                widget.setValue(sensors.contains(where: { $0 is Fan && !$0.isComputed && $0.value > 0 }))
            default: break
            }
        }
    }
}
