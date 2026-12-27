//
//  popup.swift
//  Remote
//
//  Created by Serhiy Mytrovtsiy on 20/05/2026.
//  Using Swift 6.0.
//  Running on macOS 26.5.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal enum RemoteItem {
    case machine(RemoteMachine)
    case host(RemoteHost)
    
    var id: String {
        switch self {
        case .machine(let m): return "machine-\(m.id)"
        case .host(let h): return "host-\(h.id)"
        }
    }
    
    var name: String {
        switch self {
        case .machine(let m): return m.displayName
        case .host(let h): return h.displayName
        }
    }
    
    var url: URL? {
        switch self {
        case .machine(let m): return m.uri
        case .host(let h): return h.uri
        }
    }
    
    var status: Bool {
        switch self {
        case .machine(let m): return m.online
        case .host(let h): return h.lastStatus?.lowercased() == "up"
        }
    }
}

internal class Popup: PopupWrapper {
    internal var loadCallback: ((_ refreshMachines: Bool) -> Void)?
    private var checkedAt: [String: String] = [:]
    private var metrics: [String: RemoteMachineUpdate] = [:]
    private var hostHistory: [String: GridChartData] = [:]
    private var loginPrompt: EmptyView? = nil
    private var emptyView: EmptyView? = nil
    
    private var groups: NSStackView = {
        let view = NSStackView()
        view.spacing = Constants.Popup.spacing*2
        view.orientation = .vertical
        return view
    }()
    
    private var authorized: Bool = SystemStats.shared.isAuthorized
    private var snapshot: RemoteSnapshot?
    private var visible: Bool = false
    private var streams: [[String]: RemoteMachineStream] = [:]
    
    public init(_ module: ModuleType) {
        super.init(module, frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: 0))
        
        self.orientation = .vertical
        self.distribution = .fill
        self.spacing = 0
        self.setClippingResistancePriority(.defaultLow, for: .vertical)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func recalculateHeight() {
        self.emptyView?.isHidden = !self.authorized || !self.groups.arrangedSubviews.isEmpty
        let h = self.fittingSize.height
        if h > 0 && self.frame.size.height != h {
            self.setFrameSize(NSSize(width: self.frame.width, height: h))
            self.sizeCallback?(self.frame.size)
        }
    }
    
    public override func loadContent() {
        self.loginPrompt = EmptyView(height: 60, msg: localizedString("Login to System Stats to see your devices"))
        let emptyView = EmptyView(height: 60, msg: localizedString("Unavailable"))
        self.emptyView = emptyView
        self.addArrangedSubview(emptyView)
        self.authorizationStatus(self.authorized)
    }
    
    public override func unloadContent() {
        self.loginPrompt = nil
        self.emptyView = nil
        self.groups.subviews.forEach { $0.removeFromSuperview() }
    }
    
    public func authorizationStatus(_ status: Bool) {
        self.authorized = status
        if !status {
            self.stopStreams()
            self.snapshot = nil
            self.metrics.removeAll()
            self.hostHistory.removeAll()
            self.checkedAt.removeAll()
            self.groups.subviews.forEach { $0.removeFromSuperview() }
        }
        guard self.contentLoaded else { return }
        if !status {
            if let loginPrompt = self.loginPrompt {
                self.addArrangedSubview(loginPrompt)
            }
            self.groups.removeFromSuperview()
        } else {
            self.loginPrompt?.removeFromSuperview()
            self.addArrangedSubview(self.groups)
            if self.visible { self.loadCallback?(false) }
            if let snapshot = self.snapshot {
                self.render(snapshot)
                return
            }
            self.syncStreams()
        }
        self.recalculateHeight()
    }
    
    public override func appear() {
        super.appear()
        guard !self.visible else { return }
        self.visible = true
        self.loadCallback?(false)
        self.syncStreams()
    }
    
    public override func disappear() {
        super.disappear()
        self.visible = false
        self.stopStreams()
    }
    
    private func syncStreams() {
        guard self.visible, self.authorized else { return }
        let ids = self.groups.arrangedSubviews.compactMap { $0 as? GroupView }.flatMap { $0.visibleMachineIDs }.sorted()
        let limit = RemoteMachineStream.maxMachines
        let batches = stride(from: 0, to: ids.count, by: limit).map { start in
            Array(ids[start..<min(start + limit, ids.count)])
        }
        for (batch, stream) in self.streams where !batches.contains(batch) {
            stream.stop()
            self.streams.removeValue(forKey: batch)
        }
        
        for batch in batches where self.streams[batch] == nil {
            let stream = RemoteMachineStream(machineIDs: batch) { [weak self] update, snapshot in
                self?.apply(update, snapshot: snapshot)
            }
            self.streams[batch] = stream
            stream.start()
        }
    }
    
    private func stopStreams() {
        self.streams.values.forEach { $0.stop() }
        self.streams.removeAll()
    }
    
    private func apply(_ update: RemoteMachineUpdate, snapshot: Bool) {
        let previous = snapshot ? nil : self.metrics[update.machineID]
        if let disks = update.modules?.disk, !disks.isEmpty, disks.keys != previous?.modules?.disk?.keys,
           let machine = self.snapshot?.machines.first(where: { $0.id == update.machineID }),
           disks.keys != machine.modules?.disk?.keys || machine.rootDiskID(in: update.modules) == nil {
            self.loadCallback?(true)
        }
        let preview = RemotePreview(cpu: update.preview?.cpu ?? previous?.preview?.cpu, ram: update.preview?.ram ?? previous?.preview?.ram)
        let merged = RemoteMachineUpdate(machineID: update.machineID, preview: preview, modules: update.modules ?? previous?.modules)
        self.metrics[update.machineID] = merged
        for group in self.groups.arrangedSubviews.compactMap({ $0 as? GroupView }) {
            if let row = group.machineRow(update.machineID) {
                row.updateMetrics(merged)
                break
            }
        }
    }
    
    internal func callback(_ snapshot: RemoteSnapshot) {
        self.snapshot = snapshot
        let machineIDs = Set(snapshot.machines.map { $0.id })
        self.metrics = self.metrics.filter { machineIDs.contains($0.key) }
        let ids = Set(snapshot.hosts.map { $0.id })
        self.hostHistory = self.hostHistory.filter { ids.contains($0.key) }
        self.checkedAt = self.checkedAt.filter { ids.contains($0.key) }
        snapshot.hosts.forEach { host in
            let history = self.hostHistory[host.id] ?? GridChartData(capacity: 24)
            self.hostHistory[host.id] = history
            guard let ts = host.checkTimestamp, self.checkedAt[host.id] != ts else { return }
            self.checkedAt[host.id] = ts
            history.append(host.lastStatus?.lowercased() == "up")
        }
        guard self.contentLoaded else { return }
        self.render(snapshot)
    }
    
    private func render(_ snapshot: RemoteSnapshot) {
        var machineIDs = Set<String>()
        var hostIDs = Set<String>()
        let enabledMachines = snapshot.machines.filter { $0.state && machineIDs.insert($0.id).inserted }
        let enabledHosts = snapshot.hosts.filter { $0.state && hostIDs.insert($0.id).inserted }
        
        let groupById = Dictionary(snapshot.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sortedMachines = enabledMachines.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        let sortedHosts = enabledHosts.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        
        var machinesByGroup: [String: [RemoteMachine]] = [:]
        var ungroupedMachines: [RemoteMachine] = []
        for m in sortedMachines {
            if let gid = m.groupID, !gid.isEmpty, groupById[gid] != nil {
                machinesByGroup[gid, default: []].append(m)
            } else {
                ungroupedMachines.append(m)
            }
        }
        var hostsByGroup: [String: [RemoteHost]] = [:]
        var ungroupedHosts: [RemoteHost] = []
        for h in sortedHosts {
            if let gid = h.displayGroupID, !gid.isEmpty, groupById[gid] != nil {
                hostsByGroup[gid, default: []].append(h)
            } else {
                ungroupedHosts.append(h)
            }
        }
        
        // Desired groups, in order: ungrouped first, then groups (in snapshot order).
        // Each group holds its machines first, then its hosts.
        var groups: [(id: String, title: String?, machines: [RemoteMachine], hosts: [RemoteHost])] = []
        if !ungroupedMachines.isEmpty || !ungroupedHosts.isEmpty {
            groups.append((id: "", title: nil, machines: ungroupedMachines, hosts: ungroupedHosts))
        }
        for group in snapshot.groups {
            let machines = machinesByGroup.removeValue(forKey: group.id) ?? []
            let hosts = hostsByGroup.removeValue(forKey: group.id) ?? []
            if !machines.isEmpty || !hosts.isEmpty {
                groups.append((id: group.id, title: group.name, machines: machines, hosts: hosts))
            }
        }
        
        let views = self.groups.arrangedSubviews.compactMap { $0 as? GroupView }
        let existing = Dictionary(uniqueKeysWithValues: views.map { ($0.id, $0) })
        let ids = Set(groups.map { $0.id })
        views.filter { !ids.contains($0.id) }.forEach { $0.removeFromSuperview() }
        
        groups.enumerated().forEach { (index, sector) in
            let view: GroupView
            if let group = existing[sector.id] {
                view = group
                if self.groups.arrangedSubviews[index] !== view {
                    self.groups.removeArrangedSubview(view)
                    self.groups.insertArrangedSubview(view, at: index)
                }
            } else {
                view = GroupView(id: sector.id, title: sector.title)
                view.toggleCallback = { [weak self] group in
                    guard let self else { return }
                    group.updateRows(history: self.hostHistory, metrics: self.metrics)
                    self.syncStreams()
                    self.recalculateHeight()
                }
                self.groups.insertArrangedSubview(view, at: index)
            }
            view.update(title: sector.title, machines: sector.machines, hosts: sector.hosts)
            view.updateRows(history: self.hostHistory, metrics: self.metrics)
        }
        
        self.syncStreams()
        
        self.recalculateHeight()
    }
}

private class GroupView: NSStackView {
    public let id: String
    public var toggleCallback: ((GroupView) -> Void)?
    
    private var items: [RemoteItem] = []
    private var rows: [String: RemoteItemView] = [:]
    fileprivate var visibleMachineIDs: [String] {
        guard !self.collapsed else { return [] }
        return self.items.compactMap { item in
            if case .machine(let machine) = item { return machine.id }
            return nil
        }
    }
    
    private var titleLabel: LabelField?
    private var header: NSStackView?
    private let statusDot = DotView(color: .tertiaryLabelColor)
    private let chevron = NSImageView()
    private var collapsed: Bool = true
    
    private let body: NSStackView = {
        let v = NSStackView()
        v.orientation = .vertical
        v.distribution = .fill
        v.spacing = 0
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()
    
    public init(id: String, title: String?) {
        self.id = id
        super.init(frame: .zero)
        
        self.orientation = .vertical
        self.distribution = .fill
        self.spacing = 0
        self.translatesAutoresizingMaskIntoConstraints = false
        
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        
        if let title, !title.isEmpty {
            self.body.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 4, right: 2)
            
            let header = NSStackView()
            header.orientation = .horizontal
            header.alignment = .centerY
            header.spacing = 4
            header.edgeInsets = NSEdgeInsets(top: 12, left: Constants.Popup.margins, bottom: 12, right: Constants.Popup.margins)
            header.translatesAutoresizingMaskIntoConstraints = false
            header.setHuggingPriority(NSLayoutConstraint.Priority(500), for: .vertical)
            
            let label = LabelField(title)
            label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.alignment = .left
            self.titleLabel = label
            
            self.chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            self.chevron.contentTintColor = .secondaryLabelColor
            self.updateChevron()
            
            header.addArrangedSubview(self.statusDot)
            header.addArrangedSubview(label)
            header.addArrangedSubview(NSView())
            header.addArrangedSubview(self.chevron)
            self.addArrangedSubview(header)
            self.header = header
            
            header.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
            
            let click = NSClickGestureRecognizer(target: self, action: #selector(self.toggleCollapse))
            header.addGestureRecognizer(click)
            
            self.body.isHidden = self.collapsed
        } else {
            self.collapsed = false
        }
        
        self.addArrangedSubview(self.body)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func updateLayer() {
        self.layer?.backgroundColor = (self.isDarkMode ? NSColor(red: 17/255, green: 17/255, blue: 17/255, alpha: 0.25) : NSColor(red: 245/255, green: 245/255, blue: 245/255, alpha: 1)).cgColor
    }
    
    @objc private func toggleCollapse() {
        self.collapsed.toggle()
        self.body.isHidden = self.collapsed
        self.updateChevron()
        self.toggleCallback?(self)
    }
    
    private func updateChevron() {
        let name = self.collapsed ? "chevron.forward" : "chevron.down"
        self.chevron.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
    
    public func update(title: String?, machines: [RemoteMachine], hosts: [RemoteHost]) {
        if let titleLabel, let title { titleLabel.stringValue = title }
        self.statusDot.setColor(self.aggregateColor(machines: machines, hosts: hosts))
        self.items = machines.map { .machine($0) } + hosts.map { .host($0) }
        
        guard !self.rows.isEmpty else { return }
        let ids = Set(self.items.map { $0.id })
        for (id, row) in self.rows where !ids.contains(id) {
            row.removeFromSuperview()
            self.rows.removeValue(forKey: id)
        }
    }
    
    public func updateRows(history: [String: GridChartData], metrics: [String: RemoteMachineUpdate]) {
        guard !self.collapsed else { return }
        
        self.items.enumerated().forEach { (index, item) in
            let view: RemoteItemView
            if let existing = self.rows[item.id] {
                view = existing
                if self.body.arrangedSubviews[index] !== view {
                    self.body.removeArrangedSubview(view)
                    self.body.insertArrangedSubview(view, at: index)
                }
            } else {
                if case .host(let host) = item {
                    view = RemoteItemView(item, history: history[host.id])
                } else {
                    view = RemoteItemView(item)
                }
                self.rows[item.id] = view
                self.body.insertArrangedSubview(view, at: index)
            }
            view.update(item, metrics: metrics)
            view.setLast(index == self.items.count - 1)
        }
    }
    
    fileprivate func machineRow(_ id: String) -> RemoteItemView? {
        self.collapsed ? nil : self.rows["machine-" + id]
    }
    
    private func aggregateColor(machines: [RemoteMachine], hosts: [RemoteHost]) -> NSColor {
        var up = 0, total = 0
        for m in machines {
            total += 1
            if m.online { up += 1 }
        }
        for h in hosts {
            total += 1
            if h.lastStatus?.lowercased() == "up" { up += 1 }
        }
        if total == 0 { return .tertiaryLabelColor }
        if up == total { return .systemGreen }
        if up == 0 { return .systemRed }
        return .systemYellow
    }
}

private class RemoteItemView: NSStackView {
    private var item: RemoteItem
    
    private let dot = DotView(color: .tertiaryLabelColor)
    private var labelField: LabelField = LabelField()
    
    private lazy var cpu = RemoteUsageView(symbol: "cpu", title: localizedString("CPU"))
    private lazy var ram = RemoteUsageView(symbol: "memorychip", title: localizedString("RAM"), zones: (0.8, 0.95))
    private lazy var gpu = RemoteUsageView(symbol: "tv", title: localizedString("GPU"))
    private lazy var disk = RemoteUsageView(symbol: "internaldrive", title: localizedString("Disk"))
    
    private weak var grid: GridChartView?
    
    private let separator = RemoteSeparator()
    private let rowHeight: CGFloat
    private var heightConstraint: NSLayoutConstraint?
    
    public init(_ item: RemoteItem, history: GridChartData? = nil) {
        self.item = item
        switch item {
        case .machine: self.rowHeight = 71
        case .host:    self.rowHeight = 53
        }
        
        super.init(frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: self.rowHeight))
        let height = self.heightAnchor.constraint(equalToConstant: self.rowHeight)
        height.priority = NSLayoutConstraint.Priority(999)
        height.isActive = true
        self.heightConstraint = height
        self.setContentHuggingPriority(.required, for: .vertical)
        
        self.orientation = .vertical
        self.distribution = .fill
        self.spacing = 0
        self.edgeInsets = NSEdgeInsets(top: Constants.Popup.margins, left: Constants.Popup.margins, bottom: 0, right: Constants.Popup.margins)
        
        let header: NSStackView = {
            let view: NSStackView = NSStackView()
            view.orientation = .horizontal
            view.spacing = 4
            
            self.dot.setColor(item.status ? .systemGreen : .systemRed)
            self.labelField.stringValue = item.name
            
            view.addArrangedSubview(self.dot)
            view.addArrangedSubview(self.labelField)
            view.addArrangedSubview(NSView())
            
            if let url = item.url {
                view.addArrangedSubview(LinkButton(url, size: 10))
            }
            
            return view
        }()
        
        let stats: NSView
        switch item {
        case .machine: stats = self.machineStats()
        case .host:    stats = self.hostStats(history)
        }
        
        self.addArrangedSubview(header)
        self.addArrangedSubview(stats)
        self.addArrangedSubview(self.separator)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func machineStats() -> NSView {
        let view = NSGridView(views: [[self.cpu, self.ram], [self.gpu, self.disk]])
        view.columnSpacing = Constants.Popup.margins
        view.rowSpacing = 4
        view.row(at: 0).topPadding = Constants.Popup.margins
        view.row(at: 1).bottomPadding = Constants.Popup.margins
        view.xPlacement = .fill
        view.yPlacement = .center
        self.cpu.widthAnchor.constraint(equalTo: self.ram.widthAnchor).isActive = true
        return view
    }
    
    private func hostStats(_ history: GridChartData?) -> NSView {
        let view: NSStackView = NSStackView()
        view.spacing = Constants.Popup.margins
        view.orientation = .horizontal
        view.alignment = .centerY
        view.distribution = .fillEqually
        view.translatesAutoresizingMaskIntoConstraints = false
        view.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        
        let grid = GridChartView(grid: (24, 1), history: history)
        grid.heightAnchor.constraint(equalToConstant: 9).isActive = true
        view.addArrangedSubview(grid)
        self.grid = grid
        
        return view
    }
    
    public func update(_ item: RemoteItem, metrics: [String: RemoteMachineUpdate]) {
        self.item = item
        self.labelField.stringValue = item.name
        
        switch item {
        case .machine(let machine):
            self.dot.setColor(machine.online ? .systemGreen : .systemRed)
            self.updateMetrics(metrics[machine.id])
        case .host(let host):
            self.grid?.historyUpdated()
            self.dot.setColor(host.color)
        }
    }
    
    fileprivate func updateMetrics(_ update: RemoteMachineUpdate?) {
        guard case .machine(let machine) = self.item else { return }
        let modules = update?.modules ?? machine.modules
        self.cpu.update(modules?.cpuUsage, preview: update?.preview?.cpu)
        self.ram.update(modules?.ramUsage, preview: update?.preview?.ram)
        let gpu = modules?.gpuUsage
        self.gpu.isHidden = gpu == nil
        self.gpu.update(gpu)
        self.disk.update(machine.diskUsage(in: modules))
    }
    
    public func setLast(_ isLast: Bool) {
        self.separator.isHidden = isLast
        self.heightConstraint?.constant = self.rowHeight + (isLast ? 0 : 1)
    }
}

private class RemoteUsageView: NSStackView {
    private let zones: colorZones
    private let label = TextView()
    private let bar = BarChartView(horizontal: true)
    
    public init(symbol: String, title: String, zones: colorZones = (0.6, 0.8)) {
        self.zones = zones
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.distribution = .fill
        self.alignment = .centerY
        self.spacing = 0
        
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        self.toolTip = title
        
        self.label.usesSingleLineMode = true
        self.label.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        self.label.textColor = .secondaryLabelColor
        self.label.setContentHuggingPriority(.required, for: .horizontal)
        
        let height = self.bar.heightAnchor.constraint(equalToConstant: 4)
        height.priority = .defaultHigh
        height.isActive = true
        self.bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        
        self.addArrangedSubview(icon)
        self.addArrangedSubview(self.label)
        self.addArrangedSubview(self.bar)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update(_ usage: Double?, preview: String? = nil) {
        let value = preview.flatMap { Double($0.dropLast()) }.map { $0 / 100 } ?? usage
        if let value, (0...1).contains(value) {
            let color = value.usageColor(zones: self.zones)
            self.label.stringValue = "\(Int((value * 100).rounded()))%"
            self.label.textColor = value > self.zones.red ? color : .secondaryLabelColor
            self.bar.setValue(ColorValue(value, color: color))
        } else {
            self.label.stringValue = "—"
            self.label.textColor = .secondaryLabelColor
            self.bar.setValue(ColorValue(0))
        }
    }
}

private class RemoteSeparator: NSView {
    public init() {
        super.init(frame: .zero)
        
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
        
        let height = self.heightAnchor.constraint(equalToConstant: 1)
        height.priority = .defaultHigh
        height.isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func updateLayer() {
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
    }
}
