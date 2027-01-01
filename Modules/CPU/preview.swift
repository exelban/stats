//
//  preview.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 09/03/2026
//  Using Swift 6.0
//  Running on macOS 26.3
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Preview: PreviewWrapper {
    private let chartHistory = LineChartData(capacity: 600)
    private var latestLoad: CPU_Load?
    private var latestAverage: CPU_AverageLoad?
    private var latestFrequency: CPU_Frequency?
    private var latestProcesses: [TopProcess]?
    
    private var initialized: Bool = false
    private var initializedAverage: Bool = false
    private var initializedFrequency: Bool = false
    private var initializedProcesses: Bool = false
    
    private var systemColorState: SColor = .secondRed
    private var systemColor: NSColor { self.systemColorState.additional as? NSColor ?? NSColor.systemRed }
    private var userColorState: SColor = .secondBlue
    private var userColor: NSColor { self.userColorState.additional as? NSColor ?? NSColor.systemBlue }
    private var idleColorState: SColor = .lightGray
    private var idleColor: NSColor { self.idleColorState.additional as? NSColor ?? NSColor.lightGray }
    private var chartColorState: SColor = .systemAccent
    private var chartColor: NSColor { self.chartColorState.additional as? NSColor ?? NSColor.systemBlue }
    
    private var eCoresColor: NSColor {
        let color = SColor.teal
        let key = Store.shared.string(key: "\(self.module.stringValue)_eCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var pCoresColor: NSColor {
        let color = SColor.indigo
        let key = Store.shared.string(key: "\(self.module.stringValue)_pCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var sCoresColor: NSColor {
        let color = SColor.orange
        let key = Store.shared.string(key: "\(self.module.stringValue)_sCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    
    private var circle: PieChartView? = nil
    private var bar: BarChartView? = nil
    private var loadLineChart: LineChartView? = nil
    private var historyControl: PreviewHistoryControl? = nil
    
    private var systemField: NSTextField? = nil
    private var userField: NSTextField? = nil
    private var idleField: NSTextField? = nil
    private var average1Field: NSTextField? = nil
    private var average5Field: NSTextField? = nil
    private var average15Field: NSTextField? = nil
    private var coresFreqField: NSTextField? = nil
    private var eCoresFreqField: NSTextField? = nil
    private var sCoresFreqField: NSTextField? = nil
    private var pCoresFreqField: NSTextField? = nil
    
    private var cores: [CoreView] = []
    private var processes: ProcessesView? = nil
    private var processesSection: PreferencesSection? = nil
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }
    
    public init(_ module: ModuleType) {
        super.init(type: module)
    }
    
    public override func loadContent() {
        self.addArrangedSubview(PreferencesSection([self.totalView()]))
        
        self.historyControl = PreviewHistoryControl(self.module, reader: LoadReader.self) { [weak self] history in
            self?.loadLineChart?.setHistory(history, field: "usage")
        }
        self.addArrangedSubview(PreferencesSection(title: localizedString("Usage history"), accessory: self.historyControl, [self.historyView()]))
        
        self.addArrangedSubview(PreferencesSection(title: localizedString("Load per core"), [self.coresView()]))
        
        let splitView = NSStackView()
        splitView.orientation = .horizontal
        splitView.distribution = .fillEqually
        splitView.alignment = .top
        let average = self.averageView()
        let frequency = self.frequencyView()
        splitView.addArrangedSubview(PreferencesSection(title: localizedString("Average load"), [average]))
        splitView.addArrangedSubview(PreferencesSection(title: localizedString("Frequency"), [frequency]))
        average.heightAnchor.constraint(equalTo: frequency.heightAnchor).isActive = true
        
        self.addArrangedSubview(splitView)
        
        self.addArrangedSubview(self.topProcesses())
        
        self.addArrangedSubview(NSView())
        
        if let value = self.latestLoad { self.renderLoad(value) }
        if let value = self.latestAverage { self.renderAverage(value) }
        if let value = self.latestFrequency { self.renderFrequency(value) }
        if let list = self.latestProcesses { self.renderProcesses(list) }
    }
    
    public override func unloadContent() {
        self.processes?.setLock(false)
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.cores.removeAll()
        self.circle = nil
        self.bar = nil
        self.loadLineChart = nil
        self.historyControl = nil
        self.systemField = nil
        self.userField = nil
        self.idleField = nil
        self.average1Field = nil
        self.average5Field = nil
        self.average15Field = nil
        self.coresFreqField = nil
        self.eCoresFreqField = nil
        self.sCoresFreqField = nil
        self.pCoresFreqField = nil
        self.processes = nil
        self.processesSection = nil
        self.initialized = false
        self.initializedAverage = false
        self.initializedFrequency = false
        self.initializedProcesses = false
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func totalView() -> NSView {
        let view = NSStackView()
        view.distribution = .fill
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
        
        let circle = PieChartView(drawValue: true)
        circle.widthAnchor.constraint(equalToConstant: 90).isActive = true
        circle.toolTip = localizedString("CPU usage")
        self.circle = circle
        
        let details: NSView = {
            let view = NSStackView()
            view.orientation = .vertical
            view.distribution = .fillEqually
            view.spacing = 2
            
            var titleValue = localizedString("Unknown")
            var clastersValue = localizedString("Unknown")
            
            if let cpu = SystemKit.shared.device.info.cpu {
                if let name = cpu.name {
                    titleValue = name
                }
                var clusters: [String] = []
                if let eCores = cpu.eCores {
                    clusters.append("\(eCores) efficiency")
                }
                if let pCores = cpu.pCores {
                    clusters.append("\(pCores) performance")
                }
                if let sCores = cpu.sCores {
                    clusters.append("\(sCores) super")
                }
                if !clusters.isEmpty {
                    clastersValue = clusters.joined(separator: " • ")
                }
            }
            
            let title = NSStackView()
            title.addArrangedSubview(LabelField(titleValue, size: 13))
            title.addArrangedSubview(NSView())
            title.addArrangedSubview(LabelField(clastersValue, size: 11))
            
            let bar = BarChartView(size: 9, horizontal: true)
            self.bar = bar
            
            let levels = NSStackView()
            levels.orientation = .horizontal
            levels.distribution = .fill
            
            let leftSpacer = NSView()
            let rightSpacer = NSView()
            
            self.systemField = previewRow(levels, space: false, color: self.systemColor, title: "\(localizedString("System")):", value: "")
            levels.addArrangedSubview(leftSpacer)
            self.userField = previewRow(levels, space: false, color: self.userColor, title: "\(localizedString("User")):", value: "")
            levels.addArrangedSubview(rightSpacer)
            self.idleField = previewRow(levels, space: false, color: self.idleColor, title: "\(localizedString("Idle")):", value: "")
            
            leftSpacer.widthAnchor.constraint(equalTo: rightSpacer.widthAnchor).isActive = true
            
            view.addArrangedSubview(title)
            view.addArrangedSubview(bar)
            view.addArrangedSubview(levels)
            
            return view
        }()
        
        view.addArrangedSubview(circle)
        view.addArrangedSubview(details)
        
        return view
    }
    
    private func historyView() -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = Constants.Settings.margin*2
        view.heightAnchor.constraint(equalToConstant: 140).isActive = true
        
        let chart = LineChartView(history: self.chartHistory)
        chart.setColor(self.chartColor)
        chart.setLegend(x: true, y: true)
        self.loadLineChart = chart
        view.addArrangedSubview(chart)
        
        return view
    }
    
    private func coresView() -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .horizontal
        view.distribution = .fillEqually
        view.spacing = Constants.Settings.margin
        
        let leftColumn: NSStackView = NSStackView()
        leftColumn.orientation = .vertical
        leftColumn.distribution = .fillEqually
        leftColumn.spacing = Constants.Settings.margin/2
        
        let rightColumn: NSStackView = NSStackView()
        rightColumn.orientation = .vertical
        rightColumn.distribution = .fillEqually
        rightColumn.spacing = Constants.Settings.margin/2
        
        if let cpu = SystemKit.shared.device.info.cpu, let cores = cpu.cores {
            var e = 0
            var p = 0
            var s = 0
            
            for (i, core) in cores.enumerated() {
                var num = i
                
                if core.type == .efficiency {
                    e += 1
                    num = e
                } else if core.type == .performance {
                    p += 1
                    num = p
                } else if core.type == .super {
                    s += 1
                    num = s
                }
                
                let c = CoreView(core, num: num)
                if i % 2 == 0 {
                    leftColumn.addArrangedSubview(c)
                } else {
                    rightColumn.addArrangedSubview(c)
                }
                self.cores.append(c)
            }
        }
        
        view.addArrangedSubview(leftColumn)
        view.addArrangedSubview(rightColumn)
        
        return view
    }
    
    private func averageView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.average1Field = previewRow(view, title: "\(localizedString("1 minute")):", value: "")
        self.average5Field = previewRow(view, title: "\(localizedString("5 minutes")):", value: "")
        self.average15Field = previewRow(view, title: "\(localizedString("15 minutes")):", value: "")
        
        return view
    }
    
    private func frequencyView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.coresFreqField = previewRow(view, title: "\(localizedString("All cores")):", value: "n/a")
        
        if isARM {
            if SystemKit.shared.device.info.cpu?.eCores != nil {
                self.eCoresFreqField = previewRow(view, color: self.eCoresColor, title: "\(localizedString("Efficiency cores")):", value: "")
            }
            if SystemKit.shared.device.info.cpu?.pCores != nil {
                self.pCoresFreqField = previewRow(view, color: self.pCoresColor, title: "\(localizedString("Performance cores")):", value: "")
            }
            if SystemKit.shared.device.info.cpu?.sCores != nil {
                self.sCoresFreqField = previewRow(view, color: self.sCoresColor, title: "\(localizedString("Super cores")):", value: "")
            }
        }
        
        return view
    }
    
    private func topProcesses() -> NSView {
        let view = ProcessesView(
            values: [(localizedString("Usage"), nil)],
            n: self.numberOfProcesses,
            showPID: true,
            showChart: true
        )
        self.processes = view
        
        let section = PreferencesSection(title: localizedString("Top processes"), [view])
        section.isHidden = self.numberOfProcesses == 0
        self.processesSection = section
        
        return section
    }
    
    public func numberOfProcessesUpdated() {
        self.processes?.setLock(false)
        self.processes?.setNumberOfProcesses(self.numberOfProcesses)
        self.processesSection?.isHidden = self.numberOfProcesses == 0
        self.initializedProcesses = false
    }
    
    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        
        DispatchQueue.main.async(execute: {
            self.latestProcesses = list
            guard self.contentLoaded else { return }
            self.renderProcesses(list)
        })
    }
    
    private func renderProcesses(_ list: [TopProcess]) {
        guard (self.window?.isVisible ?? false) || !self.initializedProcesses, let view = self.processes else { return }
        
        for i in 0..<view.count {
            if list.indices.contains(i) {
                let process = list[i]
                view.set(i, process, [String(format: "%.1f%%", process.usage)], usage: ColorValue(process.usage / 100, color: self.chartColor))
            } else {
                view.set(i, nil, [])
            }
        }
        self.initializedProcesses = true
    }
    
    internal func loadCallback(_ value: CPU_Load) {
        let sample = DoubleValue(value.totalUsage)
        DispatchQueue.main.async(execute: {
            self.latestLoad = value
            self.chartHistory.append(sample)
            self.loadLineChart?.historyUpdated()
            self.historyControl?.updateHistory()
            guard self.contentLoaded else { return }
            self.renderLoad(value)
        })
    }
    
    private func renderLoad(_ value: CPU_Load) {
        if (self.window?.isVisible ?? false) || !self.initialized {
            self.circle?.toolTip = "\(localizedString("CPU usage")): \(Int(value.totalUsage.rounded(toPlaces: 2) * 100))%"
            self.circle?.setValue(value.totalUsage)
            self.circle?.setSegments([
                ColorValue(value.systemLoad, color: self.systemColor),
                ColorValue(value.userLoad, color: self.userColor)
            ])
            self.circle?.setNonActiveSegmentColor(self.idleColor)
            
            self.systemField?.stringValue = "\(Int(value.systemLoad.rounded(toPlaces: 2) * 100))%"
            self.userField?.stringValue = "\(Int(value.userLoad.rounded(toPlaces: 2) * 100))%"
            self.idleField?.stringValue = "\(Int(value.idleLoad.rounded(toPlaces: 2) * 100))%"
            
            self.bar?.setValues([
                ColorValue(value.systemLoad, color: self.systemColor),
                ColorValue(value.userLoad, color: self.userColor)
            ])
            
            for (i, v) in value.usagePerCore.enumerated() {
                if let core = self.cores.first(where: {$0.identifier?.rawValue == "\(i)" }) {
                    core.setValue(v)
                }
            }
            
            self.initialized = true
        }
    }
    
    public func averageCallback(_ value: CPU_AverageLoad?) {
        guard let value else { return }
        
        DispatchQueue.main.async(execute: {
            self.latestAverage = value
            guard self.contentLoaded else { return }
            self.renderAverage(value)
        })
    }
    
    private func renderAverage(_ value: CPU_AverageLoad) {
        if (self.window?.isVisible ?? false) || !self.initializedAverage {
            self.average1Field?.stringValue = "\(value.load1)"
            self.average5Field?.stringValue = "\(value.load5)"
            self.average15Field?.stringValue = "\(value.load15)"
            
            self.initializedAverage = true
        }
    }
    
    public func frequencyCallback(_ value: CPU_Frequency?) {
        guard let value else { return }
        
        DispatchQueue.main.async(execute: {
            self.latestFrequency = value
            guard self.contentLoaded else { return }
            self.renderFrequency(value)
        })
    }
    
    private func renderFrequency(_ value: CPU_Frequency) {
        if (self.window?.isVisible ?? false) || !self.initializedFrequency {
            self.coresFreqField?.stringValue = value.value.map { "\(Int($0)) MHz" } ?? "n/a"
            self.coresFreqField?.superview?.toolTip = value.toolTip
            if let v = value.eCore {
                self.eCoresFreqField?.stringValue = "\(Int(v)) MHz"
            }
            if let v = value.pCore {
                self.pCoresFreqField?.stringValue = "\(Int(v)) MHz"
            }
            if let v = value.sCore {
                self.sCoresFreqField?.stringValue = "\(Int(v)) MHz"
            }
            
            self.initializedFrequency = true
        }
    }
}

class CoreView: NSStackView {
    private let core: core_s
    
    private let valueField = ValueField()
    private var bar: BarChartView = BarChartView(size: 8, horizontal: true)
    
    private var eCoresColor: NSColor {
        let color = SColor.teal
        let key = Store.shared.string(key: "CPU_eCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var pCoresColor: NSColor {
        let color = SColor.indigo
        let key = Store.shared.string(key: "CPU_pCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var sCoresColor: NSColor {
        let color = SColor.orange
        let key = Store.shared.string(key: "CPU_sCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    
    public init(_ core: core_s, num: Int) {
        self.core = core
        
        super.init(frame: .zero)
        
        self.heightAnchor.constraint(equalToConstant: 24).isActive = true
        self.orientation = .vertical
        self.distribution = .fillEqually
        self.identifier = NSUserInterfaceItemIdentifier("\(core.id)")
        
        self.bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        self.valueField.font = .systemFont(ofSize: 12)
        
        let header: NSStackView = NSStackView()
        header.orientation = .horizontal
        header.distribution = .fill
        
        var title: String
        switch core.type {
        case .efficiency: title = localizedString("Efficiency core")
        case .performance: title = localizedString("Performance core")
        case .super: title = localizedString("Super core")
        default: title = localizedString("Core")
        }
        title += " \(num)"
        
        header.addArrangedSubview(LabelField(title))
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(self.valueField)
        
        self.addArrangedSubview(header)
        self.addArrangedSubview(self.bar)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setValue(_ newValue: Double) {
        self.valueField.stringValue = "\(Int(newValue.rounded(toPlaces: 2) * 100))%"
        let color = self.core.type == .efficiency ? self.eCoresColor : self.core.type == .super ? self.sCoresColor : self.pCoresColor
        self.bar.setValue(ColorValue(newValue, color: color))
    }
}
