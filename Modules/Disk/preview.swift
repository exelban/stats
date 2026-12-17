//
//  preview.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 22/04/2026
//  Using Swift 6.0
//  Running on macOS 26.4
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Preview: PreviewWrapper {
    private var latestProcesses: [Disk_process]?
    private var latestCapacity: Disks?
    private var latestSMART: Disks?
    private var latestActivity: drive?
    private let chartHistory = NetworkChartData(capacity: 600)
    
    private var main: disk_s? = nil
    
    private var circle: PieChartView? = nil
    private var bar: BarChartView? = nil
    private var chart: NetworkChartView? = nil
    private var historyControl: PreviewHistoryControl? = nil
    
    private var usedField: NSTextField? = nil
    private var freeField: NSTextField? = nil
    
    private var readState: NSView? = nil
    private var writeState: NSView? = nil
    
    private var allDisks: PreferencesSection? = nil
    private var disks: NSGridView? = nil
    private var diskRows: [String: DiskRow] = [:]
    
    private var initialized: Bool = false
    private var initializedSMART: Bool = false
    private var initializedProcesses: Bool = false
    
    private var processes: ProcessesView? = nil
    private var processesSection: PreferencesSection? = nil
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 5)
    }
    
    private var readColorState: SColor = .secondBlue
    private var readColor: NSColor { self.readColorState.additional as? NSColor ?? NSColor.systemRed }
    private var writeColorState: SColor = .secondRed
    private var writeColor: NSColor { self.writeColorState.additional as? NSColor ?? NSColor.systemBlue }
    private var reverseOrderState: Bool = false
    private var base: DataSizeBase {
        DataSizeBase(rawValue: Store.shared.string(key: "\(self.module.stringValue)_base", defaultValue: DataSizeBase.byte.rawValue)) ?? .byte
    }
    private var speedUnit: String {
        networkSpeedUnit(from: Store.shared.string(key: "\(self.module.stringValue)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
    }
    
    private var uri: URL? = nil
    private let finder: URL?
    
    private var readSpeedValueField: ValueField?
    private var writeSpeedValueField: ValueField?
    
    private var totalReadValueField: ValueField?
    private var totalWrittenValueField: ValueField?
    private var modelValueField: ValueField?
    private var connectionTypeValueField: ValueField?
    private var bsdNameValueField: ValueField?
    private var encryptedValueField: ValueField?
    private var writableValueField: ValueField?
    
    private var smartTotalReadValueField: ValueField?
    private var smartTotalWrittenValueField: ValueField?
    private var temperatureValueField: ValueField?
    private var healthValueField: ValueField?
    private var powerCyclesValueField: ValueField?
    private var powerOnHoursValueField: ValueField?
    private var criticalWarningValueField: ValueField?
    private var availableSpareValueField: ValueField?
    private var unsafeShutdownsValueField: ValueField?
    private var mediaErrorsValueField: ValueField?
    
    public init(_ module: ModuleType) {
        self.finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Finder")
        
        super.init(type: module)
    }
    
    public override func loadContent() {
        self.loadColors()
        
        self.addArrangedSubview(PreferencesSection([self.usageView()]))
        
        let disks = NSGridView(frame: .zero)
        disks.rowSpacing = Constants.Settings.margin
        disks.rowAlignment = .none
        disks.yPlacement = .center
        self.disks = disks
        let allDisks = PreferencesSection(title: localizedString("All disks"), subtitle: "", [disks])
        allDisks.isHidden = true
        self.addArrangedSubview(allDisks)
        self.allDisks = allDisks
        
        self.historyControl = PreviewHistoryControl(self.module, reader: ActivityReader.self) { [weak self] history in
            guard let self else { return }
            let id = self.latestActivity?.uuid ?? self.main?.id ?? ""
            self.chart?.setHistory(history, upload: "\(id).write", download: "\(id).read")
        }
        self.addArrangedSubview(PreferencesSection(title: localizedString("Read / Write history"), accessory: self.historyControl, [self.historyView()]))
        
        let splitView = NSStackView()
        splitView.orientation = .horizontal
        splitView.distribution = .fillEqually
        splitView.alignment = .top
        let details = self.detailsView()
        let smart = self.smartView()
        splitView.addArrangedSubview(PreferencesSection(title: localizedString("Details"), [details]))
        splitView.addArrangedSubview(PreferencesSection(title: "SMART", [smart]))
        details.heightAnchor.constraint(equalTo: smart.heightAnchor).isActive = true
        
        self.addArrangedSubview(splitView)
        
        self.addArrangedSubview(self.topProcesses())
        
        if let value = self.latestCapacity { self.renderCapacity(value) }
        if let value = self.latestSMART { self.renderSMART(value) }
        if let value = self.latestActivity { self.renderActivity(value) }
        if let list = self.latestProcesses { self.renderProcesses(list) }
    }
    
    public override func unloadContent() {
        self.processes?.setLock(false)
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.circle = nil
        self.bar = nil
        self.chart = nil
        self.historyControl = nil
        self.usedField = nil
        self.freeField = nil
        self.readState = nil
        self.writeState = nil
        self.allDisks = nil
        self.processes = nil
        self.processesSection = nil
        self.readSpeedValueField = nil
        self.writeSpeedValueField = nil
        self.totalReadValueField = nil
        self.totalWrittenValueField = nil
        self.modelValueField = nil
        self.connectionTypeValueField = nil
        self.bsdNameValueField = nil
        self.encryptedValueField = nil
        self.writableValueField = nil
        self.smartTotalReadValueField = nil
        self.smartTotalWrittenValueField = nil
        self.temperatureValueField = nil
        self.healthValueField = nil
        self.powerCyclesValueField = nil
        self.powerOnHoursValueField = nil
        self.criticalWarningValueField = nil
        self.availableSpareValueField = nil
        self.unsafeShutdownsValueField = nil
        self.mediaErrorsValueField = nil
        self.initialized = false
        self.initializedSMART = false
        self.initializedProcesses = false
        self.disks = nil
        self.diskRows.removeAll()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func loadColors() {
        self.readColorState = SColor.fromString(Store.shared.string(key: "\(self.module.stringValue)_readColor", defaultValue: self.readColorState.key))
        self.writeColorState = SColor.fromString(Store.shared.string(key: "\(self.module.stringValue)_writeColor", defaultValue: self.writeColorState.key))
        self.reverseOrderState = Store.shared.bool(key: "\(self.module.stringValue)_reverseOrder", defaultValue: self.reverseOrderState)
    }
    
    private func usageView() -> NSView {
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
        circle.toolTip = localizedString("Disk usage")
        self.circle = circle
        
        let details: NSView = {
            let view = NSStackView()
            view.orientation = .vertical
            view.distribution = .fillEqually
            view.spacing = 2
            
            var nameValue = localizedString("Unknown")
            var fileSystemValue = localizedString("Unknown")
            var sizeValue = localizedString("Unknown")
            if let disk = SystemKit.shared.device.info.disk?.first {
                if let name = disk.name {
                    nameValue = name
                }
                if let fileSystem = disk.fileSystem {
                    fileSystemValue = fileSystem.uppercased()
                }
                if let size = disk.size {
                    sizeValue = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                }
                self.main = disk
            }
            
            let title: NSView = {
                let view = NSStackView()
                view.orientation = .horizontal
                view.spacing = 2
                
                let nameField = NSButton()
                nameField.bezelStyle = .inline
                nameField.isBordered = false
                nameField.contentTintColor = .labelColor
                nameField.action = #selector(self.openDisk)
                nameField.target = self
                nameField.toolTip = nameValue
                nameField.title = nameValue
                nameField.cell?.truncatesLastVisibleLine = true
                
                let fileSystemField = LabelField("\(fileSystemValue) · \(sizeValue)", size: 11)
                
                let activity: NSStackView = NSStackView()
                activity.distribution = .fill
                activity.spacing = 2
                
                let readState: NSView = NSView()
                readState.widthAnchor.constraint(equalToConstant: 8).isActive = true
                readState.heightAnchor.constraint(equalToConstant: 8).isActive = true
                readState.wantsLayer = true
                readState.layer?.backgroundColor = NSColor.lightGray.withAlphaComponent(0.75).cgColor
                readState.layer?.cornerRadius = 4
                readState.toolTip = localizedString("Read")
                let writeState: NSView = NSView()
                writeState.widthAnchor.constraint(equalToConstant: 8).isActive = true
                writeState.heightAnchor.constraint(equalToConstant: 8).isActive = true
                writeState.wantsLayer = true
                writeState.layer?.backgroundColor = NSColor.lightGray.withAlphaComponent(0.75).cgColor
                writeState.layer?.cornerRadius = 4
                writeState.toolTip = localizedString("Write")
                self.readState = readState
                self.writeState = writeState
                
                activity.addArrangedSubview(readState)
                activity.addArrangedSubview(writeState)
                
                view.addArrangedSubview(nameField)
                view.addArrangedSubview(activity)
                view.addArrangedSubview(NSView())
                view.addArrangedSubview(fileSystemField)
                
                return view
            }()
            
            let bar = BarChartView(size: 9, horizontal: true)
            self.bar = bar
            
            let levels = NSStackView()
            levels.orientation = .horizontal
            levels.distribution = .fill
            
            self.usedField = previewRow(levels, space: false, color: NSColor.systemBlue, title: "\(localizedString("Used")):", value: "")
            levels.addArrangedSubview(NSView())
            self.freeField = previewRow(levels, space: false, color: NSColor.lightGray, title: "\(localizedString("Free")):", value: "")
            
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
        
        let chart = NetworkChartView(frame: .zero, num: 600, history: self.chartHistory)
        self.chart = chart
        chart.setColors(in: self.readColor, out: self.writeColor)
        chart.setReverseOrder(self.reverseOrderState)
        chart.setLegend(x: true, y: false)
        view.addArrangedSubview(chart)
        
        return view
    }
    
    private func detailsView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.readSpeedValueField = previewRow(view, color: self.readColor, title: "\(localizedString("Read")):", value: "0 KB/s")
        self.writeSpeedValueField = previewRow(view, color: self.writeColor, title: "\(localizedString("Write")):", value: "0 KB/s")
        self.totalReadValueField = previewRow(view, title: "\(localizedString("Total read")):", value: "0 KB")
        self.totalWrittenValueField = previewRow(view, title: "\(localizedString("Total written")):", value: "0 KB")
        self.modelValueField = previewRow(view, title: "\(localizedString("Model")):", value: localizedString("Unknown"))
        self.connectionTypeValueField = previewRow(view, title: "\(localizedString("Connection type")):", value: localizedString("Unknown"))
        self.bsdNameValueField = previewRow(view, title: "\(localizedString("BSD name")):", value: localizedString("Unknown"))
        self.encryptedValueField = previewRow(view, title: "\(localizedString("Encrypted")):", value: localizedString("No"))
        self.writableValueField = previewRow(view, title: "\(localizedString("Writable")):", value: localizedString("Yes"))
        
        return view
    }
    
    private func smartView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.smartTotalReadValueField = previewRow(view, title: "\(localizedString("Total read")):", value: "0 KB")
        self.smartTotalWrittenValueField = previewRow(view, title: "\(localizedString("Total written")):", value: "0 KB")
        self.temperatureValueField = previewRow(view, title: "\(localizedString("Temperature")):", value: "\(temperature(0))")
        self.healthValueField = previewRow(view, title: "\(localizedString("Health")):", value: "0%")
        self.powerCyclesValueField = previewRow(view, title: "\(localizedString("Power cycles")):", value: "0")
        self.powerOnHoursValueField = previewRow(view, title: "\(localizedString("Power on hours")):", value: "0")
        self.criticalWarningValueField = previewRow(view, title: "\(localizedString("Critical warning")):", value: localizedString("Unknown"))
        self.availableSpareValueField = previewRow(view, title: "\(localizedString("Available spare")):", value: localizedString("Unknown"))
        self.unsafeShutdownsValueField = previewRow(view, title: "\(localizedString("Unsafe shutdowns")):", value: localizedString("Unknown"))
        self.mediaErrorsValueField = previewRow(view, title: "\(localizedString("Media errors")):", value: localizedString("Unknown"))
        
        return view
    }
    
    private func topProcesses() -> NSView {
        let view = ProcessesView(
            values: [(localizedString("Read"), self.readColor), (localizedString("Write"), self.writeColor)],
            n: self.numberOfProcesses,
            showPID: true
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
    
    public func processCallback(_ list: [Disk_process]?) {
        guard let list else { return }
        
        DispatchQueue.main.async(execute: {
            self.latestProcesses = list
            guard self.contentLoaded else { return }
            self.renderProcesses(list)
        })
    }
    
    private func renderProcesses(_ list: [Disk_process]) {
        guard (self.window?.isVisible ?? false) || !self.initializedProcesses, let view = self.processes else { return }
        
        for i in 0..<view.count {
            if list.indices.contains(i) {
                let process = list[i]
                let read = Units(bytes: Int64(process.read)).getReadableSpeed(base: process.base, unit: process.speedUnit)
                let write = Units(bytes: Int64(process.write)).getReadableSpeed(base: process.base, unit: process.speedUnit)
                view.set(i, process, [read, write])
            } else {
                view.set(i, nil, [])
            }
        }
        self.initializedProcesses = true
    }
    
    internal func capacityCallback(_ value: Disks) {
        DispatchQueue.main.async(execute: {
            self.latestCapacity = value
            guard self.contentLoaded else { return }
            self.renderCapacity(value)
        })
    }
    
    private func renderCapacity(_ value: Disks) {
        guard let disks = self.disks else { return }
        if (self.window?.isVisible ?? false) || !self.initialized {
            let main = value.first(where: { $0.uuid == self.main?.id }) ?? value.first(where: { $0.root })
            if let update = main {
                let free = update.free
                let used = update.size - free
                self.usedField?.stringValue = DiskSize(used).getReadableMemory()
                self.freeField?.stringValue = DiskSize(free).getReadableMemory()
                
                self.circle?.setValue(update.percentage)
                self.bar?.setValue(ColorValue(update.percentage, color: update.percentage.usageColor()))
                
                self.uri = update.path
                
                self.modelValueField?.stringValue = update.model.isEmpty ? localizedString("Unknown") : update.model
                self.connectionTypeValueField?.stringValue = update.connectionType.isEmpty ? localizedString("Unknown") : update.connectionType
                self.bsdNameValueField?.stringValue = update.BSDName.isEmpty ? localizedString("Unknown") : update.BSDName
                self.encryptedValueField?.stringValue = localizedString(update.encrypted ? "Yes" : "No")
                self.writableValueField?.stringValue = localizedString(update.writable ? "Yes" : "No")
            }
            
            let drives = value.filter(where: { $0.uuid != main?.uuid })
            
            if drives.isEmpty {
                self.allDisks?.isHidden = true
            } else if !drives.isEmpty {
                self.allDisks?.isHidden = false
            }
            
            let mounted = value.count
            let external = value.filter(where: { $0.removable }).count
            self.allDisks?.setSubtitle("\(mounted) \(localizedString("mounted")) · \(external) \(localizedString("removable"))")
            
            let driveUUIDs = Set(drives.map { $0.uuid })
            for uuid in Array(self.diskRows.keys) where !driveUUIDs.contains(uuid) {
                if let row = self.diskRows[uuid] {
                    row.cells.forEach { $0.removeFromSuperview() }
                    if let gridRow = row.gridRow {
                        let index = disks.index(of: gridRow)
                        if index != NSNotFound {
                            disks.removeRow(at: index)
                        }
                    }
                    if let sepRow = row.separatorRow {
                        let index = disks.index(of: sepRow)
                        if index != NSNotFound {
                            disks.removeRow(at: index)
                        }
                    }
                    self.diskRows.removeValue(forKey: uuid)
                }
            }
            let firstRow = self.diskRows.values
                .compactMap { row -> (row: DiskRow, index: Int)? in
                    guard let gr = row.gridRow else { return nil }
                    let idx = disks.index(of: gr)
                    return idx == NSNotFound ? nil : (row, idx)
                }
                .min(by: { $0.index < $1.index })?.row
            if let firstRow = firstRow, let sepRow = firstRow.separatorRow {
                let index = disks.index(of: sepRow)
                if index != NSNotFound {
                    disks.removeRow(at: index)
                }
                firstRow.separatorRow = nil
            }
            
            drives.forEach { drive in
                if let row = self.diskRows[drive.uuid] {
                    row.update(drive)
                } else {
                    let row = DiskRow(drive)
                    let isFirst = disks.numberOfRows == 0
                    if !self.diskRows.isEmpty {
                        let sep = NSView()
                        sep.wantsLayer = true
                        sep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
                        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
                        let sepCells = (0..<max(1, disks.numberOfColumns)).map { _ -> NSView in NSView() }
                        var cells: [NSView] = sepCells
                        cells[0] = sep
                        let sepRow = disks.addRow(with: cells)
                        if disks.numberOfColumns > 1 {
                            sepRow.mergeCells(in: NSRange(location: 0, length: disks.numberOfColumns))
                        }
                        row.separatorRow = sepRow
                    }
                    row.gridRow = disks.addRow(with: row.cells)
                    if isFirst {
                        disks.column(at: 0).xPlacement = .leading
                        disks.column(at: 1).xPlacement = .center
                        disks.column(at: 2).xPlacement = .trailing
                    }
                    self.diskRows[drive.uuid] = row
                }
            }
            
            self.initialized = true
        }
    }
    
    internal func smartCallback(_ value: Disks) {
        DispatchQueue.main.async(execute: {
            self.latestSMART = value
            guard self.contentLoaded else { return }
            self.renderSMART(value)
        })
    }
    
    private func renderSMART(_ value: Disks) {
        guard (self.window?.isVisible ?? false) || !self.initializedSMART else { return }
        guard let update = value.first(where: { $0.uuid == self.main?.id }) ?? value.first(where: { $0.root }), let smart = update.smart else { return }
        
        self.smartTotalReadValueField?.toolTip = "\(smart.totalRead / (512 * 1000))"
        self.smartTotalWrittenValueField?.toolTip = "\(smart.totalWritten / (512 * 1000))"
        self.smartTotalReadValueField?.stringValue = Units(bytes: smart.totalRead).getReadableMemory()
        self.smartTotalWrittenValueField?.stringValue = Units(bytes: smart.totalWritten).getReadableMemory()
        
        self.temperatureValueField?.stringValue = "\(temperature(Double(smart.temperature)))"
        self.healthValueField?.stringValue = "\(smart.life)%"
        
        self.powerCyclesValueField?.stringValue = "\(smart.powerCycles)"
        self.powerOnHoursValueField?.stringValue = "\(smart.powerOnHours)"
        
        if let warning = smart.criticalWarning {
            let list = smartCriticalWarnings(warning)
            self.criticalWarningValueField?.stringValue = list.isEmpty ? localizedString("None") : list.joined(separator: ", ")
            self.criticalWarningValueField?.textColor = list.isEmpty ? .textColor : .systemRed
        } else {
            self.criticalWarningValueField?.stringValue = localizedString("Unavailable")
            self.criticalWarningValueField?.textColor = .textColor
        }
        
        if let spare = smart.availableSpare {
            self.availableSpareValueField?.stringValue = "\(spare)%"
            if let threshold = smart.spareThreshold {
                self.availableSpareValueField?.textColor = spare < threshold ? .systemRed : .textColor
                self.availableSpareValueField?.toolTip = "\(localizedString("Threshold")): \(threshold)%"
            }
        } else {
            self.availableSpareValueField?.stringValue = localizedString("Unavailable")
        }
        
        self.unsafeShutdownsValueField?.stringValue = smart.unsafeShutdowns.map { "\($0)" } ?? localizedString("Unavailable")
        
        if let mediaErrors = smart.mediaErrors {
            self.mediaErrorsValueField?.stringValue = "\(mediaErrors)"
            self.mediaErrorsValueField?.textColor = mediaErrors > 0 ? .systemRed : .textColor
        } else {
            self.mediaErrorsValueField?.stringValue = localizedString("Unavailable")
            self.mediaErrorsValueField?.textColor = .textColor
        }
        self.initializedSMART = true
    }
    
    internal func activityCallback(_ value: Disks) {
        let date = Date()
        DispatchQueue.main.async(execute: {
            guard let update = value.first(where: { $0.uuid == self.main?.id }) ?? value.first(where: { $0.root }) else { return }
            let changed = self.latestActivity?.uuid != update.uuid
            self.latestActivity = update
            self.historyControl?.updateHistory(refresh: changed)
            self.chartHistory.append(upload: Double(update.activity.write), download: Double(update.activity.read), at: date)
            self.chart?.historyUpdated()
            guard self.contentLoaded else { return }
            self.renderActivity(update)
        })
    }
    
    private func renderActivity(_ update: drive) {
        let read = update.activity.read
        let write = update.activity.write
        
        self.readState?.toolTip = "Read: \(Units(bytes: read).getReadableSpeed(base: self.base, unit: self.speedUnit))"
        self.readState?.layer?.backgroundColor = read != 0 ? self.readColor.cgColor : NSColor.lightGray.withAlphaComponent(0.75).cgColor
        
        self.writeState?.toolTip = "Write: \(Units(bytes: write).getReadableSpeed(base: self.base, unit: self.speedUnit))"
        self.writeState?.layer?.backgroundColor = write != 0 ? self.writeColor.cgColor : NSColor.lightGray.withAlphaComponent(0.75).cgColor
        
        self.readSpeedValueField?.stringValue = Units(bytes: read).getReadableSpeed(base: self.base, unit: self.speedUnit)
        self.writeSpeedValueField?.stringValue = Units(bytes: write).getReadableSpeed(base: self.base, unit: self.speedUnit)
        
        let stats = update.activity
        self.totalReadValueField?.stringValue = Units(bytes: stats.readBytes).getReadableMemory()
        self.totalReadValueField?.toolTip = "\(stats.readBytes / (512 * 1000))"
        self.totalWrittenValueField?.stringValue = Units(bytes: stats.writeBytes).getReadableMemory()
        self.totalWrittenValueField?.toolTip = "\(stats.writeBytes / (512 * 1000))"
    }
    
    @objc private func openDisk() {
        if let uri = self.uri, let finder = self.finder {
            NSWorkspace.shared.open([uri], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

internal class DiskRow {
    public let uuid: String
    public var gridRow: NSGridRow?
    public var separatorRow: NSGridRow?
    
    private let nameField: NSButton
    private let capacityField: LegendView
    private let bar: BarChartView = BarChartView(size: 6, horizontal: true)
    private let capacityView: NSStackView = NSStackView()
    private let fileSystemField: NSTextField
    private let ejectButton: NSButton = NSButton()
    
    private let uri: URL?
    private let finder: URL?
    
    public var cells: [NSView] { [self.nameField, self.capacityView, self.fileSystemField, self.ejectButton] }
    
    init(_ drive: drive) {
        self.uuid = drive.uuid
        self.uri = drive.path
        self.finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Finder")
        
        self.nameField = NSButton()
        self.nameField.bezelStyle = .inline
        self.nameField.isBordered = false
        self.nameField.contentTintColor = .labelColor
        self.nameField.action = #selector(self.openDisk)
        self.nameField.toolTip = drive.mediaName
        self.nameField.title = drive.mediaName
        self.nameField.cell?.truncatesLastVisibleLine = true
        self.nameField.font = .systemFont(ofSize: 11, weight: .semibold)
        
        self.fileSystemField = LabelField(drive.fileSystem.uppercased())
        self.fileSystemField.font = .systemFont(ofSize: 10, weight: .regular)
        self.fileSystemField.textColor = .tertiaryLabelColor
        
        self.ejectButton.bezelStyle = .inline
        self.ejectButton.isBordered = false
        self.ejectButton.imagePosition = .imageOnly
        self.ejectButton.image = NSImage(systemSymbolName: "eject", accessibilityDescription: localizedString("Eject"))
        self.ejectButton.contentTintColor = .secondaryLabelColor
        self.ejectButton.toolTip = localizedString("Eject")
        self.ejectButton.isEnabled = drive.removable && drive.path != nil
        self.ejectButton.action = #selector(self.ejectDisk)
        
        let topRow = NSStackView()
        topRow.orientation = .horizontal
        self.capacityField = LegendView(id: drive.uuid, size: drive.size, free: drive.free)
        topRow.addArrangedSubview(self.capacityField)
        topRow.addArrangedSubview(NSView())
        
        self.capacityView.orientation = .vertical
        self.capacityView.translatesAutoresizingMaskIntoConstraints = false
        self.capacityView.edgeInsets = NSEdgeInsets(top: 0, left: Constants.Settings.margin, bottom: 0, right: 0)
        
        self.capacityView.addArrangedSubview(topRow)
        self.capacityView.addArrangedSubview(self.bar)
        
        self.update(drive)
        
        self.nameField.target = self
        self.ejectButton.target = self
    }
    
    public func update(_ drive: drive) {
        if self.nameField.title != drive.mediaName {
            self.nameField.title = drive.mediaName
            self.nameField.toolTip = drive.mediaName
        }
        let fs = drive.fileSystem.uppercased()
        if self.fileSystemField.stringValue != fs {
            self.fileSystemField.stringValue = fs
        }
        self.ejectButton.isEnabled = drive.removable && drive.path != nil
        self.capacityField.update(free: drive.free)
        self.bar.setValue(ColorValue(drive.percentage, color: drive.percentage.usageColor()))
    }
    
    @objc private func openDisk() {
        if let uri = self.uri, let finder = self.finder {
            NSWorkspace.shared.open([uri], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    
    @objc private func ejectDisk() {
        guard let uri = self.uri else { return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: uri)
        } catch let err {
            error("failed to eject \(uri.path): \(err.localizedDescription)")
        }
    }
}

private class LegendView: NSStackView {
    private let size: Int64
    private var free: Int64
    private let id: String
    private var ready: Bool = false
    
    private var showUsedSpace: Bool {
        get { Store.shared.bool(key: "\(self.id)_preview_usedSpace", defaultValue: false) }
        set { Store.shared.set(key: "\(self.id)_preview_usedSpace", value: newValue) }
    }
    
    private var legendField: NSTextField? = nil
    
    public init(id: String, size: Int64, free: Int64) {
        self.id = id
        self.size = size
        self.free = free
        
        super.init(frame: .zero)
        self.toolTip = localizedString("Switch view")
        
        let legendField = TextView()
        legendField.font = NSFont.systemFont(ofSize: 11, weight: .light)
        legendField.stringValue = self.legend(free: free)
        legendField.cell?.truncatesLastVisibleLine = true
        
        self.addArrangedSubview(legendField)
        
        self.legendField = legendField
        
        let trackingArea = NSTrackingArea(
            rect: CGRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height),
            options: [NSTrackingArea.Options.activeAlways, NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        self.addTrackingArea(trackingArea)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update(free: Int64) {
        self.free = free
        
        if (self.window?.isVisible ?? false) || !self.ready {
            if let view = self.legendField {
                view.stringValue = self.legend(free: free)
            }
            self.ready = true
        }
    }
    
    private func legend(free: Int64) -> String {
        var value: String
        var percentage: Int
        
        if self.showUsedSpace {
            var usedSpace = self.size - free
            if usedSpace < 0 {
                usedSpace = 0
            }
            percentage = Int((Double(self.size - free) / Double(self.size)) * 100)
            value = localizedString("Used disk memory", DiskSize(usedSpace).getReadableMemory(), DiskSize(self.size).getReadableMemory())
        } else {
            percentage = Int((Double(free) / Double(self.size)).rounded(toPlaces: 2) * 100)
            value = localizedString("Free disk memory", DiskSize(free).getReadableMemory(), DiskSize(self.size).getReadableMemory())
        }
        
        value += " (\(percentage)%)"
        
        return value
    }
    
    override func mouseEntered(with: NSEvent) {
        NSCursor.pointingHand.set()
    }
    
    override func mouseExited(with: NSEvent) {
        NSCursor.arrow.set()
    }
    
    override func mouseDown(with: NSEvent) {
        self.showUsedSpace = !self.showUsedSpace
        
        if let view = self.legendField {
            view.stringValue = self.legend(free: self.free)
        }
    }
}
