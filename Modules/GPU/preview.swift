//
//  preview.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 11/04/2026
//  Using Swift 6.0
//  Running on macOS 26.4
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//  

import Cocoa
import Kit

internal class Preview: PreviewWrapper {
    private var latestProcesses: [TopProcess]?
    private var latestLoad: GPU_Info?
    private let utilizationHistory = LineChartData(capacity: 600)
    private let aneHistory = LineChartData(capacity: 600)
    private let memoryHistory = LineChartData(capacity: 600)
    private let fpsHistory = LineChartData(capacity: 600)
    
    private var initialized: Bool = false
    private var initializedProcesses: Bool = false
    private var processes: ProcessesView? = nil
    private var processesSection: PreferencesSection? = nil
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }
    
    private var circle: PieChartView? = nil
    private var bar: BarChartView? = nil
    
    private var memoryField: NSTextField? = nil
    private var aneField: NSTextField? = nil
    private var fpsField: NSTextField? = nil
    
    private var utilizationLineChart: LineChartView? = nil
    private var aneLineChart: LineChartView? = nil
    private var memoryLineChart: LineChartView? = nil
    private var fpsLineChart: LineChartView? = nil
    private var historyControl: PreviewHistoryControl? = nil
    
    private var selectedGPU: String {
        Store.shared.string(key: "\(self.module.stringValue)_gpu", defaultValue: "")
    }
    
    public init(_ module: ModuleType) {
        super.init(type: module)
    }
    
    public override func loadContent() {
        self.addArrangedSubview(PreferencesSection([self.quickView()]))
        
        let (historyView, historyChart) = self.historyView(self.utilizationHistory, title: localizedString("GPU utilization"))
        self.utilizationLineChart = historyChart
        
        let (aneHistoryView, aneHistoryChart) = self.historyView(self.aneHistory, title: localizedString("ANE utilization"))
        self.aneLineChart = aneHistoryChart
        
        let (memoryHistoryView, memoryHistoryChart) = self.historyView(self.memoryHistory, title: localizedString("Memory usage"))
        memoryHistoryChart.setLegend(x: true, y: false)
        memoryHistoryChart.setToolTipFunc { v in
            return Units(bytes: Int64(v.value)).getReadableMemory(style: .memory)
        }
        self.memoryLineChart = memoryHistoryChart
        
        let (fpsHistoryView, fpsHistoryChart) = self.historyView(self.fpsHistory, title: "FPS")
        fpsHistoryChart.setSuffix(" fps")
        self.fpsLineChart = fpsHistoryChart
        
        let firstSplitView = NSStackView()
        firstSplitView.orientation = .horizontal
        firstSplitView.distribution = .fillEqually
        firstSplitView.addArrangedSubview(historyView)
        firstSplitView.addArrangedSubview(memoryHistoryView)
        
        let secondSplitView = NSStackView()
        secondSplitView.orientation = .horizontal
        secondSplitView.distribution = .fillEqually
        secondSplitView.addArrangedSubview(aneHistoryView)
        secondSplitView.addArrangedSubview(fpsHistoryView)
        
        self.historyControl = PreviewHistoryControl(self.module, reader: InfoReader.self) { [weak self] history in
            guard let self else { return }
            let id = self.latestLoad?.historyID ?? ""
            self.utilizationLineChart?.setHistory(history, field: "\(id).utilization")
            self.aneLineChart?.setHistory(history, field: "\(id).ane")
            self.memoryLineChart?.setHistory(history, field: "\(id).memory")
            self.fpsLineChart?.setHistory(history, field: "\(id).fps")
        }
        self.addArrangedSubview(PreferencesSection(title: localizedString("Usage history"), accessory: self.historyControl, [firstSplitView, secondSplitView]))
        #if arch(arm64)
        self.addArrangedSubview(self.topProcesses())
        #endif
        
        if let value = self.latestLoad { self.renderLoad(value) }
        if let list = self.latestProcesses { self.renderProcesses(list) }
    }
    
    public override func unloadContent() {
        self.processes?.setLock(false)
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.processes = nil
        self.processesSection = nil
        self.circle = nil
        self.bar = nil
        self.memoryField = nil
        self.aneField = nil
        self.fpsField = nil
        self.utilizationLineChart = nil
        self.aneLineChart = nil
        self.memoryLineChart = nil
        self.fpsLineChart = nil
        self.historyControl = nil
        self.initialized = false
        self.initializedProcesses = false
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func quickView() -> NSView {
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
        circle.toolTip = localizedString("GPU utilization")
        self.circle = circle
        
        let details: NSView = {
            let view = NSStackView()
            view.orientation = .vertical
            view.distribution = .fillEqually
            view.spacing = 2
            
            let gpu = SystemKit.shared.device.info.gpu?.first{ $0.id == self.selectedGPU } ?? SystemKit.shared.device.info.gpu?.first
            let title = NSStackView()
            title.addArrangedSubview(LabelField(gpu?.name ?? localizedString("Unknown"), size: 13))
            title.addArrangedSubview(NSView())
            if let cores = gpu?.cores {
                title.addArrangedSubview(LabelField(localizedString("Number of cores", "\(cores)"), size: 11))
            }
            
            let bar = BarChartView(size: 9, horizontal: true)
            self.bar = bar
            
            let levels = NSStackView()
            levels.orientation = .horizontal
            levels.distribution = .fill
            
            let leftSpacer = NSView()
            let rightSpacer = NSView()
            
            self.memoryField = previewRow(levels, space: false, title: "\(localizedString("Memory")):", value: "")
            levels.addArrangedSubview(leftSpacer)
            self.aneField = previewRow(levels, space: false, title: "ANE:", value: "")
            levels.addArrangedSubview(rightSpacer)
            self.fpsField = previewRow(levels, space: false, title: "FPS:", value: "")
            
            leftSpacer.widthAnchor.constraint(equalTo: rightSpacer.widthAnchor).isActive = true
            self.memoryField?.widthAnchor.constraint(equalToConstant: 80).isActive = true
            self.aneField?.widthAnchor.constraint(equalToConstant: 40).isActive = true
            self.fpsField?.widthAnchor.constraint(equalToConstant: 32).isActive = true
            [self.memoryField, self.aneField, self.fpsField].forEach { $0?.alignment = .natural }
            
            view.addArrangedSubview(title)
            view.addArrangedSubview(bar)
            view.addArrangedSubview(levels)
            
            return view
        }()
        
        view.addArrangedSubview(circle)
        view.addArrangedSubview(details)
        
        return view
    }
    
    private func historyView(_ history: LineChartData, title: String) -> (NSView, LineChartView) {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.distribution = .fill
        view.spacing = Constants.Settings.margin
        view.addArrangedSubview(LabelField(title))
        
        let chart = LineChartView(history: history)
        chart.heightAnchor.constraint(equalToConstant: 140).isActive = true
        chart.setLegend(x: true, y: true)
        view.addArrangedSubview(chart)
        
        return (view, chart)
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
                view.set(i, process, [String(format: "%.1f%%", process.usage)], usage: ColorValue(min(process.usage / 100, 1), color: .systemBlue))
            } else {
                view.set(i, nil, [])
            }
        }
        self.initializedProcesses = true
    }
    
    internal func loadCallback(_ value: GPU_Info) {
        let date = Date()
        DispatchQueue.main.async(execute: {
            let changed = self.latestLoad?.historyID != value.historyID
            self.latestLoad = value
            self.historyControl?.updateHistory(refresh: changed)
            if let value = value.utilization {
                self.utilizationHistory.append(DoubleValue(value, at: date))
                self.utilizationLineChart?.historyUpdated()
            }
            if let value = value.aneUtilization {
                self.aneHistory.append(DoubleValue(value, at: date))
                self.aneLineChart?.historyUpdated()
            }
            if let value = value.memory {
                self.memoryHistory.append(DoubleValue(value, at: date))
                self.memoryLineChart?.historyUpdated()
            }
            if let value = value.fps {
                self.fpsHistory.append(DoubleValue(value/100, at: date))
                self.fpsLineChart?.historyUpdated()
            }
            guard self.contentLoaded else { return }
            self.renderLoad(value)
        })
    }
    
    private func renderLoad(_ value: GPU_Info) {
        if (self.window?.isVisible ?? false) || !self.initialized {
            if let utilization = value.utilization {
                self.circle?.toolTip = "\(localizedString("GPU utilization")): \(Int(utilization.rounded(toPlaces: 2) * 100))%"
                self.circle?.setValue(utilization)
                self.bar?.setValue(ColorValue(utilization, color: .systemBlue))
            }
            self.memoryField?.stringValue = value.memory.map { Units(bytes: Int64($0)).getReadableMemory(style: .memory) } ?? "n/a"
            self.aneField?.stringValue = value.aneUtilization.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a"
            self.fpsField?.stringValue = value.fps.map { "\(Int($0.rounded()))" } ?? "n/a"
            self.initialized = true
        }
    }
}
