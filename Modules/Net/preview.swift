//
//  preview.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 09/05/2026
//  Using Swift 6.0
//  Running on macOS 26.4
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//  

import Cocoa
import Kit

internal class Preview: PreviewWrapper {
    private var latestProcesses: [Network_Process]?
    private var latestUsage: Network_Usage?
    private var latestConnectivity: Network_Connectivity?
    private let chartHistory = NetworkChartData(capacity: 600)
    private let connectivityHistory = GridChartData(capacity: 300)
    
    private var chart: NetworkChartView? = nil
    private var grid: GridChartView? = nil
    private var historyControl: PreviewHistoryControl? = nil
    
    private var downloadRow: BandwidthPreview? = nil
    private var uploadRow: BandwidthPreview? = nil
    
    private var totalUploadField: ValueField? = nil
    private var totalDownloadField: ValueField? = nil
    private var statusField: StatusBadgeView? = nil
    private var connectivityField: StatusBadgeView? = nil
    private var latencyField: ValueField? = nil
    private var jitterField: ValueField? = nil
    
    private var interfaceField: ValueField? = nil
    private var interfaceStatusField: StatusBadgeView? = nil
    private var macAddressField: ValueField? = nil
    private var connectionTypeField: ValueField? = nil
    private var ssidField: ValueField? = nil
    private var bssidField: ValueField? = nil
    private var standardField: ValueField? = nil
    private var securityField: ValueField? = nil
    private var channelField: ValueField? = nil
    private var signalField: ValueField? = nil
    private var speedField: ValueField? = nil
    
    private var localIPField: ValueField? = nil
    private var publicIPv4Field: ValueField? = nil
    private var publicIPv6Field: ValueField? = nil
    private var dnsField: ValueField? = nil
    
    private var initialized: Bool = false
    private var connectionInitialized: Bool = false
    private var initializedProcesses: Bool = false
    
    private var processes: ProcessesView? = nil
    private var processesSection: PreferencesSection? = nil
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }
    
    private var downloadColorState: SColor = .secondBlue
    private var downloadColor: NSColor {
        var value = NSColor.systemBlue
        if let color = self.downloadColorState.additional as? NSColor {
            value = color
        }
        return value
    }
    private var uploadColorState: SColor = .secondRed
    private var uploadColor: NSColor {
        var value = NSColor.systemRed
        if let color = self.uploadColorState.additional as? NSColor {
            value = color
        }
        return value
    }
    
    private var base: DataSizeBase {
        DataSizeBase(rawValue: Store.shared.string(key: "\(self.module.stringValue)_base", defaultValue: "byte")) ?? .byte
    }
    private var speedUnit: String {
        networkSpeedUnit(from: Store.shared.string(key: "\(self.module.stringValue)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
    }
    
    public init(_ module: ModuleType) {
        super.init(type: module)
    }
    
    public override func loadContent() {
        self.loadColors()
        
        self.addArrangedSubview(PreferencesSection([self.usageView()]))
        
        self.historyControl = PreviewHistoryControl(self.module, reader: UsageReader.self) { [weak self] history in
            self?.chart?.setHistory(history, upload: "upload", download: "download")
        }
        self.addArrangedSubview(PreferencesSection(title: localizedString("Usage history"), accessory: self.historyControl, [self.historyView()]))
        
        self.addArrangedSubview(PreferencesSection(title: localizedString("Connectivity history"), [self.connectivityView()]))
        
        let splitView = NSStackView()
        splitView.orientation = .horizontal
        splitView.distribution = .fillEqually
        splitView.alignment = .top
        let details = self.detailsView()
        let interface = self.interfaceView()
        splitView.addArrangedSubview(PreferencesSection(title: localizedString("Details"), [details]))
        splitView.addArrangedSubview(PreferencesSection(title: localizedString("Interface"), [interface]))
        details.heightAnchor.constraint(equalTo: interface.heightAnchor).isActive = true
        
        self.addArrangedSubview(splitView)
        self.addArrangedSubview(PreferencesSection(title: localizedString("Address"), [self.addressesView()]))
        
        self.addArrangedSubview(self.topProcesses())
        
        if let value = self.latestUsage { self.renderUsage(value) }
        self.renderConnectivity(self.latestConnectivity)
        if let list = self.latestProcesses { self.renderProcesses(list) }
    }
    
    public override func unloadContent() {
        self.processes?.setLock(false)
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.chart = nil
        self.grid = nil
        self.historyControl = nil
        self.downloadRow = nil
        self.uploadRow = nil
        self.totalUploadField = nil
        self.totalDownloadField = nil
        self.statusField = nil
        self.connectivityField = nil
        self.latencyField = nil
        self.jitterField = nil
        self.interfaceField = nil
        self.interfaceStatusField = nil
        self.macAddressField = nil
        self.connectionTypeField = nil
        self.ssidField = nil
        self.bssidField = nil
        self.standardField = nil
        self.securityField = nil
        self.channelField = nil
        self.signalField = nil
        self.speedField = nil
        self.localIPField = nil
        self.publicIPv4Field = nil
        self.publicIPv6Field = nil
        self.dnsField = nil
        self.processes = nil
        self.processesSection = nil
        self.initialized = false
        self.connectionInitialized = false
        self.initializedProcesses = false
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func loadColors() {
        self.downloadColorState = SColor.fromString(Store.shared.string(key: "\(self.module.stringValue)_downloadColor", defaultValue: self.downloadColorState.key))
        self.uploadColorState = SColor.fromString(Store.shared.string(key: "\(self.module.stringValue)_uploadColor", defaultValue: self.uploadColorState.key))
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
        
        let download = BandwidthPreview(icon: "arrow.down", title: localizedString("Downloading"), color: self.downloadColor)
        let upload = BandwidthPreview(icon: "arrow.up", title: localizedString("Uploading"), color: self.uploadColor)
        self.downloadRow = download
        self.uploadRow = upload
        
        let zero = Units(bytes: 0).getReadableTuple(base: self.base, unit: self.speedUnit)
        for row in [upload, download] {
            row.setSpeed(zero.0, unit: zero.1)
            view.addArrangedSubview(row)
        }
        upload.widthAnchor.constraint(equalTo: download.widthAnchor).isActive = true
        
        return view
    }
    
    private func historyView() -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = Constants.Settings.margin*2
        view.heightAnchor.constraint(equalToConstant: 140).isActive = true
        
        let chart = NetworkChartView(num: 600, history: self.chartHistory)
        self.chart = chart
        chart.setColors(in: self.downloadColor, out: self.uploadColor)
        chart.setLegend(x: true, y: false)
        view.addArrangedSubview(chart)
        
        return view
    }
    
    private func connectivityView() -> NSView {
        let view: NSStackView = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = Constants.Settings.margin*2
        view.heightAnchor.constraint(equalToConstant: 80).isActive = true
        
        let grid = GridChartView(grid: (50, 6), history: self.connectivityHistory)
        self.grid = grid
        view.addArrangedSubview(grid)
        
        return view
    }
    
    private func detailsView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.totalUploadField = previewRow(view, color: self.uploadColor, title: "\(localizedString("Total upload")):", value: "0")
        self.totalDownloadField = previewRow(view, color: self.downloadColor, title: "\(localizedString("Total download")):", value: "0")
        self.statusField = previewBadgeRow(view, title: "\(localizedString("Status")):", ok: "Online", notOk: "Offline")
        self.connectivityField = previewBadgeRow(view, title: "\(localizedString("Internet connection")):", ok: "Online", notOk: "Offline")
        self.latencyField = previewRow(view, title: "\(localizedString("Latency")):", value: "0 ms")
        self.jitterField = previewRow(view, title: "\("Jitter"):", value: "0 ms")
        
        return view
    }
    
    private func interfaceView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .gravityAreas
        view.spacing = 2
        
        self.interfaceField = previewRow(view, title: "\(localizedString("Interface")):", value: localizedString("Unknown"))
        self.interfaceStatusField = previewBadgeRow(view, title: "\(localizedString("Status")):")
        self.connectionTypeField = previewRow(view, title: "\(localizedString("Connection type")):", value: localizedString("Unknown"))
        self.macAddressField = previewRow(view, title: "\(localizedString("Physical address")):", value: localizedString("Unknown"))
        self.macAddressField?.isSelectable = true
        self.ssidField = previewRow(view, title: "\(localizedString("Network")):", value: "")
        self.ssidField?.superview?.isHidden = true
        self.bssidField = previewRow(view, title: "\("BSSID"):", value: "")
        self.bssidField?.isSelectable = true
        self.bssidField?.superview?.isHidden = true
        self.standardField = previewRow(view, title: "\(localizedString("Standard")):", value: "")
        self.standardField?.superview?.isHidden = true
        self.securityField = previewRow(view, title: "\(localizedString("Security")):", value: "")
        self.securityField?.superview?.isHidden = true
        self.channelField = previewRow(view, title: "\(localizedString("Channel")):", value: "")
        self.channelField?.superview?.isHidden = true
        self.signalField = previewRow(view, title: "\(localizedString("Signal")):", value: "")
        self.signalField?.superview?.isHidden = true
        self.speedField = previewRow(view, title: "\(localizedString("Speed")):", value: localizedString("Unknown"))
        
        return view
    }
    
    private func addressesView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = 2
        
        self.localIPField = previewRow(view, title: "\(localizedString("Local IP")):", value: localizedString("Unknown"))
        self.localIPField?.isSelectable = true
        self.publicIPv4Field = previewRow(view, title: "\(localizedString("Public IP")) (v4):", value: "")
        self.publicIPv4Field?.isSelectable = true
        self.publicIPv4Field?.superview?.isHidden = true
        self.publicIPv6Field = previewRow(view, title: "\(localizedString("Public IP")) (v6):", value: "")
        self.publicIPv6Field?.isSelectable = true
        self.publicIPv6Field?.superview?.isHidden = true
        self.dnsField = previewRow(view, title: "\(localizedString("DNS Server")):", value: localizedString("Unknown"))
        self.dnsField?.isSelectable = true
        
        return view
    }
    
    private func topProcesses() -> NSView {
        let view = ProcessesView(
            values: [(localizedString("Downloading"), self.downloadColor), (localizedString("Uploading"), self.uploadColor)],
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
    
    public func processCallback(_ list: [Network_Process]?) {
        guard let list else { return }
        
        DispatchQueue.main.async(execute: {
            self.latestProcesses = list
            guard self.contentLoaded else { return }
            self.renderProcesses(list)
        })
    }
    
    private func renderProcesses(_ list: [Network_Process]) {
        guard (self.window?.isVisible ?? false) || !self.initializedProcesses, let view = self.processes else { return }
        
        for i in 0..<view.count {
            if list.indices.contains(i) {
                let process = list[i]
                let download = Units(bytes: Int64(process.download)).getReadableSpeed(base: self.base, unit: self.speedUnit)
                let upload = Units(bytes: Int64(process.upload)).getReadableSpeed(base: self.base, unit: self.speedUnit)
                view.set(i, process, [download, upload])
            } else {
                view.set(i, nil, [])
            }
        }
        self.initializedProcesses = true
    }
    
    public func usageCallback(_ value: Network_Usage) {
        let date = Date()
        DispatchQueue.main.async(execute: {
            self.latestUsage = value
            self.chartHistory.append(upload: Double(value.bandwidth.upload), download: Double(value.bandwidth.download), at: date)
            self.chart?.historyUpdated()
            self.historyControl?.updateHistory()
            guard self.contentLoaded else { return }
            self.renderUsage(value)
        })
    }
    
    private func renderUsage(_ value: Network_Usage) {
        if (self.window?.isVisible ?? false) || !self.initialized {
            let upload = Units(bytes: value.bandwidth.upload).getReadableTuple(base: self.base, unit: self.speedUnit)
            let download = Units(bytes: value.bandwidth.download).getReadableTuple(base: self.base, unit: self.speedUnit)
            
            self.uploadRow?.setSpeed(upload.0, unit: upload.1)
            self.downloadRow?.setSpeed(download.0, unit: download.1)
            
            self.totalUploadField?.stringValue = Units(bytes: value.total.upload).getReadableMemory()
            self.totalDownloadField?.stringValue = Units(bytes: value.total.download).getReadableMemory()
            
            self.statusField?.setStatus(value.status)
            
            if let interface = value.interface {
                self.interfaceField?.stringValue = "\(interface.displayName) (\(interface.BSDName))"
                self.interfaceStatusField?.setStatus(interface.status)
                self.macAddressField?.stringValue = interface.address
                self.speedField?.stringValue = "\(Int(interface.transmitRate.rounded()))Mbps"
            } else {
                self.interfaceField?.stringValue = localizedString("Unknown")
                self.interfaceStatusField?.setStatus(nil)
                self.macAddressField?.stringValue = localizedString("Unknown")
                self.speedField?.stringValue = localizedString("Unknown")
            }
            
            self.connectionTypeField?.stringValue = value.connectionType?.rawValue.capitalized ?? localizedString("Unknown")
            
            let isWifi = value.connectionType == .wifi
            
            if isWifi, let ssid = value.wifiDetails.ssid {
                self.ssidField?.stringValue = ssid
                self.ssidField?.superview?.isHidden = false
            } else {
                self.ssidField?.superview?.isHidden = true
            }
            
            if isWifi, let bssid = value.wifiDetails.bssid {
                self.bssidField?.stringValue = bssid
                self.bssidField?.superview?.isHidden = false
            } else {
                self.bssidField?.superview?.isHidden = true
            }
            
            if isWifi, let standard = value.wifiDetails.standard {
                self.standardField?.stringValue = standard
                self.standardField?.superview?.isHidden = false
            } else {
                self.standardField?.superview?.isHidden = true
            }
            
            if isWifi, let security = value.wifiDetails.security {
                self.securityField?.stringValue = security
                self.securityField?.superview?.isHidden = false
            } else {
                self.securityField?.superview?.isHidden = true
            }
            
            if isWifi, let channel = value.wifiDetails.channel {
                var str = channel
                var extras: [String] = []
                if let band = value.wifiDetails.channelBand { extras.append(band) }
                if let width = value.wifiDetails.channelWidth { extras.append(width) }
                if !extras.isEmpty {
                    str += " (\(extras.joined(separator: ", ")))"
                }
                self.channelField?.stringValue = str
                self.channelField?.superview?.isHidden = false
            } else {
                self.channelField?.superview?.isHidden = true
            }
            
            if isWifi, let rssi = value.wifiDetails.RSSI {
                var str = "\(rssi) dBm"
                if let noise = value.wifiDetails.noise {
                    str += " (\(localizedString("Noise")): \(noise) dBm)"
                }
                self.signalField?.stringValue = str
                self.signalField?.superview?.isHidden = false
            } else {
                self.signalField?.superview?.isHidden = true
            }
            
            var localIP = localizedString("Unknown")
            if let v4 = value.laddr.v4, !v4.isEmpty {
                localIP = v4
            } else if let v6 = value.laddr.v6, !v6.isEmpty {
                localIP = v6
            }
            self.localIPField?.stringValue = localIP
            
            if let v4 = value.raddr.v4, !v4.isEmpty {
                var ip = v4
                if let cc = value.raddr.countryCode, !cc.isEmpty {
                    if let flag = countryFlag(cc) {
                        ip += " (\(flag) \(cc))"
                    } else {
                        ip += " (\(cc))"
                    }
                }
                self.publicIPv4Field?.stringValue = ip
                self.publicIPv4Field?.superview?.isHidden = false
            } else {
                self.publicIPv4Field?.superview?.isHidden = true
            }
            
            if let v6 = value.raddr.v6, !v6.isEmpty {
                var ip = v6
                if let cc = value.raddr.countryCode, !cc.isEmpty {
                    if let flag = countryFlag(cc) {
                        ip += " (\(flag) \(cc))"
                    } else {
                        ip += " (\(cc))"
                    }
                }
                self.publicIPv6Field?.stringValue = ip
                self.publicIPv6Field?.superview?.isHidden = false
            } else {
                self.publicIPv6Field?.superview?.isHidden = true
            }
            
            if !value.dns.isEmpty {
                self.dnsField?.stringValue = value.dns.joined(separator: ", ")
            } else {
                self.dnsField?.stringValue = localizedString("Unknown")
            }
            
            self.initialized = true
        }
        
        if let chart = self.chart {
            chart.setBase(self.base)
            chart.setSpeedUnit(self.speedUnit)
        }
    }
    
    public func connectivityCallback(_ value: Network_Connectivity?) {
        let date = Date()
        DispatchQueue.main.async(execute: {
            self.latestConnectivity = value
            if let value {
                self.connectivityHistory.append(value.status, at: date)
                self.grid?.historyUpdated()
            }
            guard self.contentLoaded else { return }
            self.renderConnectivity(value)
        })
    }
    
    private func renderConnectivity(_ value: Network_Connectivity?) {
        if (self.window?.isVisible ?? false) || !self.connectionInitialized {
            if let value {
                self.connectivityField?.setStatus(value.status)
                self.latencyField?.stringValue = "\(Int(value.latency)) ms"
                self.jitterField?.stringValue = "\(Int(value.jitter)) ms"
            }
            self.connectionInitialized = true
        }
    }
}

private class BandwidthPreview: NSView {
    private let valueView = NSTextField(labelWithString: "")
    private let unitView = NSTextField(labelWithString: "")
    private let title: String
    
    public init(icon: String, title: String, color: NSColor) {
        self.title = title
        super.init(frame: .zero)
        
        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        iconView.contentTintColor = color
        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        
        let tile = NSView()
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.backgroundColor = color.withAlphaComponent(0.1).cgColor
        tile.addSubview(iconView)
        
        self.valueView.font = .monospacedDigitSystemFont(ofSize: 26, weight: .bold)
        self.valueView.textColor = color
        self.valueView.lineBreakMode = .byTruncatingTail
        self.valueView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.unitView.font = .systemFont(ofSize: 14, weight: .semibold)
        self.unitView.textColor = color
        
        let speed = NSStackView(views: [self.valueView, self.unitView])
        speed.alignment = .firstBaseline
        speed.spacing = 2
        
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        
        let details = NSStackView(views: [speed, label])
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 0
        
        let content = NSStackView(views: [tile, details])
        content.alignment = .centerY
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(content)
        
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 36),
            tile.heightAnchor.constraint(equalTo: tile.widthAnchor),
            iconView.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: self.centerXAnchor, constant: -70),
            content.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            content.trailingAnchor.constraint(lessThanOrEqualTo: self.trailingAnchor),
            content.heightAnchor.constraint(lessThanOrEqualTo: self.heightAnchor)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setSpeed(_ value: String, unit: String) {
        self.valueView.stringValue = value
        self.unitView.stringValue = unit
        self.toolTip = "\(self.title): \(value) \(unit)"
    }
}
