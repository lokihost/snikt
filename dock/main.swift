import AppKit

/// 비활성 패널에서도 첫 클릭을 바로 받는 버튼. 안에 넣은 글자·게이지가 클릭을 가로채지 않는다.
final class BarButton: NSButton {
    var appID = ""
    var url: URL?
    var pinnedBlockIndex: Int?
    weak var tileView: NSView?
    var onLeftMouseDown: ((BarButton, NSEvent) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {
        if let onLeftMouseDown, !event.modifierFlags.contains(.control) {
            onLeftMouseDown(self, event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// 앱 아이콘별 컨텍스트 메뉴. 버튼마다 독립으로 붙어 오른쪽 클릭·Control+클릭·손쉬운 사용 모두 정확한 앱을 가리킨다.
final class AppIconMenu: NSMenu {
    let appID: String
    let isPinned: Bool
    init(appID: String, isPinned: Bool) {
        self.appID = appID
        self.isPinned = isPinned
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

/// Finder 에서 .app 을 막대에 끌어다 놓을 수 있게 받는 Liquid Glass 묶음 뷰.
final class DockDropView: NSGlassEffectContainerView {
    var onExternalDrag: (([URL], NSPoint) -> NSDragOperation)?
    var onExternalExit: (() -> Void)?
    var onExternalDrop: (([URL], NSPoint) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func appURLs(from sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == "app" }
    }

    private func screenPoint(for sender: NSDraggingInfo) -> NSPoint {
        window?.convertPoint(toScreen: sender.draggingLocation) ?? NSEvent.mouseLocation
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = appURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        return onExternalDrag?(urls, screenPoint(for: sender)) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = appURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        return onExternalDrag?(urls, screenPoint(for: sender)) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onExternalExit?() }
    override func draggingEnded(_ sender: NSDraggingInfo) { onExternalExit?() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = appURLs(from: sender)
        guard !urls.isEmpty else { return false }
        return onExternalDrop?(urls, screenPoint(for: sender)) ?? false
    }
}

final class Gauge: NSView {
    let pct: Double?
    init(_ pct: Double?) {
        self.pct = pct
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 4).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        guard let pct, pct > 0 else { return }
        (pct < 10 ? NSColor.systemRed : pct < 25 ? .systemOrange : .systemTeal).setFill()
        let width = max(4, bounds.width * pct / 100)
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: 4), xRadius: 2, yRadius: 2).fill()
    }
}

@MainActor func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
    field.textColor = color
    return field
}

@MainActor func stack(_ views: [NSView], _ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat,
           align: NSLayoutConstraint.Attribute) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = orientation
    stack.spacing = spacing
    stack.alignment = align
    return stack
}

/// 유리 판 안쪽 여백만 잡는다. 배경색을 덮지 않아 Liquid Glass 질감과 시스템 투명도 설정을 그대로 따른다.
@MainActor func inset(_ content: NSView, x: CGFloat, y: CGFloat) -> NSView {
    let container = NSView()
    content.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(content)
    let safe = container.safeAreaLayoutGuide  // 팝오버 화살표 자리를 뺀 안쪽
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: x),
        content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -x),
        content.topAnchor.constraint(equalTo: safe.topAnchor, constant: y),
        content.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -y),
    ])
    return container
}

/// 메뉴 안에서 끌고 있는 동안 즉시 반영하고 마우스를 놓을 때 한 번만 저장하는 슬라이더.
final class MenuSlider: NSSlider {
    var onDrag: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        super.mouseDown(with: event)
        onCommit?(doubleValue)
    }

    override func accessibilityPerformIncrement() -> Bool {
        let ok = super.accessibilityPerformIncrement()
        if ok { onDrag?(doubleValue); onCommit?(doubleValue) }
        return ok
    }

    override func accessibilityPerformDecrement() -> Bool {
        let ok = super.accessibilityPerformDecrement()
        if ok { onDrag?(doubleValue); onCommit?(doubleValue) }
        return ok
    }
}

/// 유리 판(NSGlassEffectView)과 내용(글자·아이콘)을 형제 뷰로 분리해 투명도가 유리 판에만 적용되게 한 블록 컨테이너.
final class BlockPlateView: NSView {
    let glass = NSGlassEffectView()
    let contentStack: NSStackView
    private var thicknessConstraint: NSLayoutConstraint?
    private var minLengthConstraint: NSLayoutConstraint?
    let isEmptyApps: Bool

    init(content: NSStackView, isVertical: Bool, isEmptyApps: Bool, opacity: Double) {
        self.contentStack = content
        self.isEmptyApps = isEmptyApps
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        glass.style = .regular
        glass.cornerRadius = 20
        glass.alphaValue = CGFloat(opacity)
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        let body = inset(content, x: isVertical ? 0 : 12, y: isVertical ? 12 : 0)
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: topAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let thickness = isVertical
            ? widthAnchor.constraint(equalToConstant: 64)
            : heightAnchor.constraint(equalToConstant: 64)
        thickness.isActive = true
        thicknessConstraint = thickness

        if isEmptyApps {
            let minLen = isVertical
                ? heightAnchor.constraint(greaterThanOrEqualToConstant: 68)
                : widthAnchor.constraint(greaterThanOrEqualToConstant: 68)
            minLen.isActive = true
            minLengthConstraint = minLen
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyMetrics(iconSize: CGFloat, opacity: Double) {
        let thickness = iconSize + 20
        thicknessConstraint?.constant = thickness
        minLengthConstraint?.constant = iconSize + 24
        glass.cornerRadius = min(32, max(14, (thickness * 0.3125).rounded()))
        glass.alphaValue = CGFloat(opacity)
    }
}

/// macOS 26 공개 API 기반 Liquid Glass 판(드래그 배지 등 단발 보조 뷰용).
@MainActor func glassPlate(_ content: NSView, radius: CGFloat, x: CGFloat, y: CGFloat) -> NSGlassEffectView {
    let glass = NSGlassEffectView()
    glass.style = .regular
    glass.cornerRadius = radius
    glass.contentView = inset(content, x: x, y: y)
    return glass
}

/// com.apple.dock 숨김·복구를 직렬화한다. SIGTERM·SIGINT 에서도 안전하게 부를 수 있다.
final class SystemDockController: @unchecked Sendable {
    let restoreURL: URL
    private let lock = NSLock()

    init(restoreURL: URL) { self.restoreURL = restoreURL }

    var hasRestoreFile: Bool { FileManager.default.fileExists(atPath: restoreURL.path) }

    func readDefaults() -> DockDefaults {
        let domain = "com.apple.dock" as CFString
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        func raw(_ key: String) -> Any? {
            CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        return DockDefaults(
            autohide: (raw("autohide") as? NSNumber)?.boolValue,
            autohideDelay: (raw("autohide-delay") as? NSNumber)?.doubleValue
        )
    }

    func hide() throws {
        lock.lock()
        defer { lock.unlock() }
        let plan = try prepareDockHide(current: readDefaults(), restoreURL: restoreURL)
        if let snapshot = plan.snapshotToSave {
            if try !saveDockRestore(snapshot, to: restoreURL) {
                _ = try loadDockRestore(from: restoreURL)
            }
        }
        for argv in plan.commands {
            _ = try runCommand(argv, timeout: 10)
        }
    }

    @discardableResult
    func restoreIfNeeded() -> DockRestoreOutcome {
        lock.lock()
        defer { lock.unlock() }
        let outcome = performDockRestore(
            restoreURL: restoreURL,
            hasPreferenceKey: { key in
                let domain = "com.apple.dock" as CFString
                CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                return CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) != nil
            },
            execute: { argv in
                _ = try runCommand(argv, timeout: 10)
            }
        )
        if case .failed(let error) = outcome {
            NSLog("원래 Dock 복구 실패: %@", error.localizedDescription)
        }
        return outcome
    }
}

/// @MainActor 밖에서 시그널 핸들러를 만든다(Swift 6 는 @MainActor 안의 클로저에 메인 스레드 검사를 붙인다).
func makeSignalSources(for controller: SystemDockController, queue: DispatchQueue) -> [DispatchSourceSignal] {
    [SIGTERM, SIGINT].map { sig in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
        source.setEventHandler {
            controller.restoreIfNeeded()
            _exit(0)
        }
        source.resume()
        return source
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let supportDir: URL
    let configURL: URL
    let dockController: SystemDockController
    var config = Config()
    var configError: String?
    var lastError: String?

    var providers: [Provider] = []
    var updatedAt: Date?
    var usageError: String?
    var usageBroken = 0  // 마지막 성공 출력에서 읽지 못한 항목 수
    var usageRunning = false

    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let usageButton = BarButton(title: "", target: nil, action: nil)
    let glassContainer = DockDropView()
    let bar = stack([], .horizontal, spacing: 10, align: .centerY)
    let menu = NSMenu()
    let usageMenu = NSMenu()
    var shown: [ShownBlock] = []
    var renderedPosition: DockPosition = .bottom
    var appsBlockRows: [Int: (glass: BlockPlateView, row: NSStackView, hasTitle: Bool)] = [:]
    var isDragging = false
    var isExternalDragging = false
    var pendingAppsRefresh = false
    var dropPlaceholder: NSView?
    var currentDropSlot: (blockIndex: Int, beforeAppID: String?)?
    let iconWidths = NSHashTable<NSLayoutConstraint>.weakObjects()  // 블록을 버리면 같이 사라진다
    let providerIconWidths = NSHashTable<NSLayoutConstraint>.weakObjects()
    let usageWrapConstraints = NSHashTable<NSLayoutConstraint>.weakObjects()
    let popover = NSPopover()
    var clickMonitor: Any?
    let signalQueue = DispatchQueue(label: "lab.docklab.signal")
    var signalSources: [DispatchSourceSignal] = []

    override init() {
        let dir = ProcessInfo.processInfo.environment["DOCKLAB_SUPPORT_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "DockLab")
        supportDir = dir
        configURL = dir.appending(path: "config.json")
        dockController = SystemDockController(restoreURL: dir.appending(path: "dock-restore.json"))
        super.init()
        installSignalHandlers()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildPanel()
        applyConfigLoad(isStartup: true)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(appsChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(layoutBar),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let timer = Timer.scheduledTimer(timeInterval: 300, target: self, selector: #selector(refreshUsage), userInfo: nil, repeats: true)
        timer.tolerance = 15
        panel.orderFrontRegardless()
    }

    func applicationWillTerminate(_ notification: Notification) {
        dockController.restoreIfNeeded()
    }

    func installSignalHandlers() {
        signalSources = makeSignalSources(for: dockController, queue: signalQueue)
    }

    // MARK: 막대

    func buildPanel() {
        usageButton.isBordered = false
        usageButton.target = self
        usageButton.action = #selector(togglePopover)

        menu.autoenablesItems = false
        usageMenu.autoenablesItems = false
        menu.delegate = self
        usageMenu.delegate = self
        menuNeedsUpdate(menu)
        menuNeedsUpdate(usageMenu)
        bar.menu = menu
        glassContainer.menu = menu
        usageButton.menu = usageMenu  // 손쉬운 사용의 '메뉴 보기'는 버튼 자신의 메뉴만 연다

        glassContainer.spacing = 0  // 블록 사이는 띄운 채 유리 렌더링만 한 묶음으로 처리한다
        glassContainer.contentView = bar
        glassContainer.onExternalDrag = { [weak self] urls, point in self?.handleExternalDrag(urls: urls, at: point) ?? [] }
        glassContainer.onExternalExit = { [weak self] in self?.handleExternalExit() }
        glassContainer.onExternalDrop = { [weak self] urls, point in self?.handleExternalDrop(urls: urls, at: point) ?? false }
        panel.contentView = glassContainer
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.title = "DockLab"
        popover.behavior = .transient
        popover.delegate = self
    }

    func blockPlates() -> [BlockPlateView] {
        bar.arrangedSubviews.compactMap { $0 as? BlockPlateView }
    }

    func applyIconMetrics(_ iconW: CGFloat) {
        let opacity = config.appearance.opacity
        for constraint in iconWidths.allObjects where (constraint.firstItem as? NSView)?.window != nil {
            constraint.constant = iconW
        }
        let providerW = max(16, (iconW * 28 / 44).rounded())
        for constraint in providerIconWidths.allObjects where (constraint.firstItem as? NSView)?.window != nil {
            constraint.constant = providerW
        }
        for constraint in usageWrapConstraints.allObjects where (constraint.firstItem as? NSView)?.window != nil {
            constraint.constant = max(44, iconW + 8)
        }
        for plate in blockPlates() {
            plate.applyMetrics(iconSize: iconW, opacity: opacity)
        }
    }

    func applyOpacity() {
        let alpha = CGFloat(config.appearance.opacity)
        for plate in blockPlates() {
            plate.glass.alphaValue = alpha
        }
    }

    @objc func layoutBar() {
        guard let screen = NSScreen.screens.first else { return }
        let position = config.appearance.position
        let preferred = config.appearance.iconSize
        bar.orientation = position.isVertical ? .vertical : .horizontal
        bar.alignment = position.isVertical ? .centerX : .centerY

        let activeIcons = iconWidths.allObjects.filter { ($0.firstItem as? NSView)?.window != nil }
        let activeProviderIcons = providerIconWidths.allObjects.filter { ($0.firstItem as? NSView)?.window != nil }
        let scalableCount = activeIcons.count + (position.isVertical ? activeProviderIcons.count : 0)

        applyIconMetrics(preferred)
        let maxLen = maxBarLength(screen: screen.frame, visible: screen.visibleFrame,
                                  position: position, replaceSystemDock: config.replaceSystemDock)
        let measured = position.isVertical ? bar.fittingSize.height : bar.fittingSize.width
        var effective = fittedIconSize(base: preferred, count: max(scalableCount, 1), measuredLength: measured,
                                       screen: screen.frame, visible: screen.visibleFrame,
                                       position: position, replaceSystemDock: config.replaceSystemDock)
        if effective != preferred {
            applyIconMetrics(effective)
            let remeasured = position.isVertical ? bar.fittingSize.height : bar.fittingSize.width
            if remeasured > maxLen, effective > Appearance.minDisplayIconSize {
                effective = iconSize(base: effective, count: max(activeIcons.count, 1), overflow: remeasured - maxLen)
                applyIconMetrics(effective)
            }
        }

        let size = bar.fittingSize
        let origin = barOrigin(size: size, screen: screen.frame, visible: screen.visibleFrame,
                               dock: readSystemDock(), replaceSystemDock: config.replaceSystemDock,
                               position: position)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// 원래 Dock 의 위치·크기를 읽기만 한다.
    func readSystemDock() -> SystemDock {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) }
        func number(_ key: String) -> CGFloat { CGFloat((value(key) as? NSNumber)?.doubleValue ?? 64) }
        let magnified = value("magnification") as? Bool ?? false
        let rawOrientation = value("orientation") as? String ?? "bottom"
        let orientation = SystemDock.Orientation(rawValue: rawOrientation) ?? .bottom
        return SystemDock(orientation: orientation,
                          autohide: value("autohide") as? Bool ?? false,
                          tileSize: max(number("tilesize"), magnified ? number("largesize") : 0))
    }

    // MARK: 앱

    @objc func appsChanged() {
        // 종료 알림 시점에는 목록이 아직 안 바뀌었을 수 있어 다음 차례에 읽는다.
        DispatchQueue.main.async { self.refreshApps() }
    }

    func refreshApps(forDragTransition: Bool = false) {
        if !forDragTransition && (isDragging || isExternalDragging) {
            pendingAppsRefresh = true
            return
        }
        var running: [String: NSRunningApplication] = [:]
        var order: [String] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            if running.updateValue(app, forKey: id) == nil { order.append(id) }
        }
        let position = config.appearance.position
        let orientationChanged = position != renderedPosition
        let blocks = blocksToShow(config.blocks, running: order, installed: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }, needsUsage: configError != nil, includeEmptyApps: isDragging || isExternalDragging)
        guard orientationChanged || blocks != shown else { return }

        // 방향이 같으면 바뀐 블록만 새로 만든다. 방향이 바뀌었으면 블록 배치를 새로 짠다.
        var old = orientationChanged ? [] : Array(zip(shown, bar.arrangedSubviews))
        if orientationChanged {
            bar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
        let views = blocks.map { block in
            if let index = old.firstIndex(where: { $0.0 == block }) { return old.remove(at: index).1 }
            return blockView(block, running: running, position: position)
        }
        old.forEach { $0.1.removeFromSuperview() }
        for (index, view) in views.enumerated() where index >= bar.arrangedSubviews.count || bar.arrangedSubviews[index] !== view {
            bar.insertArrangedSubview(view, at: index)
        }
        appsBlockRows = [:]
        for (block, view) in zip(blocks, views) where block.type == .apps {
            if let idx = block.blockIndex, let plate = view as? BlockPlateView {
                appsBlockRows[idx] = (glass: plate, row: plate.contentStack, hasTitle: block.title != nil)
            }
        }
        shown = blocks
        renderedPosition = position
        layoutBar()
    }

    /// 블록은 모두 같은 두께·같은 모양의 판이다.
    func blockView(_ block: ShownBlock, running: [String: NSRunningApplication], position: DockPosition) -> NSView {
        let isVertical = position.isVertical
        var views: [NSView] = switch block.type {
        case .usage: [usageButton]
        case .trash: [trashTile(position: position)]
        case .apps: block.apps.map { tile($0, app: running[$0.id], pinnedBlockIndex: block.blockIndex, position: position) }
        case .running: block.apps.map { tile($0, app: running[$0.id], pinnedBlockIndex: nil, position: position) }
        }
        if let title = block.title {
            let field = label(title, size: 11, weight: .semibold, color: .secondaryLabelColor)
            field.lineBreakMode = .byTruncatingTail
            let maxW = field.widthAnchor.constraint(lessThanOrEqualToConstant: isVertical ? 52 : 120)
            if isVertical { usageWrapConstraints.add(maxW) }
            maxW.isActive = true
            views.insert(field, at: 0)
        }
        let row = stack(views, isVertical ? .vertical : .horizontal, spacing: 6, align: isVertical ? .centerX : .centerY)
        let plate = BlockPlateView(content: row, isVertical: isVertical,
                                   isEmptyApps: block.type == .apps && block.apps.isEmpty,
                                   opacity: config.appearance.opacity)
        plate.menu = block.type == .usage ? usageMenu : menu
        return plate
    }

    func runningMarkView(visible: Bool, isVertical: Bool) -> NSBox {
        let mark = NSBox()
        mark.boxType = .custom
        mark.setAccessibilityElement(false)
        mark.borderWidth = 0
        mark.cornerRadius = 1.5
        mark.fillColor = visible ? .secondaryLabelColor : .clear
        mark.widthAnchor.constraint(equalToConstant: isVertical ? 3 : 12).isActive = true
        mark.heightAnchor.constraint(equalToConstant: isVertical ? 12 : 3).isActive = true
        return mark
    }

    func makeTileContainer(button: BarButton, running: Bool, position: DockPosition) -> NSStackView {
        let mark = runningMarkView(visible: running, isVertical: position.isVertical)
        switch position {
        case .bottom:
            return stack([button, mark], .vertical, spacing: 3, align: .centerX)
        case .top:
            return stack([mark, button], .vertical, spacing: 3, align: .centerX)
        case .left:
            return stack([mark, button], .horizontal, spacing: 3, align: .centerY)
        case .right:
            return stack([button, mark], .horizontal, spacing: 3, align: .centerY)
        }
    }

    func trashTile(position: DockPosition) -> NSView {
        let button = BarButton(title: "", target: self, action: #selector(openTrash))
        button.isBordered = false
        button.image = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns")
            ?? NSImage(systemSymbolName: "trash", accessibilityDescription: "휴지통")
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = "휴지통"
        button.menu = menu
        button.setAccessibilityLabel("휴지통")
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
        return makeTileContainer(button: button, running: false, position: position)
    }

    @objc func openTrash() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")
        if let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            NSWorkspace.shared.open([trashURL], withApplicationAt: finderURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { NSLog("휴지통을 열지 못함: %@", error.localizedDescription) }
            }
        } else {
            NSWorkspace.shared.open(trashURL)
        }
    }

    func tile(_ entry: AppEntry, app: NSRunningApplication?, pinnedBlockIndex: Int?, position: DockPosition) -> NSView {
        let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.id)
        let name = app?.localizedName ?? url.map { FileManager.default.displayName(atPath: $0.path) } ?? entry.id
        let button = BarButton(title: "", target: self, action: #selector(openApp))
        button.appID = entry.id
        button.url = url
        button.pinnedBlockIndex = pinnedBlockIndex
        button.isBordered = false
        button.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app?.icon
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = name
        let itemMenu = AppIconMenu(appID: entry.id, isPinned: pinnedBlockIndex != nil)
        itemMenu.delegate = self
        button.menu = itemMenu
        button.onLeftMouseDown = { [weak self] btn, event in self?.handleAppMouseDown(btn, event: event) }
        button.setAccessibilityLabel(entry.running ? "\(name), 실행 중" : name)
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true

        let container = makeTileContainer(button: button, running: entry.running, position: position)
        button.tileView = container
        return container
    }

    // MARK: 아이콘 끌기·놓기·편집

    func currentIconWidth() -> CGFloat {
        iconWidths.allObjects.first(where: { ($0.firstItem as? NSView)?.window != nil })?.constant ?? config.appearance.iconSize
    }

    func tileAppID(for view: NSView) -> String? {
        (view as? NSStackView)?.arrangedSubviews.compactMap { $0 as? BarButton }.first?.appID
    }

    func hasHiddenAppsBlock() -> Bool {
        config.blocks.enumerated().contains { index, block in
            block.type == .apps && !shown.contains { $0.type == .apps && $0.blockIndex == index }
        }
    }

    func appsDropAreas(excluding excludedTile: NSView? = nil) -> [AppsBlockDropArea] {
        appsBlockRows.keys.sorted().compactMap { blockIndex in
            guard let entry = appsBlockRows[blockIndex], entry.glass.window != nil else { return nil }
            let glassRect = panel.convertToScreen(entry.glass.convert(entry.glass.bounds, to: nil))
            let start = entry.hasTitle ? 1 : 0
            let icons: [AppsBlockDropArea.IconSlot] = entry.row.arrangedSubviews.dropFirst(start).compactMap { view in
                guard view !== dropPlaceholder, view !== excludedTile, !view.isHidden,
                      let appID = tileAppID(for: view) else { return nil }
                let rect = panel.convertToScreen(view.convert(view.bounds, to: nil))
                return AppsBlockDropArea.IconSlot(appID: appID, midX: rect.midX, midY: rect.midY)
            }
            return AppsBlockDropArea(blockIndex: blockIndex, frame: glassRect, icons: icons)
        }
    }

    func showDropPlaceholder(blockIndex: Int, beforeAppID: String?) {
        if currentDropSlot?.blockIndex == blockIndex && currentDropSlot?.beforeAppID == beforeAppID { return }
        clearDropPlaceholder(animate: false)
        guard let entry = appsBlockRows[blockIndex] else { return }
        let iconW = currentIconWidth()
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spacer.widthAnchor.constraint(equalToConstant: iconW),
            spacer.heightAnchor.constraint(equalToConstant: iconW),
        ])
        let start = entry.hasTitle ? 1 : 0
        let insertAt = beforeAppID.flatMap { targetID in
            entry.row.arrangedSubviews.enumerated().first { offset, view in
                offset >= start && !view.isHidden && tileAppID(for: view) == targetID
            }?.offset
        } ?? entry.row.arrangedSubviews.count
        entry.row.insertArrangedSubview(spacer, at: insertAt)
        dropPlaceholder = spacer
        currentDropSlot = (blockIndex, beforeAppID)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.allowsImplicitAnimation = true
            self.layoutBar()
        }
    }

    func clearDropPlaceholder(animate: Bool) {
        guard let placeholder = dropPlaceholder else { return }
        placeholder.removeFromSuperview()
        dropPlaceholder = nil
        currentDropSlot = nil
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.allowsImplicitAnimation = true
                self.layoutBar()
            }
        }
    }

    func makeDragGhost(image: NSImage?, size: CGFloat) -> (panel: NSPanel, removeBadge: NSView) {
        let iconView = NSImageView(image: image ?? NSImage())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.widthAnchor.constraint(equalToConstant: size).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: size).isActive = true

        let badge = glassPlate(label("삭제", size: 11, weight: .semibold), radius: 8, x: 8, y: 2)
        badge.isHidden = true

        let content = stack([iconView, badge], .vertical, spacing: 4, align: .centerX)
        let ghost = NSPanel(contentRect: NSRect(x: 0, y: 0, width: max(size + 16, 64), height: size + 28),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        ghost.ignoresMouseEvents = true
        ghost.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        ghost.contentView = content
        return (ghost, badge)
    }

    func handleAppMouseDown(_ button: BarButton, event: NSEvent) {
        let startScreen = NSEvent.mouseLocation
        let canDrag = configError == nil && canPinApp(button.appID)
        let isRemovable = button.pinnedBlockIndex != nil && canRemovePinnedApp(button.appID)
        var started = false
        var ghost: (panel: NSPanel, removeBadge: NSView)?
        var finalDrop: DockDropResult = .cancel
        let iconW = currentIconWidth()

        panel.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let screenPos = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    self.isDragging = true
                    if self.hasHiddenAppsBlock() { self.refreshApps(forDragTransition: true) }
                    button.tileView?.isHidden = true
                    let g = self.makeDragGhost(image: button.image, size: iconW)
                    ghost = g
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                    g.panel.orderFrontRegardless()
                    self.layoutBar()
                }
                if let g = ghost {
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                }
                let drop = classifyDrop(point: screenPos, barFrame: self.panel.frame,
                                        appsBlocks: self.appsDropAreas(excluding: button.tileView),
                                        removable: isRemovable, position: self.config.appearance.position)
                finalDrop = drop
                switch drop {
                case .move(let blockIndex, let beforeAppID):
                    self.showDropPlaceholder(blockIndex: blockIndex, beforeAppID: beforeAppID)
                    ghost?.removeBadge.isHidden = true
                    ghost?.panel.alphaValue = 1
                case .remove:
                    self.clearDropPlaceholder(animate: true)
                    ghost?.removeBadge.isHidden = false
                    ghost?.panel.alphaValue = 0.65
                case .cancel:
                    self.clearDropPlaceholder(animate: true)
                    ghost?.removeBadge.isHidden = true
                    ghost?.panel.alphaValue = 0.9
                }
            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let local = button.convert(event.locationInWindow, from: nil)
                    if button.bounds.contains(local) { self.openApp(button) }
                    return
                }
                finalDrop = classifyDrop(point: screenPos, barFrame: self.panel.frame,
                                         appsBlocks: self.appsDropAreas(excluding: button.tileView),
                                         removable: isRemovable, position: self.config.appearance.position)
            default:
                break
            }
        }

        guard started else { return }
        ghost?.panel.orderOut(nil)
        clearDropPlaceholder(animate: false)
        button.tileView?.isHidden = false
        isDragging = false

        switch finalDrop {
        case .move(let targetBlock, let beforeAppID):
            editBlocks { movePinnedApp(button.appID, in: $0, toBlock: targetBlock, before: beforeAppID) }
        case .remove:
            editBlocks { removePinnedApp(button.appID, from: $0) }
        case .cancel:
            finishDragWithoutEdit()
        }
    }

    func finishDragWithoutEdit() {
        let needsRefresh = pendingAppsRefresh || shown.contains { $0.type == .apps && $0.apps.isEmpty }
        pendingAppsRefresh = false
        if needsRefresh { refreshApps() }
        layoutBar()
    }

    func externalDropTarget(at point: NSPoint) -> (blockIndex: Int, beforeAppID: String?)? {
        let areas = appsDropAreas()
        if case .move(let blockIndex, let beforeAppID) = classifyDrop(point: point, barFrame: panel.frame, appsBlocks: areas,
                                                                      removable: false, position: config.appearance.position) {
            return (blockIndex, beforeAppID)
        }
        if let first = areas.first {
            return (first.blockIndex, nil)
        }
        return nil
    }

    func handleExternalDrag(urls: [URL], at point: NSPoint) -> NSDragOperation {
        guard configError == nil, urls.contains(where: { Bundle(url: $0)?.bundleIdentifier != nil }) else { return [] }
        if !isExternalDragging {
            isExternalDragging = true
            if hasHiddenAppsBlock() { refreshApps(forDragTransition: true) }
        }
        if let target = externalDropTarget(at: point) {
            showDropPlaceholder(blockIndex: target.blockIndex, beforeAppID: target.beforeAppID)
        }
        return .copy
    }

    func handleExternalExit() {
        clearDropPlaceholder(animate: true)
        guard isExternalDragging else { return }
        isExternalDragging = false
        finishDragWithoutEdit()
    }

    func handleExternalDrop(urls: [URL], at point: NSPoint) -> Bool {
        let target = currentDropSlot ?? externalDropTarget(at: point)
        clearDropPlaceholder(animate: false)
        isExternalDragging = false
        guard configError == nil else { finishDragWithoutEdit(); return false }
        let ids = urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter(canPinApp)
        guard !ids.isEmpty else { finishDragWithoutEdit(); return false }
        editBlocks { blocks in
            var next = blocks
            for id in ids {
                next = pinApp(id, into: next, blockIndex: target?.blockIndex, before: target?.beforeAppID)
            }
            return next
        }
        return true
    }

    func editBlocks(_ transform: @escaping ([Block]) -> [Block]) {
        guard configError == nil else { return }
        do {
            let updated = try Config.update(at: configURL, fallback: config, .blocks(transform))
            config.blocks = updated.blocks
            lastError = nil
        } catch {
            reportError("설정 저장 실패", error)
            finishDragWithoutEdit()
            return
        }
        pendingAppsRefresh = false
        refreshApps()
        layoutBar()
    }

    @objc func pinContextApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        editBlocks { pinApp(id, into: $0) }
    }

    @objc func unpinContextApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        editBlocks { removePinnedApp(id, from: $0) }
    }

    /// 실행과 전환이 같은 길: 실행 중이면 앞으로 나오고 닫히거나 최소화된 창도 다시 열린다(다시 열기 이벤트).
    @objc func openApp(_ sender: BarButton) {
        guard let url = sender.url else {
            NSWorkspace.shared.runningApplications.first { "pid:\($0.processIdentifier)" == sender.appID }?.activate()
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { NSLog("앱을 열지 못함: %@", error.localizedDescription) }
        }
    }

    // MARK: 사용량

    @objc func refreshUsage() {
        let command = config.usageCommand
        guard shouldRunUsage(command: command, running: usageRunning, configBroken: configError != nil, shown: shown) else { return }
        usageRunning = true
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try parseUsage(runCommand(command)) }
            DispatchQueue.main.async {
                self.usageRunning = false
                guard command == self.config.usageCommand else { return }  // 그사이 명령이 바뀌었으면 버린다
                switch result {
                case .success(let usage):
                    (self.providers, self.usageBroken) = usage
                    self.updatedAt = Date()
                    self.usageError = nil
                case .failure(let error):
                    self.usageError = error.localizedDescription
                }
                self.showUsage()
            }
        }
    }

    var shownProviders: [Provider] {
        visibleProviders(providers, hidden: config.hiddenProviders)
    }

    func showUsage() {
        let visible = shownProviders
        let isVertical = config.appearance.position.isVertical
        let content: NSStackView
        if let message = usageMessage {
            if isVertical {
                let notice = NSTextField(wrappingLabelWithString: message)
                notice.font = .systemFont(ofSize: 10)
                notice.textColor = .secondaryLabelColor
                notice.alignment = .center
                let w = notice.widthAnchor.constraint(lessThanOrEqualToConstant: max(44, config.appearance.iconSize + 8))
                usageWrapConstraints.add(w)
                w.isActive = true
                content = stack([label("AI", size: 10, weight: .semibold), notice], .vertical, spacing: 2, align: .centerX)
            } else {
                content = stack([label("AI 사용량", size: 11, weight: .semibold), label(message, size: 11, color: .secondaryLabelColor)],
                                .vertical, spacing: 3, align: .leading)
            }
        } else if isVertical {
            content = stack(visible.map(verticalProviderView), .vertical, spacing: 10, align: .centerX)
            content.alphaValue = usageError == nil ? 1 : 0.4
        } else {
            content = stack(visible.map(providerView), .horizontal, spacing: 16, align: .top)
            content.alphaValue = usageError == nil ? 1 : 0.4
        }
        usageButton.subviews.forEach { $0.removeFromSuperview() }
        content.translatesAutoresizingMaskIntoConstraints = false
        usageButton.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: usageButton.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: usageButton.trailingAnchor),
            content.topAnchor.constraint(equalTo: usageButton.topAnchor),
            content.bottomAnchor.constraint(equalTo: usageButton.bottomAnchor),
        ])
        let summary = usageMessage ?? visible.map { provider in
            let values = provider.meters.map { "\($0.name) \(percentText($0.leftPct)) 남음" }
            return "\(provider.label) \(values.isEmpty ? "값 없음" : values.joined(separator: " "))"
        }.joined(separator: ", ")
        usageButton.setAccessibilityLabel("AI 사용량: \(summary)\(usageError == nil ? "" : " (이전 값)")")
        if popover.isShown { popover.contentViewController = popoverContent() }
        layoutBar()
    }

    /// 공급자 대신 보일 안내. nil 이면 공급자를 그린다.
    var usageMessage: String? {
        usageNotice(configBroken: configError != nil, commandEmpty: config.usageCommand.isEmpty,
                    totalProviders: providers.count, visibleProviders: shownProviders.count,
                    updated: updatedAt != nil, failed: usageError != nil)
    }

    func makeProviderIconView(_ provider: Provider) -> NSImageView {
        let icon = NSImageView(image: providerIcon(provider))
        icon.imageScaling = .scaleProportionallyUpOrDown
        let size = max(16, (config.appearance.iconSize * 28 / 44).rounded())
        let w = icon.widthAnchor.constraint(equalToConstant: size)
        providerIconWidths.add(w)
        w.isActive = true
        icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true
        return icon
    }

    func verticalProviderView(_ provider: Provider) -> NSView {
        let icon = makeProviderIconView(provider)
        let pct = provider.meters.first?.leftPct
        let text = label(percentText(pct), size: 10, weight: .medium)
        text.alignment = .center
        let item = stack([icon, text], .vertical, spacing: 2, align: .centerX)
        let detail = provider.meters.map { "\($0.name) \(percentText($0.leftPct))" }.joined(separator: " · ")
        item.toolTip = detail.isEmpty ? provider.label : "\(provider.label): \(detail)"
        return item
    }

    func providerView(_ provider: Provider) -> NSView {
        let meters: [(name: String, leftPct: Double?)] = provider.meters.isEmpty ? [("", nil)] : provider.meters.map { ($0.name, $0.leftPct) }
        let views = meters.map { meter in
            let text = label("\(meter.name) \(percentText(meter.leftPct))".trimmingCharacters(in: .whitespaces), size: 11)
            let gauge = Gauge(meter.leftPct)
            let column = stack([text, gauge], .vertical, spacing: 3, align: .leading)
            column.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
            gauge.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            return column
        }
        let name = label(provider.label, size: 11, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true
        let icon = makeProviderIconView(provider)
        let values = stack([name, stack(views, .horizontal, spacing: 8, align: .top)], .vertical, spacing: 3, align: .leading)
        return stack([icon, values], .horizontal, spacing: 6, align: .centerY)
    }

    func providerIcon(_ provider: Provider) -> NSImage {
        let colors: [NSColor] = [.systemIndigo, .systemBrown, .systemPurple, .systemBlue]
        let source = iconSource(for: provider, icons: config.icons, badgeColors: colors.count,
                                readable: { NSImage(contentsOfFile: $0) != nil },
                                installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        switch source {
        case .file(let path):
            return NSImage(contentsOfFile: path) ?? NSImage()
        case .app(let id):
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
        case .badge(let letter, let index):
            let color = colors[index]
            return NSImage(size: NSSize(width: 28, height: 28), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                let text = NSAttributedString(string: letter, attributes: [
                    .font: NSFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: NSColor.white,
                ])
                let size = text.size()
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
                return true
            }
        }
    }

    // MARK: 팝오버

    @objc func togglePopover() {
        if popover.isShown { return popover.performClose(nil) }
        popover.contentViewController = popoverContent()
        let edge = NSRectEdge(rectEdge: inwardRectEdge(for: config.appearance.position, isFlipped: usageButton.isFlipped))
        popover.show(relativeTo: usageButton.bounds, of: usageButton, preferredEdge: edge)
        removeClickMonitor()
        guard popover.isShown else { return }  // 안 떴으면 닫힘 알림도 없어 감시를 뗄 곳이 없다
        // 앱이 비활성이라 바깥 클릭을 transient 만으로는 못 받는다. 마우스 감시는 권한이 필요 없다.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    func removeClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    func popoverContent() -> NSViewController {
        var rows: [NSView] = []
        if let configError {
            rows.append(label("설정 파일을 읽지 못했습니다", weight: .semibold))
            rows.append(note(configError))
        } else if config.usageCommand.isEmpty {
            rows.append(label("AI 사용량 명령이 없습니다", weight: .semibold))
            rows.append(note("설정 파일의 usageCommand 에 JSON 을 출력하는 명령을 절대경로로 적고, 막대를 오른쪽 클릭해 ‘설정 다시 읽기’를 고르세요."))
        } else {
            let visible = shownProviders
            if !visible.isEmpty {
                rows.append(usageTable(visible))
            } else if !providers.isEmpty {
                rows.append(label("표시할 에이전트 없음", color: .secondaryLabelColor))
            }
            rows.append(label("마지막 갱신 \(timeText(updatedAt))", size: 11, color: .secondaryLabelColor))
            if let usageError {
                rows.append(note("갱신 실패: \(usageError)"))
            } else if usageBroken > 0 {
                rows.append(note("읽지 못한 항목 \(usageBroken)개"))
            }
        }
        if let lastError {
            rows.append(note(lastError))
        }
        if configError != nil || config.usageCommand.isEmpty {
            rows.append(NSButton(title: "설정 파일 열기", target: self, action: #selector(openConfig)))
        }
        let content = stack(rows, .vertical, spacing: 10, align: .leading)
        let controller = NSViewController()
        let view = inset(content, x: 16, y: 14)
        view.menu = usageMenu
        controller.view = view
        controller.preferredContentSize = NSSize(width: content.fittingSize.width + 32, height: content.fittingSize.height + 28)
        return controller
    }

    func usageTable(_ visible: [Provider]) -> NSView {
        let head = ["", "세션 초기화", "주간 초기화", "오늘 토큰", "30일 토큰"].map { label($0, size: 11, color: .secondaryLabelColor) }
        let grid = NSGridView(views: [head] + visible.map { provider in
            [label(provider.label, weight: .semibold), label(resetText(provider.session)), label(resetText(provider.weekly)),
             label(tokenText(provider.tokens?.today)), label(tokenText(provider.tokens?.last30d))]
        })
        grid.columnSpacing = 18
        grid.rowSpacing = 8
        for column in 3...4 { grid.column(at: column).xPlacement = .trailing }
        return grid
    }

    func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.isSelectable = false
        field.preferredMaxLayoutWidth = 300
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return field
    }

    // MARK: 메뉴

    func reportError(_ title: String, _ error: Error, alert: Bool = true) {
        let detail = error.localizedDescription
        NSLog("%@: %@", title, detail)
        lastError = "\(title): \(detail)"
        if popover.isShown { popover.contentViewController = popoverContent() }
        guard alert else { return }
        let box = NSAlert()
        box.alertStyle = .warning
        box.messageText = title
        box.informativeText = detail
        box.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        box.runModal()
    }

    func applySyncAction(_ action: DockSyncAction, alertOnFailure: Bool) {
        switch action {
        case .none:
            break
        case .hide:
            do {
                try dockController.hide()
                lastError = nil
            } catch {
                if case .failed(let restoreError) = dockController.restoreIfNeeded() {
                    reportError("원래 Dock 복구 실패", restoreError, alert: false)
                }
                reportError("원래 Dock 숨기기 실패", error, alert: alertOnFailure)
            }
        case .restore:
            if case .failed(let error) = dockController.restoreIfNeeded() {
                reportError("원래 Dock 복구 실패", error, alert: alertOnFailure)
            }
        }
    }

    @objc func toggleProvider(_ sender: NSMenuItem) {
        guard configError == nil, let id = sender.representedObject as? String else { return }
        let shouldHide = !config.hiddenProviders.contains(id)
        do {
            let updated = try Config.update(at: configURL, fallback: config, .hiddenProviders {
                settingHiddenProvider(id, hidden: shouldHide, in: $0)
            })
            config.hiddenProviders = updated.hiddenProviders
            lastError = nil
        } catch {
            reportError("설정 저장 실패", error)
            return
        }
        showUsage()
    }

    @objc func toggleReplaceSystemDock() {
        guard configError == nil else { return }
        let enable = !config.replaceSystemDock
        if enable {
            do {
                try dockController.hide()
            } catch {
                if case .failed(let restoreError) = dockController.restoreIfNeeded() {
                    reportError("원래 Dock 복구 실패", restoreError, alert: false)
                }
                reportError("원래 Dock 숨기기 실패", error)
                return
            }
            do {
                let updated = try Config.update(at: configURL, fallback: config, .replaceSystemDock(true))
                config.replaceSystemDock = updated.replaceSystemDock
                lastError = nil
            } catch {
                if case .failed(let restoreError) = dockController.restoreIfNeeded() {
                    reportError("원래 Dock 복구 실패", restoreError, alert: false)
                }
                reportError("설정 저장 실패", error)
                return
            }
        } else {
            let restoreOutcome = dockController.restoreIfNeeded()
            do {
                let updated = try Config.update(at: configURL, fallback: config, .replaceSystemDock(false))
                config.replaceSystemDock = updated.replaceSystemDock
                if case .failed = restoreOutcome {} else { lastError = nil }
            } catch {
                config.replaceSystemDock = false
                reportError("설정 저장 실패", error)
            }
            if case .failed(let error) = restoreOutcome {
                reportError("원래 Dock 복구 실패", error)
            }
        }
        layoutBar()
    }

    func commitAppearance(_ transform: @escaping (Appearance) -> Appearance, fallback: Config) {
        guard configError == nil else { return }
        do {
            let updated = try Config.update(at: configURL, fallback: fallback, .appearance(transform))
            let positionChanged = updated.appearance.position != renderedPosition
            config.appearance = updated.appearance
            lastError = nil
            if positionChanged {
                if popover.isShown { popover.performClose(nil) }
                refreshApps()
                showUsage()
            } else {
                applyOpacity()
                layoutBar()
            }
        } catch {
            let positionReverted = fallback.appearance.position != renderedPosition
            config.appearance = fallback.appearance
            if positionReverted {
                refreshApps()
                showUsage()
            } else {
                applyOpacity()
                layoutBar()
            }
            reportError("설정 저장 실패", error)
        }
    }

    @objc func changePosition(_ sender: NSMenuItem) {
        guard configError == nil,
              let raw = sender.representedObject as? String,
              let nextPos = DockPosition(rawValue: raw),
              nextPos != config.appearance.position else { return }
        let snapshot = config
        commitAppearance({ var a = $0; a.position = nextPos; return a }, fallback: snapshot)
    }

    @objc func sizeSliderMoved(_ sender: MenuSlider) {
        sender.onDrag?(sender.doubleValue)
    }

    @objc func opacitySliderMoved(_ sender: MenuSlider) {
        sender.onDrag?(sender.doubleValue)
    }

    func makeSliderMenuItem(title: String, value: Double, min: Double, max: Double,
                            format: @escaping (Double) -> String,
                            action: Selector,
                            onLiveChange: @escaping (Double) -> Void,
                            onCommitValue: @escaping (Double) -> Void) -> NSMenuItem {
        let item = NSMenuItem()
        let enabled = configError == nil
        let titleField = label(title, size: 13, color: enabled ? .labelColor : .tertiaryLabelColor)
        titleField.font = .systemFont(ofSize: 13)
        titleField.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let valueField = label(format(value), size: 12, color: enabled ? .secondaryLabelColor : .tertiaryLabelColor)
        valueField.alignment = .right
        valueField.widthAnchor.constraint(equalToConstant: 38).isActive = true

        let slider = MenuSlider(value: value, minValue: min, maxValue: max, target: self, action: action)
        slider.isContinuous = true
        slider.isEnabled = enabled
        slider.controlSize = .small
        slider.setAccessibilityLabel(title)
        slider.widthAnchor.constraint(equalToConstant: 118).isActive = true
        slider.onDrag = { next in
            valueField.stringValue = format(next)
            onLiveChange(next)
        }
        slider.onCommit = { final in
            valueField.stringValue = format(final)
            onCommitValue(final)
        }

        let row = stack([titleField, slider, valueField], .horizontal, spacing: 8, align: .centerY)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 244, height: 28))
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        item.view = container
        return item
    }

    func applyConfigLoad(isStartup: Bool) {
        let result = Result { try Config.load(from: configURL) }
        let outcome = evaluateConfigLoad(result, configURL: configURL,
                                         previous: config, previousError: configError,
                                         hasRestoreFile: dockController.hasRestoreFile,
                                         isStartup: isStartup)
        if case .success(let loaded) = result {
            if loaded.usageCommand != config.usageCommand {
                (providers, usageBroken, updatedAt, usageError) = ([], 0, nil, nil)
            }
            if loaded.appearance.position != config.appearance.position, popover.isShown {
                popover.performClose(nil)
            }
            (config, configError, lastError) = (loaded, nil, nil)
            applySyncAction(outcome.syncAction, alertOnFailure: !isStartup)
            refreshApps()
            showUsage()
            applyOpacity()
            layoutBar()
            refreshUsage()
        } else {
            configError = outcome.configError
            applySyncAction(outcome.syncAction, alertOnFailure: !isStartup)
            if isStartup || configError != nil {
                refreshApps()
                showUsage()
            }
            if case .failure(let error) = result, outcome.alertMessage != nil {
                reportError("설정 다시 읽기 실패", error)
            }
        }
    }

    @objc func reloadConfig() {
        applyConfigLoad(isStartup: false)
    }

    @objc func openConfig() { NSWorkspace.shared.open(configURL) }
    @objc func quit() { NSApp.terminate(nil) }
}

@MainActor extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ targetMenu: NSMenu) {
        targetMenu.removeAllItems()
        if let appItemMenu = targetMenu as? AppIconMenu {
            if !appItemMenu.isPinned && canPinApp(appItemMenu.appID) {
                let item = NSMenuItem(title: "Dock 에 추가", action: #selector(pinContextApp), keyEquivalent: "")
                item.target = self
                item.representedObject = appItemMenu.appID
                item.isEnabled = configError == nil
                targetMenu.addItem(item)
                targetMenu.addItem(.separator())
            } else if appItemMenu.isPinned && canRemovePinnedApp(appItemMenu.appID) {
                let item = NSMenuItem(title: "Dock 에서 삭제", action: #selector(unpinContextApp), keyEquivalent: "")
                item.target = self
                item.representedObject = appItemMenu.appID
                item.isEnabled = configError == nil
                targetMenu.addItem(item)
                targetMenu.addItem(.separator())
            }
        }
        if targetMenu === usageMenu && !providers.isEmpty {
            let hidden = Set(config.hiddenProviders)
            for provider in providers {
                let item = NSMenuItem(title: provider.label, action: #selector(toggleProvider), keyEquivalent: "")
                item.target = self
                item.representedObject = provider.provider
                item.state = hidden.contains(provider.provider) ? .off : .on
                item.isEnabled = configError == nil
                targetMenu.addItem(item)
            }
            targetMenu.addItem(.separator())
        }
        if !(targetMenu is AppIconMenu) {
            let snapshot = config
            let sizeItem = makeSliderMenuItem(
                title: "크기",
                value: Double(config.appearance.iconSize),
                min: Double(Appearance.minIconSize),
                max: Double(Appearance.maxIconSize),
                format: { "\(Int($0.rounded()))" },
                action: #selector(sizeSliderMoved(_:)),
                onLiveChange: { [weak self] val in
                    guard let self else { return }
                    self.config.appearance.iconSize = Appearance.clampIconSize(CGFloat(val.rounded()))
                    self.layoutBar()
                },
                onCommitValue: { [weak self] val in
                    guard let self else { return }
                    let finalSize = Appearance.clampIconSize(CGFloat(val.rounded()))
                    self.config.appearance.iconSize = finalSize
                    self.layoutBar()
                    self.commitAppearance({ var a = $0; a.iconSize = finalSize; return a }, fallback: snapshot)
                }
            )
            targetMenu.addItem(sizeItem)

            let opacityItem = makeSliderMenuItem(
                title: "투명도",
                value: config.appearance.opacity,
                min: Appearance.minOpacity,
                max: Appearance.maxOpacity,
                format: { "\(Int(($0 * 100).rounded()))%" },
                action: #selector(opacitySliderMoved(_:)),
                onLiveChange: { [weak self] val in
                    guard let self else { return }
                    self.config.appearance.opacity = Appearance.clampOpacity(val)
                    self.applyOpacity()
                },
                onCommitValue: { [weak self] val in
                    guard let self else { return }
                    let finalOpacity = Appearance.clampOpacity((val * 100).rounded() / 100)
                    self.config.appearance.opacity = finalOpacity
                    self.applyOpacity()
                    self.commitAppearance({ var a = $0; a.opacity = finalOpacity; return a }, fallback: snapshot)
                }
            )
            targetMenu.addItem(opacityItem)

            let positionItem = NSMenuItem(title: "위치", action: nil, keyEquivalent: "")
            let posMenu = NSMenu(title: "위치")
            posMenu.autoenablesItems = false
            for (title, pos) in [("아래쪽", DockPosition.bottom), ("위쪽", .top), ("왼쪽", .left), ("오른쪽", .right)] {
                let sub = NSMenuItem(title: title, action: #selector(changePosition(_:)), keyEquivalent: "")
                sub.target = self
                sub.representedObject = pos.rawValue
                sub.state = config.appearance.position == pos ? .on : .off
                sub.isEnabled = configError == nil
                posMenu.addItem(sub)
            }
            positionItem.submenu = posMenu
            positionItem.isEnabled = configError == nil
            targetMenu.addItem(positionItem)
            targetMenu.addItem(.separator())
        }
        let replaceItem = NSMenuItem(title: "원래 Dock 숨기기", action: #selector(toggleReplaceSystemDock), keyEquivalent: "")
        replaceItem.target = self
        replaceItem.state = config.replaceSystemDock ? .on : .off
        replaceItem.isEnabled = configError == nil
        targetMenu.addItem(replaceItem)
        targetMenu.addItem(.separator())
        for (title, action) in [("사용량 지금 갱신", #selector(refreshUsage)), ("설정 파일 열기", #selector(openConfig)),
                                ("설정 다시 읽기", #selector(reloadConfig)), ("DockLab 종료", #selector(quit))] {
            targetMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }
}

@MainActor extension AppDelegate: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) { removeClickMonitor() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
