import AppKit

/// 비활성 패널에서도 첫 클릭을 바로 받는 버튼. 안에 넣은 글자·게이지가 클릭을 가로채지 않는다.
final class BarButton: NSButton {
    var appID = ""
    var url: URL?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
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

/// macOS 26 공개 API 기반 Liquid Glass 판.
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
        let plan = dockHidePlan(current: readDefaults(), hasRestoreFile: hasRestoreFile)
        if let snapshot = plan.snapshotToSave {
            try saveDockRestore(snapshot, to: restoreURL)
        }
        for argv in plan.commands {
            _ = try runCommand(argv, timeout: 10)
        }
    }

    @discardableResult
    func restoreIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard hasRestoreFile else { return false }
        do {
            let saved = try loadDockRestore(from: restoreURL)
            for argv in dockRestoreCommands(for: saved) {
                if argv.count == 4, argv[1] == "delete" {
                    let domain = "com.apple.dock" as CFString
                    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                    if CFPreferencesCopyValue(argv[3] as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil {
                        continue
                    }
                }
                _ = try runCommand(argv, timeout: 10)
            }
            try FileManager.default.removeItem(at: restoreURL)
            return true
        } catch {
            NSLog("원래 Dock 복구 실패: %@", error.localizedDescription)
            return false
        }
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

    var providers: [Provider] = []
    var updatedAt: Date?
    var usageError: String?
    var usageBroken = 0  // 마지막 성공 출력에서 읽지 못한 항목 수
    var usageRunning = false

    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let usageButton = BarButton(title: "", target: nil, action: nil)
    let glassContainer = NSGlassEffectContainerView()
    let bar = stack([], .horizontal, spacing: 10, align: .centerY)
    let menu = NSMenu()
    let usageMenu = NSMenu()
    var shown: [ShownBlock] = []
    let iconWidths = NSHashTable<NSLayoutConstraint>.weakObjects()  // 블록을 버리면 같이 사라진다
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
        reloadConfig()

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
        usageButton.menu = usageMenu  // 손쉬운 사용의 '메뉴 보기'는 버튼 자신의 메뉴만 연다

        glassContainer.spacing = 0  // 블록 사이는 띄운 채 유리 렌더링만 한 묶음으로 처리한다
        glassContainer.contentView = bar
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

    @objc func layoutBar() {
        guard let screen = NSScreen.screens.first else { return }
        let icons = iconWidths.allObjects.filter { ($0.firstItem as? NSView)?.window != nil }
        icons.forEach { $0.constant = 44 }
        let availableWidth = config.replaceSystemDock ? screen.frame.width : screen.visibleFrame.width
        let overflow = bar.fittingSize.width - (availableWidth - 32)
        icons.forEach { $0.constant = iconSize(count: icons.count, overflow: overflow) }
        let size = bar.fittingSize
        let origin = barOrigin(size: size, screen: screen.frame, visible: screen.visibleFrame,
                               dock: readSystemDock(), replaceSystemDock: config.replaceSystemDock)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// 원래 Dock 의 위치·크기를 읽기만 한다.
    func readSystemDock() -> SystemDock {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) }
        func number(_ key: String) -> CGFloat { CGFloat((value(key) as? NSNumber)?.doubleValue ?? 64) }
        let magnified = value("magnification") as? Bool ?? false
        return SystemDock(atBottom: (value("orientation") as? String ?? "bottom") == "bottom",
                          autohide: value("autohide") as? Bool ?? false,
                          tileSize: max(number("tilesize"), magnified ? number("largesize") : 0))
    }

    // MARK: 앱

    @objc func appsChanged() {
        // 종료 알림 시점에는 목록이 아직 안 바뀌었을 수 있어 다음 차례에 읽는다.
        DispatchQueue.main.async { self.refreshApps() }
    }

    func refreshApps() {
        var running: [String: NSRunningApplication] = [:]
        var order: [String] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            if running.updateValue(app, forKey: id) == nil { order.append(id) }
        }
        let blocks = blocksToShow(config.blocks, running: order, installed: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }, needsUsage: configError != nil)
        guard blocks != shown else { return }

        // 바뀐 블록만 새로 만든다. 그대로인 블록(열린 팝오버의 기준점 포함)은 건드리지 않는다.
        var old = Array(zip(shown, bar.arrangedSubviews))
        let views = blocks.map { block in
            if let index = old.firstIndex(where: { $0.0 == block }) { return old.remove(at: index).1 }
            return blockView(block, running: running)
        }
        old.forEach { $0.1.removeFromSuperview() }
        for (index, view) in views.enumerated() where index >= bar.arrangedSubviews.count || bar.arrangedSubviews[index] !== view {
            bar.insertArrangedSubview(view, at: index)
        }
        shown = blocks
        layoutBar()
    }

    /// 블록은 모두 같은 높이·같은 모양의 판이다.
    func blockView(_ block: ShownBlock, running: [String: NSRunningApplication]) -> NSView {
        var views: [NSView] = switch block.type {
        case .usage: [usageButton]
        case .trash: [trashTile()]
        case .apps, .running: block.apps.map { tile($0, app: running[$0.id]) }
        }
        if let title = block.title {
            let field = label(title, size: 11, weight: .semibold, color: .secondaryLabelColor)
            field.lineBreakMode = .byTruncatingTail
            field.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true
            views.insert(field, at: 0)
        }
        let row = stack(views, .horizontal, spacing: 6, align: .centerY)
        let glass = glassPlate(row, radius: 20, x: 12, y: 0)
        glass.heightAnchor.constraint(equalToConstant: 64).isActive = true
        if block.type == .usage { glass.menu = usageMenu }
        return glass
    }

    func trashTile() -> NSView {
        let button = BarButton(title: "", target: self, action: #selector(openTrash))
        button.isBordered = false
        button.image = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns")
            ?? NSImage(systemSymbolName: "trash", accessibilityDescription: "휴지통")
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = "휴지통"
        button.menu = menu
        button.setAccessibilityLabel("휴지통")
        let width = button.widthAnchor.constraint(equalToConstant: 44)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true

        let spacer = NSBox()
        spacer.boxType = .custom
        spacer.setAccessibilityElement(false)
        spacer.borderWidth = 0
        spacer.fillColor = .clear
        spacer.widthAnchor.constraint(equalToConstant: 12).isActive = true
        spacer.heightAnchor.constraint(equalToConstant: 3).isActive = true
        return stack([button, spacer], .vertical, spacing: 3, align: .centerX)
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

    func tile(_ entry: AppEntry, app: NSRunningApplication?) -> NSView {
        let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.id)
        let name = app?.localizedName ?? url.map { FileManager.default.displayName(atPath: $0.path) } ?? entry.id
        let button = BarButton(title: "", target: self, action: #selector(openApp))
        button.appID = entry.id
        button.url = url
        button.isBordered = false
        button.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app?.icon
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = name
        button.menu = menu
        button.setAccessibilityLabel(entry.running ? "\(name), 실행 중" : name)
        let width = button.widthAnchor.constraint(equalToConstant: 44)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true

        let mark = NSBox()
        mark.boxType = .custom
        mark.setAccessibilityElement(false)
        mark.borderWidth = 0
        mark.cornerRadius = 1.5
        mark.fillColor = entry.running ? .secondaryLabelColor : .clear
        mark.widthAnchor.constraint(equalToConstant: 12).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 3).isActive = true
        return stack([button, mark], .vertical, spacing: 3, align: .centerX)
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
        let content: NSStackView
        if let message = usageMessage {
            content = stack([label("AI 사용량", size: 11, weight: .semibold), label(message, size: 11, color: .secondaryLabelColor)],
                            .vertical, spacing: 3, align: .leading)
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
        let icon = NSImageView(image: providerIcon(provider))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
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
        popover.show(relativeTo: usageButton.bounds, of: usageButton, preferredEdge: .maxY)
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

    func syncSystemDock() {
        guard configError == nil else { return }
        switch dockSyncAction(replaceSystemDock: config.replaceSystemDock, hasRestoreFile: dockController.hasRestoreFile) {
        case .none:
            break
        case .hide:
            do {
                try dockController.hide()
            } catch {
                NSLog("원래 Dock 숨기기 실패: %@", error.localizedDescription)
            }
        case .restore:
            dockController.restoreIfNeeded()
        }
    }

    @objc func toggleProvider(_ sender: NSMenuItem) {
        guard configError == nil, let id = sender.representedObject as? String else { return }
        var updated = config
        updated.hiddenProviders = togglingHiddenProvider(id, in: config.hiddenProviders)
        do {
            try updated.save(to: configURL)
            config = updated
        } catch {
            NSLog("설정 저장 실패: %@", error.localizedDescription)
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
                NSLog("원래 Dock 숨기기 실패: %@", error.localizedDescription)
                return
            }
            var updated = config
            updated.replaceSystemDock = true
            do {
                try updated.save(to: configURL)
                config = updated
            } catch {
                NSLog("설정 저장 실패: %@", error.localizedDescription)
                dockController.restoreIfNeeded()
                return
            }
        } else {
            dockController.restoreIfNeeded()
            var updated = config
            updated.replaceSystemDock = false
            do {
                try updated.save(to: configURL)
                config = updated
            } catch {
                NSLog("설정 저장 실패: %@", error.localizedDescription)
            }
        }
        layoutBar()
    }

    @objc func reloadConfig() {
        do {
            let loaded = try Config.load(from: configURL)
            if loaded.usageCommand != config.usageCommand { (providers, usageBroken, updatedAt, usageError) = ([], 0, nil, nil) }
            (config, configError) = (loaded, nil)
        } catch {
            configError = "\(configURL.path)\n\(error)"
        }
        syncSystemDock()
        refreshApps()
        showUsage()
        refreshUsage()
    }

    @objc func openConfig() { NSWorkspace.shared.open(configURL) }
    @objc func quit() { NSApp.terminate(nil) }
}

@MainActor extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ targetMenu: NSMenu) {
        targetMenu.removeAllItems()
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
