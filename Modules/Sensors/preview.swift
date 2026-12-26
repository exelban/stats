//
//  preview.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 23/12/2026.
//  Using Swift 6.0.
//  Running on macOS 27.3.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Preview: PreviewWrapper {
    private var latestUsage: [Sensor_p]?
    private let chartHistory = LineChartData(capacity: 600)
    private var readings: [String: SensorReading] = [:]
    private var initialized: Bool = false
    
    private var usageSection: PreferencesSection? = nil
    private var temperatures: [TemperatureView] = []
    
    private var selectedSensor: String?
    private var sensorSelector: NSPopUpButton? = nil
    private var historyControl: PreviewHistoryControl? = nil
    private var chart: LineChartView? = nil
    private var sensors: SensorListView? = nil
    
    public init(_ module: ModuleType) {
        super.init(type: module)
    }
    
    public override func loadContent() {
        let usage = PreferencesSection([self.usageView()])
        usage.isHidden = true
        self.addArrangedSubview(usage)
        self.usageSection = usage
        
        let selector = NSPopUpButton()
        selector.controlSize = .small
        selector.font = .systemFont(ofSize: 11)
        selector.autoenablesItems = false
        selector.target = self
        selector.action = #selector(self.selectSensor)
        selector.widthAnchor.constraint(equalToConstant: 151).isActive = true
        self.sensorSelector = selector
        
        let control = PreviewHistoryControl(self.module, reader: SensorsReader.self) { [weak self] history in
            guard let self else { return }
            self.chart?.setHistory(history, field: self.selectedSensor ?? "")
            self.sensors?.setHistory(history)
        }
        self.historyControl = control
        let controls = NSStackView(views: [selector, control])
        self.addArrangedSubview(PreferencesSection(title: localizedString("History"), accessory: controls, [self.historyView()]))
        
        let sensors = SensorListView()
        self.sensors = sensors
        self.addArrangedSubview(PreferencesSection([sensors]))
        
        self.addArrangedSubview(NSView())
        
        if let value = self.latestUsage { self.renderUsage(value) }
    }
    
    public override func unloadContent() {
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.usageSection = nil
        self.temperatures.removeAll()
        self.sensorSelector = nil
        self.historyControl = nil
        self.chart = nil
        self.sensors = nil
        self.initialized = false
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func usageView() -> NSView {
        let view = NSStackView()
        view.distribution = .fillEqually
        view.orientation = .horizontal
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 100).isActive = true
        view.edgeInsets = NSEdgeInsets(
            top: Constants.Settings.margin,
            left: Constants.Settings.margin,
            bottom: Constants.Settings.margin,
            right: Constants.Settings.margin
        )
        view.spacing = Constants.Settings.margin
        
        for i in 0..<3 {
            let temperature = TemperatureView(separator: i != 0)
            self.temperatures.append(temperature)
            view.addArrangedSubview(temperature)
        }
        
        return view
    }
    
    private func historyView() -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = Constants.Settings.margin*2
        view.heightAnchor.constraint(equalToConstant: 140).isActive = true
        
        let chart = LineChartView(history: self.chartHistory)
        chart.setLegend(x: true, y: true)
        self.chart = chart
        view.addArrangedSubview(chart)
        
        return view
    }
    
    internal func usageCallback(_ value: [Sensor_p]) {
        let date = Date()
        DispatchQueue.main.async(execute: {
            var keys: Set<String> = []
            let sensors = value.filter { keys.insert($0.key).inserted }
            if let previous = self.latestUsage, !previous.elementsEqual(sensors, by: { $0.key == $1.key }) {
                self.initialized = false
                self.readings = self.readings.filter { keys.contains($0.key) }
            }
            self.latestUsage = sensors
            for sensor in sensors {
                let reading = self.readings[sensor.key] ?? SensorReading(sensor)
                let sample = DoubleValue(sensor.previewValue / 100, at: date)
                reading.update(sensor, sample: sample)
                self.readings[sensor.key] = reading
                if sensor.key == self.selectedSensor {
                    self.chartHistory.append(sample)
                }
            }
            self.chart?.historyUpdated()
            self.historyControl?.updateHistory()
            guard self.contentLoaded else { return }
            self.renderUsage(sensors)
        })
    }
    
    private func renderUsage(_ value: [Sensor_p]) {
        guard (self.window?.isVisible ?? false) || !self.initialized else { return }
        if !self.initialized {
            let types: [SensorType] = [.fan, .temperature, .voltage, .current, .power, .energy]
            let grouped = Dictionary(grouping: value.compactMap { self.readings[$0.key] }) { $0.sensor.type }
            let groups = types.compactMap { type in
                grouped[type].map { ReadingGroup(type: type, readings: $0) }
            }
            self.sensors?.groups = groups
            
            let temperatures = grouped[.temperature] ?? []
            let preferred = [
                self.readings["Average CPU"] ?? temperatures.first { $0.sensor.group == .CPU },
                self.readings["Average GPU"] ?? temperatures.first { $0.sensor.group == .GPU },
                self.readings["TB1T"] ?? self.readings["gas gauge battery"] ?? self.readings["Average SOC"]
            ].compactMap { $0 }
            let summary = preferred + temperatures.filter { !preferred.contains($0) }
            self.usageSection?.isHidden = summary.isEmpty
            for (i, view) in self.temperatures.enumerated() {
                view.isHidden = !summary.indices.contains(i)
                view.reading = view.isHidden ? nil : summary[i]
            }
            
            self.setupSelector(groups, selected: summary.first ?? groups.first?.readings.first)
            self.initialized = true
        }
        
        self.temperatures.forEach { $0.update() }
        self.sensors?.update()
    }
    
    private func setupSelector(_ groups: [ReadingGroup], selected: SensorReading?) {
        guard let selector = self.sensorSelector else { return }
        selector.removeAllItems()
        let selection = self.selectedSensor.flatMap { self.readings[$0] } ?? selected
        for group in groups {
            let title = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
            title.isEnabled = false
            selector.menu?.addItem(title)
            for reading in group.readings {
                let item = NSMenuItem(title: reading.sensor.name, action: nil, keyEquivalent: "")
                item.representedObject = reading.sensor.key
                item.indentationLevel = 1
                selector.menu?.addItem(item)
                if reading === selection { selector.select(item) }
            }
        }
        self.selectSensor()
    }
    
    @objc private func selectSensor() {
        guard let chart = self.chart else { return }
        guard let key = self.sensorSelector?.selectedItem?.representedObject as? String, let reading = self.readings[key] else {
            self.selectedSensor = nil
            self.chartHistory.setPoints([])
            self.chartHistory.resize(600)
            chart.setHistory(nil, field: "")
            return
        }
        if self.selectedSensor != key {
            self.selectedSensor = key
            self.chartHistory.setPoints(reading.history.snapshot().compactMap { $0 })
            self.chartHistory.resize(reading.history.capacity)
            chart.historyUpdated()
        }
        let sensor = reading.sensor
        let fan = sensor.type == .fan
        let legend = fan || (sensor.type == .temperature && UnitTemperature.current == .celsius)
        chart.setSuffix(fan ? "%" : sensor.unit)
        chart.setLegend(x: true, y: legend)
        chart.setScale(legend ? .none : .linear)
        chart.setToolTipFunc { value in reading.format(value.value * 100) }
        self.historyControl?.updateHistory(refresh: true)
    }
}

private class TemperatureView: NSView {
    private let titleField = LabelField()
    private let valueField = ValueField(size: 24)
    private let rangeField = LabelField(size: 11)
    
    var reading: SensorReading?
    
    public init(separator: Bool) {
        super.init(frame: .zero)
        
        self.valueField.font = .monospacedDigitSystemFont(ofSize: 24, weight: .medium)
        let view = NSStackView(views: [self.titleField, self.valueField, self.rangeField])
        view.orientation = .vertical
        view.alignment = .centerX
        view.spacing = 4
        view.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(view)
        view.centerXAnchor.constraint(equalTo: self.centerXAnchor).isActive = true
        view.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        
        if separator {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: self.leadingAnchor),
                line.centerYAnchor.constraint(equalTo: self.centerYAnchor),
                line.heightAnchor.constraint(equalToConstant: 52),
                line.widthAnchor.constraint(equalToConstant: 1)
            ])
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update() {
        guard let reading = self.reading else { return }
        self.titleField.stringValue = reading.sensor.name
        self.valueField.stringValue = reading.sensor.formattedPopupValue
        self.rangeField.stringValue = "\(localizedString("Min")) \(reading.format(reading.minimum))    \(localizedString("Max")) \(reading.format(reading.maximum))"
    }
}

private struct ReadingGroup {
    let type: SensorType
    let readings: [SensorReading]
    
    var title: String { localizedString(self.type.rawValue) }
}

private final class SensorReading: Equatable {
    private(set) var sensor: Sensor_p
    private(set) var minimum: Double
    private(set) var maximum: Double
    let history = LineChartData(capacity: 600)
    
    var value: Double { self.sensor.previewValue }
    
    init(_ sensor: Sensor_p) {
        self.sensor = sensor
        self.minimum = sensor.previewValue
        self.maximum = sensor.previewValue
    }
    
    static func == (lhs: SensorReading, rhs: SensorReading) -> Bool {
        lhs === rhs
    }
    
    func update(_ sensor: Sensor_p, sample: DoubleValue) {
        self.sensor = sensor
        self.minimum = min(self.minimum, self.value)
        self.maximum = max(self.maximum, self.value)
        self.history.append(sample)
    }
    
    func format(_ value: Double) -> String {
        if self.sensor.type == .fan { return "\(Int(value.rounded()))%" }
        var sensor = self.sensor
        sensor.value = value
        return sensor.formattedPopupValue
    }
}

private class SensorListView: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row: Equatable {
        case group(SensorType)
        case sensor(SensorReading)
        case chart(SensorReading)
        case empty
        
        var height: CGFloat {
            switch self {
            case .group: return 30
            case .sensor: return 26
            case .chart(let reading): return reading.sensor.type == .fan ? 98 : 138
            case .empty: return 52
            }
        }
    }
    
    var groups: [ReadingGroup] = []
    private var rows: [Row] = []
    private var expanded: Set<String> = []
    private var history: PreviewHistory?
    private let search = NSSearchField()
    private let table = SensorTable()
    private lazy var tableHeight = self.table.heightAnchor.constraint(equalToConstant: 0)
    
    private let titles = ["Min", "Max", "Value"]
    private var buttons: [NSButton] = []
    private var sortColumn: Int?
    private var ascending: Bool = true
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        
        self.orientation = .vertical
        self.alignment = .width
        self.spacing = 2
        
        let headings = NSStackView()
        headings.alignment = .centerY
        headings.spacing = 12
        headings.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        self.search.placeholderString = localizedString("Search")
        self.search.focusRingType = .none
        self.search.sendsSearchStringImmediately = true
        self.search.target = self
        self.search.action = #selector(self.update)
        self.search.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let width = self.search.widthAnchor.constraint(equalToConstant: 214)
        width.priority = .defaultHigh
        width.isActive = true
        headings.addArrangedSubview(self.search)
        headings.addArrangedSubview(NSView())
        for (index, title) in self.titles.enumerated() {
            let button = NSButton(title: localizedString(title), target: self, action: #selector(self.sort(_:)))
            button.isBordered = false
            button.focusRingType = .none
            button.tag = index
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.contentTintColor = .secondaryLabelColor
            button.alignment = .right
            headings.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: headings.widthAnchor, multiplier: 0.155).isActive = true
            self.buttons.append(button)
        }
        self.addArrangedSubview(headings)
        headings.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        
        self.table.style = .plain
        self.table.intercellSpacing = .zero
        self.table.headerView = nil
        self.table.focusRingType = .none
        self.table.backgroundColor = .clear
        self.table.selectionHighlightStyle = .none
        self.table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        self.table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("readings")))
        self.table.delegate = self
        self.table.dataSource = self
        self.table.callback = { [weak self] row in
            guard let self, self.rows.indices.contains(row), case .sensor(let reading) = self.rows[row] else { return }
            self.expanded.formSymmetricDifference([reading.sensor.key])
            self.update()
        }
        self.tableHeight.isActive = true
        self.addArrangedSubview(self.table)
        self.table.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func sort(_ sender: NSButton) {
        if sender.tag != self.sortColumn {
            self.sortColumn = sender.tag
            self.ascending = true
        } else if self.ascending {
            self.ascending = false
        } else {
            self.sortColumn = nil
        }
        
        for button in self.buttons {
            let selected = self.sortColumn == button.tag
            let direction = self.ascending ? "↑  " : "↓  "
            button.title = (selected ? direction : "") + localizedString(self.titles[button.tag])
            button.font = .systemFont(ofSize: 11, weight: selected ? .semibold : .regular)
        }
        self.update()
    }
    
    @objc func update() {
        let query = self.search.stringValue
        var rows: [Row] = []
        for group in self.groups {
            var readings = group.readings
            if !query.isEmpty && !group.title.localizedCaseInsensitiveContains(query) {
                readings = readings.filter { $0.sensor.name.localizedCaseInsensitiveContains(query) }
            }
            guard !readings.isEmpty else { continue }
            if let column = self.sortColumn {
                let key = [\SensorReading.minimum, \SensorReading.maximum, \SensorReading.value][column]
                readings.sort {
                    self.ascending ? $0[keyPath: key] < $1[keyPath: key] : $0[keyPath: key] > $1[keyPath: key]
                }
            }
            rows.append(.group(group.type))
            for reading in readings {
                rows.append(.sensor(reading))
                if self.expanded.contains(reading.sensor.key) {
                    rows.append(.chart(reading))
                }
            }
        }
        if rows.isEmpty { rows.append(.empty) }
        
        if self.rows != rows {
            self.rows = rows
            self.tableHeight.constant = rows.reduce(0) { $0 + $1.height }
            self.table.reloadData()
        } else {
            for (index, row) in rows.enumerated() {
                switch row {
                case .sensor(let reading):
                    let cell = self.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? SensorCell
                    cell?.update(reading)
                case .chart:
                    self.chart(at: index)?.historyUpdated()
                default: break
                }
            }
        }
    }
    
    private func chart(at index: Int) -> LineChartView? {
        self.table.view(atColumn: 0, row: index, makeIfNecessary: false)?.subviews.first as? LineChartView
    }
    
    func setHistory(_ history: PreviewHistory?) {
        self.history = history
        for (index, row) in self.rows.enumerated() {
            if case .chart(let reading) = row {
                self.chart(at: index)?.setHistory(history, field: reading.sensor.key)
            }
        }
    }
    
    func numberOfRows(in tableView: NSTableView) -> Int {
        self.rows.count
    }
    
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        self.rows[row].height
    }
    
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view: NSView
        switch self.rows[row] {
        case .sensor(let reading):
            return SensorCell(reading, expanded: self.expanded.contains(reading.sensor.key))
        case .group(let type):
            view = separatorView(localizedString(type.rawValue))
        case .chart(let reading):
            let chart = LineChartView(scale: .linear, animation: false, history: reading.history)
            chart.setLegend(x: true, y: false)
            chart.setToolTipFunc { value in reading.format(value.value * 100) }
            chart.setHistory(self.history, field: reading.sensor.key)
            view = chart
        case .empty:
            let label = LabelField(localizedString("No results"))
            label.alignment = .center
            view = label
        }
        let cell = NSTableCellView()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6).isActive = true
        view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6).isActive = true
        if view is LineChartView {
            view.topAnchor.constraint(equalTo: cell.topAnchor, constant: 6).isActive = true
            view.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -12).isActive = true
        } else {
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        }
        return cell
    }
}

private class SensorTable: NSTableView {
    var callback: ((Int) -> Void)?
    
    override func hitTest(_ point: NSPoint) -> NSView? {
        let row = self.row(at: self.convert(point, from: self.superview))
        if row >= 0 && self.view(atColumn: 0, row: row, makeIfNecessary: false) is SensorCell {
            return self
        }
        return super.hitTest(point)
    }
    
    override func mouseDown(with event: NSEvent) {
        self.callback?(self.row(at: self.convert(event.locationInWindow, from: nil)))
    }
    
    override func layout() {
        super.layout()
        if let column = self.tableColumns.first, self.bounds.width > 0 && column.width != self.bounds.width {
            column.width = self.bounds.width
        }
    }
    
    override func scrollWheel(with event: NSEvent) {
        self.nextResponder?.scrollWheel(with: event)
    }
}

private class SensorCell: NSTableCellView {
    private let minimum = LabelField()
    private let maximum = LabelField()
    private let current = ValueField()
    
    init(_ reading: SensorReading, expanded: Bool) {
        super.init(frame: .zero)
        
        self.wantsLayer = true
        self.layer?.cornerRadius = 3
        self.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil))
        
        let row = NSStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.alignment = .centerY
        row.spacing = 12
        self.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: self.centerYAnchor)
        ])
        
        let name = LabelField(reading.sensor.name)
        name.toolTip = reading.sensor.key
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if expanded { name.textColor = .labelColor }
        row.addArrangedSubview(name)
        row.addArrangedSubview(NSView())
        
        for field in [self.minimum, self.maximum, self.current] {
            field.alignment = .right
            row.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: self.widthAnchor, multiplier: 0.155).isActive = true
        }
        
        self.update(reading)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func update(_ reading: SensorReading) {
        self.minimum.stringValue = reading.format(reading.minimum)
        self.maximum.stringValue = reading.format(reading.maximum)
        self.current.stringValue = reading.format(reading.value)
    }
    
    override func resetCursorRects() {
        self.addCursorRect(self.bounds, cursor: .pointingHand)
    }
    
    override func mouseEntered(with event: NSEvent) {
        self.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
    }
    
    override func mouseExited(with event: NSEvent) {
        self.layer?.backgroundColor = nil
    }
}
