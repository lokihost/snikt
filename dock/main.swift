import AppKit
import ApplicationServices
import EventKit
import IOKit.ps
import QuartzCore
import ServiceManagement

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

struct AXWindowSnapshot: Equatable, Sendable {
    let pid: pid_t
    let appID: String
    let appName: String
    let title: String
    let isMinimized: Bool
    let windowIndex: Int
}

struct AXPollSnapshot: Equatable, Sendable {
    let windowsByPID: [pid_t: [AXWindowSnapshot]]
    let minimized: [AXWindowSnapshot]
    let badgesByBundleID: [String: String]
    let badgesByTitle: [String: String]
}

@MainActor
final class AXWindowHandle: NSObject {
    let snapshot: AXWindowSnapshot
    init(snapshot: AXWindowSnapshot) {
        self.snapshot = snapshot
    }
}

private func queryAXStandardWindows(pid: pid_t, appID: String, appName: String, timeout: Float = 0.25) -> [AXWindowSnapshot] {
    let appEl = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appEl, timeout)
    var rawWindows: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &rawWindows) == .success,
          let list = rawWindows as? [AXUIElement] else { return [] }
    var result: [AXWindowSnapshot] = []
    for (idx, win) in list.enumerated() {
        AXUIElementSetMessagingTimeout(win, timeout)
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole != kAXStandardWindowSubrole as String {
            continue
        }
        var titleRef: CFTypeRef?
        let title = (AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success
                     ? (titleRef as? String) : nil) ?? ""
        var minRef: CFTypeRef?
        let minimized = (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success
                         ? ((minRef as? NSNumber)?.boolValue ?? false) : false)
        result.append(AXWindowSnapshot(pid: pid, appID: appID, appName: appName, title: title, isMinimized: minimized, windowIndex: idx))
    }
    return result
}

/// 시스템 Dock 프로세스의 AXList 항목에서 `AXStatusLabel`(배지 숫자/문자)을 읽는다(손쉬운 사용 권한이 있을 때만).
private func querySystemDockBadges(dockPID: pid_t, timeout: Float = 0.25) -> (byBundleID: [String: String], byTitle: [String: String]) {
    let dockEl = AXUIElementCreateApplication(dockPID)
    AXUIElementSetMessagingTimeout(dockEl, timeout)
    var childrenRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(dockEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
          let children = childrenRef as? [AXUIElement] else { return ([:], [:]) }
    var byBundleID: [String: String] = [:]
    var byTitle: [String: String] = [:]
    for child in children {
        AXUIElementSetMessagingTimeout(child, timeout)
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
              (roleRef as? String) == (kAXListRole as String) else { continue }
        var itemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &itemsRef) == .success,
              let items = itemsRef as? [AXUIElement] else { continue }
        for item in items {
            AXUIElementSetMessagingTimeout(item, timeout)
            var statusRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusRef) == .success,
                  let badge = (statusRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !badge.isEmpty else { continue }
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String, !title.isEmpty {
                byTitle[title] = badge
            }
            var urlRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success,
               let url = urlRef as? URL,
               let bundleID = Bundle(url: url)?.bundleIdentifier {
                byBundleID[bundleID] = badge
            }
        }
    }
    return (byBundleID, byTitle)
}

private func fetchAXPollSnapshot(apps: [(pid: pid_t, appID: String, appName: String)], dockPID: pid_t?) -> AXPollSnapshot {
    var byPID: [pid_t: [AXWindowSnapshot]] = [:]
    var minimized: [AXWindowSnapshot] = []
    for app in apps {
        let wins = queryAXStandardWindows(pid: app.pid, appID: app.appID, appName: app.appName)
        if !wins.isEmpty {
            byPID[app.pid] = wins
            minimized.append(contentsOf: wins.filter(\.isMinimized))
        }
    }
    let badges = dockPID.map { querySystemDockBadges(dockPID: $0) } ?? ([:], [:])
    return AXPollSnapshot(windowsByPID: byPID, minimized: minimized, badgesByBundleID: badges.0, badgesByTitle: badges.1)
}

private func raiseAXWindowOffMain(snapshot: AXWindowSnapshot, timeout: Float = 0.3) {
    let appEl = AXUIElementCreateApplication(snapshot.pid)
    AXUIElementSetMessagingTimeout(appEl, timeout)
    var rawWindows: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &rawWindows) == .success,
          let list = rawWindows as? [AXUIElement], !list.isEmpty else { return }
    let titles: [String] = list.map { win in
        AXUIElementSetMessagingTimeout(win, timeout)
        var titleRef: CFTypeRef?
        return (AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success
                ? (titleRef as? String) : nil) ?? ""
    }
    guard let resolvedIdx = resolveAXWindowIndex(savedIndex: snapshot.windowIndex,
                                                 savedTitle: snapshot.title,
                                                 currentTitles: titles) else { return }
    let win = list[resolvedIdx]
    AXUIElementSetMessagingTimeout(win, timeout)
    if snapshot.isMinimized {
        AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
}

private func unminimizeAllAXWindowsOffMain(pid: pid_t, timeout: Float = 0.3) {
    let appEl = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appEl, timeout)
    var rawWindows: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &rawWindows) == .success,
          let list = rawWindows as? [AXUIElement] else { return }
    for win in list {
        AXUIElementSetMessagingTimeout(win, timeout)
        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
           (minRef as? NSNumber)?.boolValue == true {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }
}

private func runOsascriptOffMain(source: String, timeout: TimeInterval = 3.0) -> (output: String?, errorText: String?) {
    let tempDir = FileManager.default.temporaryDirectory
    let outURL = tempDir.appendingPathComponent("snikt-osa-out-\(UUID().uuidString)")
    let errURL = tempDir.appendingPathComponent("snikt-osa-err-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
          FileManager.default.createFile(atPath: errURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        try? FileManager.default.removeItem(at: outURL)
        try? FileManager.default.removeItem(at: errURL)
        return (nil, nil)
    }
    let outRes = Result { try FileHandle(forUpdating: outURL) }
    let errRes = Result { try FileHandle(forUpdating: errURL) }
    try? FileManager.default.removeItem(at: outURL)
    try? FileManager.default.removeItem(at: errURL)
    guard let outHandle = try? outRes.get(), let errHandle = try? errRes.get() else {
        return (nil, nil)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-e", source]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = outHandle
    proc.standardError = errHandle
    let done = DispatchSemaphore(value: 0)
    proc.terminationHandler = { _ in done.signal() }
    do {
        try proc.run()
    } catch {
        return (nil, nil)
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
        proc.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut {
            kill(proc.processIdentifier, SIGKILL)
        }
        return (nil, "timeout")
    }
    try? outHandle.seek(toOffset: 0)
    try? errHandle.seek(toOffset: 0)
    let outStr = (try? outHandle.readToEnd()).flatMap { String(data: $0, encoding: .utf8) }
    let errStr = (try? errHandle.readToEnd()).flatMap { String(data: $0, encoding: .utf8) }
    if proc.terminationReason == .exit && proc.terminationStatus == 0 {
        return (outStr, nil)
    }
    return (outStr, errStr ?? "exit:\(proc.terminationStatus)")
}

private func readIOPowerSourceDescriptions() -> [[String: Any]] {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
        return []
    }
    return list.compactMap { ps in
        IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any]
    }
}

struct FolderLocation: Equatable {
    let blockIndex: Int
    let itemIndex: Int
    let firstAppID: String?

    var pinnedTarget: PinnedTarget {
        .folder(index: itemIndex, firstAppID: firstAppID)
    }
}

/// 다운로드 폴더 타일 하단에 띄우는 가는 진행 막대(확정 비율 / 미확정 슬라이드).
final class DownloadProgressBarView: NSView {
    private let fillLayer = CALayer()
    private var state: DownloadIndicatorState = .idle
    private var reduceMotion = false
    private var lastLayoutState: DownloadIndicatorState = .idle
    private var lastLayoutBounds: CGRect = .zero
    private var lastLayoutReduceMotion = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        fillLayer.cornerRadius = 2
        fillLayer.backgroundColor = NSColor.controlAccentColor.cgColor
        layer?.addSublayer(fillLayer)
    }

    required init?(coder: NSCoder) { nil }

    func update(state: DownloadIndicatorState, reduceMotion: Bool) {
        if self.state == state && self.reduceMotion == reduceMotion { return }
        self.state = state
        self.reduceMotion = reduceMotion
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if shouldKeepIndeterminateSlideAnimation(
            previousState: lastLayoutState,
            nextState: state,
            previousBounds: lastLayoutBounds,
            nextBounds: bounds,
            previousReduceMotion: lastLayoutReduceMotion,
            nextReduceMotion: reduceMotion,
            hasActiveAnimation: fillLayer.animation(forKey: "indeterminateSlide") != nil
        ) {
            return
        }
        lastLayoutState = state
        lastLayoutBounds = bounds
        lastLayoutReduceMotion = reduceMotion

        let w = bounds.width
        let h = bounds.height
        fillLayer.removeAnimation(forKey: "indeterminateSlide")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.backgroundColor = NSColor.controlAccentColor.cgColor
        switch state {
        case .idle:
            fillLayer.frame = .zero
        case .determinate(let ratio):
            let clamped = max(0, min(1, ratio))
            fillLayer.frame = CGRect(x: 0, y: 0, width: max(2, w * CGFloat(clamped)), height: h)
        case .indeterminate:
            let segW = max(8, w * 0.38)
            fillLayer.frame = CGRect(x: 0, y: 0, width: segW, height: h)
            if !reduceMotion && w > segW {
                let anim = CABasicAnimation(keyPath: "position.x")
                anim.fromValue = segW * 0.5
                anim.toValue = w - segW * 0.5
                anim.duration = 0.9
                anim.autoreverses = true
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                fillLayer.add(anim, forKey: "indeterminateSlide")
            }
        }
        CATransaction.commit()
    }
}

/// 비활성 패널에서도 첫 클릭을 바로 받는 버튼. 안에 넣은 글자·게이지가 클릭을 가로채지 않는다.
final class BarButton: NSButton {
    var appID = ""
    var url: URL?
    var pinnedBlockIndex: Int?
    var folderLocation: FolderLocation?
    var pinnedTarget: PinnedTarget? {
        if let folderLocation { return folderLocation.pinnedTarget }
        if !appID.isEmpty { return .app(appID) }
        return nil
    }
    weak var tileView: NSView?
    weak var resourceView: ResourceSlotView?
    var isRunningAppTile = false
    var axWindow: AXWindowHandle?
    var stackIndex: Int?
    var stackFileURL: URL?
    var hoverTitle: String?
    var onHoverChange: ((BarButton, Bool) -> Void)?
    var onLeftMouseDown: ((BarButton, NSEvent) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?
    private var badgeContainer: NSView?
    private var badgeField: NSTextField?
    private var downloadBar: DownloadProgressBarView?

    func setDownloadProgress(_ state: DownloadIndicatorState, reduceMotion: Bool) {
        if state == .idle {
            downloadBar?.update(state: .idle, reduceMotion: reduceMotion)
            downloadBar?.isHidden = true
            return
        }
        if downloadBar == nil {
            let bar = DownloadProgressBarView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
                bar.heightAnchor.constraint(equalToConstant: 4),
            ])
            downloadBar = bar
        }
        downloadBar?.isHidden = false
        downloadBar?.update(state: state, reduceMotion: reduceMotion)
    }

    func setBadgeText(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            badgeContainer?.isHidden = true
            return
        }
        if badgeContainer == nil {
            let box = NSView()
            box.wantsLayer = true
            box.translatesAutoresizingMaskIntoConstraints = false
            box.layer?.backgroundColor = NSColor.systemRed.cgColor
            box.layer?.cornerRadius = 8
            let lbl = NSTextField(labelWithString: "")
            lbl.font = .systemFont(ofSize: 10, weight: .bold)
            lbl.textColor = .white
            lbl.alignment = .center
            lbl.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(lbl)
            addSubview(box)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
                lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
                lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
                lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
                box.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
                box.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),
                box.topAnchor.constraint(equalTo: topAnchor, constant: -2),
                box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 2),
            ])
            badgeContainer = box
            badgeField = lbl
        }
        badgeField?.stringValue = trimmed
        badgeContainer?.isHidden = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        guard onHoverChange != nil else {
            hoverTrackingArea = nil
            return
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChange?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChange?(self, false)
    }

    func setDropHighlighted(_ highlighted: Bool) {
        wantsLayer = true
        if highlighted {
            layer?.cornerRadius = max(10, bounds.width * 0.24)
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = 2
        } else {
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
        }
    }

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

/// 앱 아이콘별 컨텍스트 메뉴. 버튼마다 독립으로 붙어 오른쪽 클릭·Control+클릭·손쉬운 사용 모두 정확한 앱과 PID 를 가리킨다.
final class AppIconMenu: NSMenu {
    let appID: String
    let isPinned: Bool
    let inFolder: FolderLocation?
    let pid: pid_t?
    init(appID: String, isPinned: Bool, inFolder: FolderLocation? = nil, pid: pid_t? = nil) {
        self.appID = appID
        self.isPinned = isPinned
        self.inFolder = inFolder
        self.pid = pid
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

final class AppActionPayload: NSObject {
    let appID: String
    let pid: pid_t?
    init(appID: String, pid: pid_t?) {
        self.appID = appID
        self.pid = pid
    }
}

/// 폴더 타일 컨텍스트 메뉴.
final class FolderIconMenu: NSMenu {
    let location: FolderLocation
    init(location: FolderLocation) {
        self.location = location
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

/// 휴지통 타일 컨텍스트 메뉴.
final class TrashIconMenu: NSMenu {
    init() {
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

/// 폴더 스택 타일 컨텍스트 메뉴.
final class StackIconMenu: NSMenu {
    let stackIndex: Int
    init(stackIndex: Int) {
        self.stackIndex = stackIndex
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

/// 위젯 판 컨텍스트 메뉴.
final class WidgetContextMenu: NSMenu {
    let kind: WidgetKind
    init(kind: WidgetKind) {
        self.kind = kind
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

/// 비활성 패널 안에서 첫 클릭을 바로 전달하는 위젯 제어용 버튼.
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 위젯 판 내부 스크롤 이벤트를 받아 세트(페이지) 전환으로 전달하는 컨테이너 뷰.
@MainActor
final class WidgetScrollBoxView: NSView {
    var onScroll: ((NSEvent) -> Void)?
    var onPrimaryClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if let onScroll {
            onScroll(event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !event.modifierFlags.contains(.control), let onPrimaryClick {
            onPrimaryClick()
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// 배터리 잔량 원형 링 게이지 뷰.
@MainActor
final class CircularGaugeView: NSView {
    let percent: Int?
    let isCharging: Bool
    let symbolName: String?
    let diameter: CGFloat

    init(percent: Int?, isCharging: Bool, symbolName: String?, diameter: CGFloat) {
        self.percent = percent
        self.isCharging = isCharging
        self.symbolName = symbolName
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let lineW: CGFloat = diameter >= 30 ? 3.4 : 2.6
        let ringRect = bounds.insetBy(dx: lineW / 2 + 0.5, dy: lineW / 2 + 0.5)
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(ringRect.width, ringRect.height) / 2

        let track = NSBezierPath(ovalIn: ringRect)
        track.lineWidth = lineW
        ResourceVisualStyle.trackColor.setStroke()
        track.stroke()

        if let pct = percent, pct > 0 {
            let clamped = CGFloat(min(100, max(0, pct)))
            let color: NSColor = isCharging
                ? .systemGreen
                : (pct < 10 ? .systemRed : (pct < 20 ? .systemOrange : .systemGreen))
            let arc = NSBezierPath()
            arc.lineWidth = lineW
            arc.lineCapStyle = .round
            let endAngle = 90.0 - (360.0 * clamped / 100.0)
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90.0, endAngle: endAngle, clockwise: true)
            color.setStroke()
            arc.stroke()
        }

        let chosenSymbol = isCharging ? "bolt.fill" : symbolName
        if let sym = chosenSymbol,
           let baseImg = NSImage(systemSymbolName: sym, accessibilityDescription: nil) {
            let ptSize = max(9, (diameter * 0.36).rounded())
            let cfg = NSImage.SymbolConfiguration(pointSize: ptSize, weight: .semibold)
                .applying(.init(hierarchicalColor: ResourceVisualStyle.normalColor))
            let img = baseImg.withSymbolConfiguration(cfg) ?? baseImg
            let sz = img.size
            let dst = NSRect(x: center.x - sz.width / 2, y: center.y - sz.height / 2, width: sz.width, height: sz.height)
            img.draw(in: dst)
        }
    }
}

/// 클릭을 가로채지 않는 장식용 박스(점·알약 바탕이 버튼을 가리지 않도록 한다).
@MainActor
final class PassThroughBox: NSBox {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 위젯 페이지가 2쪽 이상일 때 끝에 놓는 얇은 알약형 점 표시기(밝은 배경 대비용 어두운 바탕 포함).
@MainActor
final class WidgetPagerView: NSView {
    let hitBackingBox = NSBox()
    let scrimBox = PassThroughBox()
    private(set) var dotViews: [PassThroughBox] = []
    private(set) var dotButtons: [FirstMouseButton] = []
    var onSelectPage: ((Int) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    private let pageCount: Int
    private let activePage: Int
    let metrics: WidgetPagerMetrics

    init(pageCount: Int, activePage: Int, isVertical: Bool, crossThickness: CGFloat) {
        self.pageCount = pageCount
        self.activePage = activePage
        self.metrics = widgetPagerMetrics(
            pageCount: pageCount,
            activePage: activePage,
            isVertical: isVertical,
            crossThickness: crossThickness
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        let outerH = metrics.outerSize.height

        // 투명 창(기본 항상 보임)에서도 알약 둘레 확장 클릭·스크롤 영역이 뒤 창으로 넘어가지 않도록 눈에 안 띄는 바탕을 깐다.
        hitBackingBox.boxType = .custom
        hitBackingBox.borderWidth = 0
        hitBackingBox.cornerRadius = 0
        hitBackingBox.fillColor = NSColor.black.withAlphaComponent(0.01)
        hitBackingBox.contentViewMargins = .zero
        hitBackingBox.setAccessibilityElement(false)
        hitBackingBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hitBackingBox)

        scrimBox.boxType = .custom
        scrimBox.borderWidth = 0.5
        scrimBox.borderColor = NSColor.white.withAlphaComponent(0.16)
        scrimBox.cornerRadius = metrics.pillCornerRadius
        scrimBox.fillColor = BarContrastStyle.scrimColor
        scrimBox.contentViewMargins = .zero
        scrimBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrimBox)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: metrics.outerSize.width),
            heightAnchor.constraint(equalToConstant: outerH),
            hitBackingBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.hitRect.minX),
            hitBackingBox.topAnchor.constraint(equalTo: topAnchor, constant: outerH - metrics.hitRect.maxY),
            hitBackingBox.widthAnchor.constraint(equalToConstant: metrics.hitRect.width),
            hitBackingBox.heightAnchor.constraint(equalToConstant: metrics.hitRect.height),
            scrimBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.pillRect.minX),
            scrimBox.topAnchor.constraint(equalTo: topAnchor, constant: outerH - metrics.pillRect.maxY),
            scrimBox.widthAnchor.constraint(equalToConstant: metrics.pillRect.width),
            scrimBox.heightAnchor.constraint(equalToConstant: metrics.pillRect.height),
        ])

        var createdDots: [PassThroughBox] = []
        for idx in 0..<pageCount {
            let isCurrent = (idx == activePage)
            let dotRect = metrics.dotRects[idx]
            let dot = PassThroughBox()
            dot.boxType = .custom
            dot.borderWidth = 0
            dot.cornerRadius = dotRect.width / 2
            dot.fillColor = NSColor.white.withAlphaComponent(isCurrent ? 0.96 : 0.38)
            dot.contentViewMargins = .zero
            dot.setAccessibilityElement(false)
            dot.translatesAutoresizingMaskIntoConstraints = false
            addSubview(dot)
            createdDots.append(dot)
            NSLayoutConstraint.activate([
                dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dotRect.minX),
                dot.topAnchor.constraint(equalTo: topAnchor, constant: outerH - dotRect.maxY),
                dot.widthAnchor.constraint(equalToConstant: dotRect.width),
                dot.heightAnchor.constraint(equalToConstant: dotRect.height),
            ])
        }
        self.dotViews = createdDots

        var createdButtons: [FirstMouseButton] = []
        for idx in 0..<pageCount {
            let btnRect = metrics.buttonRects[idx]
            let btn = FirstMouseButton(title: "", target: self, action: #selector(dotClicked(_:)))
            btn.tag = idx
            btn.isBordered = false
            btn.imagePosition = .imageOnly
            (btn.cell as? NSButtonCell)?.highlightsBy = []
            btn.setAccessibilityLabel("위젯 \(idx + 1)쪽")
            btn.translatesAutoresizingMaskIntoConstraints = false
            addSubview(btn)
            createdButtons.append(btn)
            NSLayoutConstraint.activate([
                btn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: btnRect.minX),
                btn.topAnchor.constraint(equalTo: topAnchor, constant: outerH - btnRect.maxY),
                btn.widthAnchor.constraint(equalToConstant: btnRect.width),
                btn.heightAnchor.constraint(equalToConstant: btnRect.height),
            ])
        }
        self.dotButtons = createdButtons
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func dotClicked(_ sender: NSButton) {
        onSelectPage?(sender.tag)
    }

    override func scrollWheel(with event: NSEvent) {
        if let onScroll {
            onScroll(event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// 이름 편집과 Esc 닫기를 받을 수 있는 펼친 폴더 패널.
final class FolderPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(); return }
        super.keyDown(with: event)
    }
}

/// 자동 가리기 숨김 상태에서 화면 가장자리 2pt 에만 두는 감지 띠 뷰(클릭은 가로채지 않고 포인터·외부 끌기 진입만 감지).
@MainActor
final class EdgeSensorView: NSView {
    var onTrigger: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onTrigger?() }
    override func mouseMoved(with event: NSEvent) { onTrigger?() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onTrigger?()
        return []
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
        ResourceVisualStyle.trackColor.setFill()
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

/// 바탕 없이 유리 판 위에 바로 놓는 사용량·위젯 글자. 아이콘 아래 CPU·메모리 숫자와 같은 색을 쓰고 그림자는 없다.
@MainActor func applyBarTextStyle(_ field: NSTextField, color: NSColor = ResourceVisualStyle.normalColor) {
    field.textColor = color
}

@MainActor func barLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                         color: NSColor = ResourceVisualStyle.normalColor) -> NSTextField {
    let field = label(text, size: size, weight: weight)
    applyBarTextStyle(field, color: color)
    return field
}

/// 메뉴 안에서 끌고 있는 동안 즉시 반영하고 마우스를 놓을 때 한 번만 저장하는 슬라이더.
final class MenuSlider: NSSlider {
    var onPressJump: ((Double) -> Void)?
    var onDrag: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?
    private var didMoveInTrack = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        didMoveInTrack = false
        super.mouseDown(with: event)
        didMoveInTrack = false
        onCommit?(doubleValue)
    }

    func notifyTrackStep(_ next: Double) {
        if !didMoveInTrack {
            didMoveInTrack = true
            if let onPressJump {
                onPressJump(next)
                return
            }
        }
        onDrag?(next)
    }

    override func accessibilityPerformIncrement() -> Bool {
        let ok = super.accessibilityPerformIncrement()
        if ok { onPressJump?(doubleValue) ?? onDrag?(doubleValue); onCommit?(doubleValue) }
        return ok
    }

    override func accessibilityPerformDecrement() -> Bool {
        let ok = super.accessibilityPerformDecrement()
        if ok { onPressJump?(doubleValue) ?? onDrag?(doubleValue); onCommit?(doubleValue) }
        return ok
    }
}

/// macOS 26 공개 API 기반 Liquid Glass 판(드래그 배지 등 단발 보조 뷰용).
@MainActor func glassPlate(_ content: NSView, radius: CGFloat, x: CGFloat, y: CGFloat) -> NSGlassEffectView {
    let glass = NSGlassEffectView()
    glass.style = .regular
    glass.cornerRadius = radius
    let body = inset(content, x: x, y: y)
    GlassScrimBox(radius: radius).fill(body)
    glass.contentView = body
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
    let drawerURL: URL
    let dockController: SystemDockController
    var config = Config()
    var configError: String?
    var lastError: String?

    var providers: [Provider] = []
    var updatedAt: Date?
    var usageError: String?
    var usageBroken = 0  // 마지막 성공 출력에서 읽지 못한 항목 수
    var usageRunning = false
    var usageState = UsageState()
    var usageManual = false

    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let usageButton = BarButton(title: "", target: nil, action: nil)
    let glassContainer = DockDropView()
    let bar = stack([], .horizontal, spacing: 10, align: .centerY)
    let menu = NSMenu()
    let usageMenu = NSMenu()
    var shown: [ShownBlock] = []
    var renderedPosition: DockPosition = .bottom
    weak var drawerBarButton: BarButton?
    var recentAppIDs: [String] = []
    var recentPlate: BlockPlateView?
    var recentSignature: [String] = []
    var minimizedPlate: BlockPlateView?
    var minimizedSignature: [String] = []
    var stacksPlate: BlockPlateView?
    var renderedStacks: [FolderStack] = []
    var renderedStacksPosition: DockPosition = .bottom
    var stackPopover: NSPopover?
    var widgetPlates: [BlockPlateView] = []
    var widgetPagerView: WidgetPagerView?
    var widgetPageIndex = 0
    var widgetScrollPager = WidgetScrollPager()
    var renderedWidgetPlanSignature = ""
    var musicDistributedObservers: [NSObjectProtocol] = []
    var musicSnapshots: [String: MusicTrackSnapshot] = [:]
    var deniedMusicAutomationBundleIDs: Set<String> = []
    let musicScriptQueue = DispatchQueue(label: "io.github.lokihost.snikt.music", qos: .utility)
    var musicScriptInFlight: Set<String> = []
    var batteryRunLoopSource: CFRunLoopSource?
    var batteryTimer: Timer?
    var currentBatteryDisplay = BatteryWidgetDisplay(
        hasInternalBattery: false,
        percent: nil,
        isCharging: false,
        isOnACPower: true,
        statusText: "전원 연결",
        accessories: []
    )
    var calendarEventStore: EKEventStore?
    var calendarChangedObserver: NSObjectProtocol?
    var calendarTimer: Timer?
    var didRequestCalendarAccessInSession = false
    var currentCalendarDisplay: CalendarWidgetDisplay = .permissionNeeded
    var clockTimer: Timer?
    weak var liveClockTimeLabel: NSTextField?
    weak var liveClockSecondsLabel: NSTextField?
    weak var liveClockDateLabel: NSTextField?
    var liveClockSize: WidgetDisplaySize = .compact
    var liveClockIsVertical = false
    var settingsWindowController: SettingsWindowController?
    var isBarAutoHidden = false
    var autoHideTransitionToken = 0
    var visibleBarFrame: NSRect = .zero
    var openMenus = Set<ObjectIdentifier>()
    let autoHideTimers = AutoHideTimerCoordinator()
    var smartHideOverlaps = false
    var isAccessibilityTrusted: () -> Bool = { AXIsProcessTrusted() }
    var requestAccessibilityPrompt: () -> Bool = {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    var openAccessibilitySystemSettings: () -> Void = {
        NSWorkspace.shared.open(accessibilitySystemSettingsURL)
    }
    var startAtLoginLastError: String?
    weak var downloadsStackButton: BarButton?
    var monitoredDownloadsURL: URL?
    var downloadProgressSubscriber: Any?
    var trackedDownloadProgresses: [ObjectIdentifier: (progress: Progress, observations: [NSKeyValueObservation])] = [:]
    var downloadsDirWatchSource: DispatchSourceFileSystemObject?
    var downloadIndicatorState: DownloadIndicatorState = .idle
    var downloadMonitorPermissionDenied = false
    var cachedDownloadsTempFileCount = 0
    var downloadCancelTracker = DownloadCancelTracker()
    let edgeSensorPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let edgeSensorView = EdgeSensorView()
    var pointerGlobalMonitor: Any?
    var pointerLocalMonitor: Any?
    var isMagnified = false
    var knownLoginItemPaths: Set<String>?
    let axQueue = DispatchQueue(label: "io.github.lokihost.snikt.ax", qos: .utility)
    var axPollInFlight = false
    let resourceQueue = DispatchQueue(label: "io.github.lokihost.snikt.resource", qos: .utility)
    let resourceSampler = ProcessResourceSampler()
    var resourcePollInFlight = false
    var lastResourceSampleUptime: TimeInterval?
    var cachedAppResources: [String: AppResourceUsage] = [:]
    var resourceStyle: ResourceStyle = .defaultStyle
    var isHybridRevealingNumbers = false
    let injectedTestResources: [String: AppResourceUsage]?
    let injectedRunningAppOrder: [String]
    let testOnlyInjectedRunning: Bool
    let testPointerFilePath: String?
    var lastTestPointer: NSPoint?
    var testPointerPollTimer: Timer?
    let resourceSlotHeights = NSHashTable<NSLayoutConstraint>.weakObjects()
    var cachedWindowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
    var cachedBadgesByBundleID: [String: String] = [:]
    var cachedBadgesByTitle: [String: String] = [:]
    weak var trashButton: BarButton?
    var trashWatchSource: DispatchSourceFileSystemObject?
    var nameBalloonPanel: NSPanel?
    var nameBalloonLabel: NSTextField?
    weak var hoveredBalloonButton: BarButton?
    lazy var appDrawer = AppDrawerController(delegate: self)
    var appsBlockRows: [Int: (glass: BlockPlateView, row: NSStackView, hasTitle: Bool)] = [:]
    var isDragging = false
    var isExternalDragging = false
    var pendingAppsRefresh = false
    var externalBaselineDropAreas: [AppsBlockDropArea]?
    var externalBaselineTrashRect: NSRect?
    var externalStickyOnto: StickyOntoTarget?
    var dropPlaceholder: NSView?
    var dropPlaceholderMainConstraint: NSLayoutConstraint?
    var retiringPlaceholders = Set<ObjectIdentifier>()
    var currentDropSlot: (blockIndex: Int, before: PinnedTarget?)?
    var positionTransitionToken = 0
    weak var highlightedDropButton: BarButton?
    let iconWidths = NSHashTable<NSLayoutConstraint>.weakObjects()  // 블록을 버리면 같이 사라진다
    let providerIconWidths = NSHashTable<NSLayoutConstraint>.weakObjects()
    let usageWrapConstraints = NSHashTable<NSLayoutConstraint>.weakObjects()
    let popover = NSPopover()
    var clickMonitor: Any?

    struct ActiveLaunchBounce {
        let token: Int
        let appID: String
        weak var button: BarButton?
        let fallbackToDrawer: Bool
        let startedAt: TimeInterval
        var completedCycles: Int
        var finishedLaunching: Bool
    }
    var activeLaunchBounces: [String: ActiveLaunchBounce] = [:]
    var launchBounceTokenCounter = 0

    var folderPanel: FolderPanel?
    var folderGlassView: NSGlassEffectView?
    var openFolderLocation: FolderLocation?
    weak var openFolderAnchorButton: BarButton?
    var folderTitleButton: NSButton?
    var folderTitleEditor: NSTextField?
    var isEditingFolderTitle = false
    var cancelledFolderRename = false
    var pendingFolderRefresh = false
    var folderCellButtons: [BarButton] = []
    var folderGlobalMonitor: Any?
    var folderLocalMonitor: Any?
    var suppressNextFolderToggle: FolderLocation?
    let signalQueue = DispatchQueue(label: "io.github.lokihost.snikt.signal")
    var signalSources: [DispatchSourceSignal] = []

    override init() {
        let dir = appSupportDirectory()
        supportDir = dir
        configURL = dir.appending(path: "config.json")
        drawerURL = dir.appending(path: "drawer.json")
        dockController = SystemDockController(restoreURL: dir.appending(path: "dock-restore.json"))
        let env = ProcessInfo.processInfo.environment
        if let rawInjected = env["SNIKT_TEST_RESOURCES"], !rawInjected.isEmpty {
            let data: Data? = rawInjected.hasPrefix("/")
                ? (try? Data(contentsOf: URL(fileURLWithPath: rawInjected)))
                : Data(rawInjected.utf8)
            let parsed = data.flatMap(parseInjectedAppResources)
            injectedTestResources = parsed
            injectedRunningAppOrder = parsed?.keys.sorted() ?? []
        } else {
            injectedTestResources = nil
            injectedRunningAppOrder = []
        }
        testOnlyInjectedRunning = env["SNIKT_TEST_ONLY_INJECTED_RUNNING"] == "1"
        testPointerFilePath = env["SNIKT_TEST_POINTER_FILE"].flatMap { $0.isEmpty ? nil : $0 }
        let isolatedSupport = !(env["SNIKT_SUPPORT_DIR"] ?? "").isEmpty
        if isolatedSupport {
            let trusted = resolveIsolatedAccessibilityTrusted(env: env)
            isAccessibilityTrusted = { trusted }
            requestAccessibilityPrompt = { trusted }
            openAccessibilitySystemSettings = {}
        }
        super.init()
        resourceStyle = Self.readActiveResourceStyle()
        if let injectedTestResources {
            cachedAppResources = injectedTestResources
        }
        installSignalHandlers()
    }

    static func readActiveResourceStyle() -> ResourceStyle {
        let domain = sniktDefaultsDomain as CFString
        CFPreferencesAppSynchronize(domain)
        let cfVal = CFPreferencesCopyAppValue("resourceStyle" as CFString, domain) as? String
        let stdVal = UserDefaults.standard.string(forKey: "resourceStyle")
        return resolveResourceStyle(
            envValue: ProcessInfo.processInfo.environment["SNIKT_RESOURCE_STYLE"],
            defaultsValue: stdVal ?? cfVal
        )
    }

    static func readPersistedAccessibilityPromptFlag() -> Bool {
        let domain = sniktDefaultsDomain as CFString
        CFPreferencesAppSynchronize(domain)
        if let cfVal = CFPreferencesCopyAppValue(accessibilityPromptedDefaultsKey as CFString, domain) as? Bool {
            return cfVal
        }
        return readPersistedAccessibilityPrompted(defaults: .standard)
    }

    static func writePersistedAccessibilityPromptFlag(_ value: Bool) {
        savePersistedAccessibilityPrompted(value, defaults: .standard)
        let domain = sniktDefaultsDomain as CFString
        CFPreferencesSetAppValue(accessibilityPromptedDefaultsKey as CFString, value as CFBoolean, domain)
        CFPreferencesAppSynchronize(domain)
    }

    func promptAccessibilityOnLaunchIfNeeded() {
        let isolatedSupport = !(ProcessInfo.processInfo.environment["SNIKT_SUPPORT_DIR"] ?? "").isEmpty
        guard !isolatedSupport else { return }
        requestAccessibilityPermissionOnceIfNeeded(
            hasPrompted: Self.readPersistedAccessibilityPromptFlag,
            markPrompted: { Self.writePersistedAccessibilityPromptFlag(true) },
            requestPrompt: requestAccessibilityPrompt
        )
    }

    @objc func openAccessibilitySettings() {
        openAccessibilitySystemSettings()
    }

    @objc func appDidBecomeActive() {
        refreshMinimizedWindows()
        refreshSettingsWindowIfOpen()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        buildPanel()
        applyConfigLoad(isStartup: true)

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(appLaunched(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        for name in [NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            workspace.addObserver(self, selector: #selector(appsChanged), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(appTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(activeSpaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(layoutBar),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        let timer = Timer.scheduledTimer(timeInterval: 300, target: self, selector: #selector(refreshUsage), userInfo: nil, repeats: true)
        timer.tolerance = 15
        let minTimer = Timer.scheduledTimer(timeInterval: 4, target: self, selector: #selector(refreshMinimizedWindows), userInfo: nil, repeats: true)
        minTimer.tolerance = 1
        let resTimer = Timer.scheduledTimer(timeInterval: 3, target: self, selector: #selector(refreshAppResources), userInfo: nil, repeats: true)
        resTimer.tolerance = 0.5
        startWatchingTrash()
        let lockedHoverEnv = env["SNIKT_TEST_HOVER_APP_ID"]
        let isolatedCapturePath: String? = {
            guard !(env["SNIKT_SUPPORT_DIR"] ?? "").isEmpty,
                  let path = env["SNIKT_CAPTURE_SETTINGS_PNG"], !path.isEmpty else { return nil }
            return path
        }()
        if lockedHoverEnv == nil && testPointerFilePath == nil && isolatedCapturePath == nil {
            installPointerMonitors()
        } else if lockedHoverEnv != nil {
            panel.ignoresMouseEvents = true
        }
        if testPointerFilePath != nil {
            let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let pt = self.currentPointerLocation()
                    if self.lastTestPointer != pt {
                        self.lastTestPointer = pt
                        self.handlePointerMoved(at: pt)
                    }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            testPointerPollTimer = t
        }
        promptAccessibilityOnLaunchIfNeeded()
        refreshMinimizedWindows()
        refreshAppResources()
        DispatchQueue.main.asyncAfter(deadline: .now() + resourceFollowUpDelay) { [weak self] in
            self?.refreshAppResources()
        }
        if let capturePath = isolatedCapturePath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                let ctrl = SettingsWindowController(delegate: self)
                self.settingsWindowController = ctrl
                try? ctrl.captureFullContentPNG(to: URL(fileURLWithPath: capturePath))
                NSApp.terminate(nil)
            }
            return
        }
        panel.orderFrontRegardless()
        if let lockedAppID = lockedHoverEnv {
            if !lockedAppID.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.applyLockedTestHover(appID: lockedAppID)
                }
            }
        } else {
            syncSmartHideTimer()
            evaluateAutoHide(at: currentPointerLocation())
        }
    }

    func currentPointerLocation() -> NSPoint {
        if let path = testPointerFilePath,
           let raw = try? String(contentsOfFile: path, encoding: .utf8) {
            let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
            if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
                return NSPoint(x: x, y: y)
            }
        }
        return NSEvent.mouseLocation
    }

    func applyLockedTestHover(appID: String) {
        layoutBar()
        guard let btn = findBarButtonForApp(appID), btn.window === panel else { return }
        let rect = panel.convertToScreen(btn.convert(btn.bounds, to: nil))
        let center = NSPoint(x: rect.midX, y: rect.midY)
        handlePointerMoved(at: center)
        showNameBalloon(for: btn)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        autoHideTimers.invalidateAll()
        stopDownloadMonitoring()
        stopAllWidgetControllers()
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

        glassContainer.wantsLayer = true
        glassContainer.clipsToBounds = false
        bar.wantsLayer = true
        bar.clipsToBounds = false
        glassContainer.attachBar(bar)
        glassContainer.onExternalDrag = { [weak self] urls, point in self?.handleExternalDrag(urls: urls, at: point) ?? [] }
        glassContainer.onExternalExit = { [weak self] in self?.handleExternalExit() }
        glassContainer.onExternalDrop = { [weak self] urls, point in self?.handleExternalDrop(urls: urls, at: point) ?? false }
        panel.contentView = glassContainer
        panel.appearance = NSAppearance(named: .darkAqua)  // 시스템 외형과 상관없이 어두운 유리 + 밝은 글자
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let customLevel = ProcessInfo.processInfo.environment["SNIKT_TEST_WINDOW_LEVEL"].flatMap(Int.init)
        panel.level = NSWindow.Level(rawValue: customLevel ?? (NSWindow.Level.floating.rawValue + 1))
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.title = "Snikt"
        popover.behavior = .transient
        popover.delegate = self

        edgeSensorView.onTrigger = { [weak self] in
            guard let self else { return }
            self.evaluateAutoHide(at: self.currentPointerLocation())
        }
        edgeSensorPanel.contentView = edgeSensorView
        edgeSensorPanel.isOpaque = false
        edgeSensorPanel.backgroundColor = .clear
        edgeSensorPanel.hasShadow = false
        edgeSensorPanel.level = panel.level
        edgeSensorPanel.hidesOnDeactivate = false
        edgeSensorPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        edgeSensorPanel.title = "SniktEdgeSensor"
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
            plate.applyMetrics(iconSize: iconW, opacity: opacity, resourceStyle: resourceStyle)
        }
        let slotH = resourceSlotHeight(forIconSize: iconW, style: resourceStyle)
        for constraint in resourceSlotHeights.allObjects where (constraint.firstItem as? NSView)?.window != nil {
            constraint.constant = slotH
        }
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                if let btn = tileButton(for: view), let resView = btn.resourceView {
                    resView.apply(iconSize: iconW, style: resourceStyle, usage: cachedAppResources[btn.appID])
                }
            }
        }
    }

    func applyOpacity() {
        let alpha = CGFloat(config.appearance.opacity)
        for plate in blockPlates() {
            plate.glass.alphaValue = alpha
        }
        folderGlassView?.alphaValue = alpha
    }

    var currentMotion: DockMotion {
        DockMotion(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    var uiEaseOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    }

    var autoHideEaseOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    }

    var autoHideEaseIn: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.42, 0, 1, 1)
    }

    @objc func layoutBar() {
        performLayoutBar(animatedDuration: 0)
    }

    func performLayoutBar(
        animatedDuration: TimeInterval,
        timingFunction: CAMediaTimingFunction? = nil,
        completion: (@MainActor () -> Void)? = nil
    ) {
        guard let screen = NSScreen.screens.first else { return }
        let position = config.appearance.position
        let preferred = config.appearance.iconSize
        bar.orientation = position.isVertical ? .vertical : .horizontal
        bar.alignment = switch position {
        case .bottom: .bottom
        case .top: .top
        case .left: .leading
        case .right: .trailing
        }

        let activeIcons = iconWidths.allObjects.filter { ($0.firstItem as? NSView)?.window != nil }
        let activeProviderIcons = providerIconWidths.allObjects.filter { ($0.firstItem as? NSView)?.window != nil }
        let scalableCount = activeIcons.count + (position.isVertical ? activeProviderIcons.count : 0)

        applyIconMetrics(preferred)
        let maxLen = maxBarLength(screen: screen.frame, visible: screen.visibleFrame,
                                  position: position, replaceSystemDock: config.replaceSystemDock)
        let hasLeading = !nonWidgetArrangedSubviews().isEmpty
        let initialHeadroom = barHeadroomInsets(iconSize: preferred,
                                                position: position,
                                                magnification: config.appearance.magnification,
                                                reduceMotion: currentMotion.reduceMotion)
        let initialWidgetReserve = minimumSingleWidgetBudget(
            enabled: config.enabledWidgets,
            hasLeadingPlates: hasLeading,
            iconSize: preferred,
            isVertical: position.isVertical,
            spacing: bar.spacing
        )
        let measured = nonWidgetBarMeasuredLength(position: position, headroom: initialHeadroom) + initialWidgetReserve
        var effective = fittedIconSize(base: preferred, count: max(scalableCount, 1), measuredLength: measured,
                                       screen: screen.frame, visible: screen.visibleFrame,
                                       position: position, replaceSystemDock: config.replaceSystemDock)
        if effective != preferred || measured > maxLen {
            for _ in 0..<10 {
                applyIconMetrics(effective)
                let loopHeadroom = barHeadroomInsets(iconSize: effective,
                                                     position: position,
                                                     magnification: config.appearance.magnification,
                                                     reduceMotion: currentMotion.reduceMotion)
                let loopReserve = minimumSingleWidgetBudget(
                    enabled: config.enabledWidgets,
                    hasLeadingPlates: hasLeading,
                    iconSize: effective,
                    isVertical: position.isVertical,
                    spacing: bar.spacing
                )
                let remeasured = nonWidgetBarMeasuredLength(position: position, headroom: loopHeadroom) + loopReserve
                guard remeasured > maxLen, effective > Appearance.minDisplayIconSize else { break }
                let next = iconSize(base: effective, count: max(scalableCount, 1), overflow: remeasured - maxLen)
                if next >= effective { break }
                effective = next
            }
            applyIconMetrics(effective)
        }

        var finalHeadroom = barHeadroomInsets(iconSize: effective,
                                              position: position,
                                              magnification: config.appearance.magnification,
                                              reduceMotion: currentMotion.reduceMotion)
        if !config.enabledWidgets.isEmpty {
            let finalNonWidget = nonWidgetBarMeasuredLength(position: position, headroom: finalHeadroom)
            let minNeeded = minimumSingleWidgetBudget(
                enabled: config.enabledWidgets,
                hasLeadingPlates: hasLeading,
                iconSize: effective,
                isVertical: position.isVertical,
                spacing: bar.spacing
            )
            // 아이콘을 최소 크기까지 줄여도 위젯 1개 자리가 안 나오면 위젯은 숨겨지므로 아이콘만 불필요하게 작아지지 않게 위젯 예약 없이 다시 맞춘다.
            if maxLen - finalNonWidget < minNeeded && effective < preferred {
                applyIconMetrics(preferred)
                let unreservedMeasured = nonWidgetBarMeasuredLength(position: position, headroom: initialHeadroom)
                var restored = fittedIconSize(base: preferred, count: max(scalableCount, 1), measuredLength: unreservedMeasured,
                                              screen: screen.frame, visible: screen.visibleFrame,
                                              position: position, replaceSystemDock: config.replaceSystemDock)
                if restored != preferred || unreservedMeasured > maxLen {
                    for _ in 0..<10 {
                        applyIconMetrics(restored)
                        let h = barHeadroomInsets(iconSize: restored, position: position, magnification: config.appearance.magnification, reduceMotion: currentMotion.reduceMotion)
                        let rem = nonWidgetBarMeasuredLength(position: position, headroom: h)
                        guard rem > maxLen, restored > Appearance.minDisplayIconSize else { break }
                        let next = iconSize(base: restored, count: max(scalableCount, 1), overflow: rem - maxLen)
                        if next >= restored { break }
                        restored = next
                    }
                }
                effective = restored
                applyIconMetrics(effective)
                finalHeadroom = barHeadroomInsets(iconSize: effective,
                                                  position: position,
                                                  magnification: config.appearance.magnification,
                                                  reduceMotion: currentMotion.reduceMotion)
            }
        }
        bar.edgeInsets = finalHeadroom
        updateWidgetsForLayout(maxBarLen: maxLen, effectiveIconSize: effective, position: position, headroom: finalHeadroom)

        let size = bar.fittingSize
        let visibleOrigin = barOrigin(size: size, screen: screen.frame, visible: screen.visibleFrame,
                                      dock: readSystemDock(), replaceSystemDock: config.replaceSystemDock,
                                      position: position)
        visibleBarFrame = NSRect(origin: visibleOrigin, size: size)
        let origin = (config.appearance.hideMode != .never && isBarAutoHidden)
            ? hiddenBarOrigin(visibleOrigin: visibleOrigin, size: size, screen: screen.frame, position: position)
            : visibleOrigin
        let targetFrame = NSRect(origin: origin, size: size)
        if animatedDuration > 0, panel.isVisible, panel.frame.size != .zero {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = animatedDuration
                ctx.timingFunction = timingFunction ?? uiEaseOut
                ctx.allowsImplicitAnimation = true
                bar.layoutSubtreeIfNeeded()
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: {
                if let completion {
                    Task { @MainActor in completion() }
                }
            })
        } else {
            panel.setFrame(targetFrame, display: true)
            completion?()
        }
        syncEdgeSensorPanel()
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

    @objc func appActivated(_ notification: Notification) {
        if appDrawer.isOpen,
           let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appDrawer.close(animate: true)
        }
        appsChanged()
        if config.appearance.hideMode == .smart {
            DispatchQueue.main.async { [weak self] in self?.refreshSmartHideOverlapAndEvaluate() }
        }
    }

    @objc func activeSpaceChanged() {
        if config.appearance.hideMode == .smart {
            refreshSmartHideOverlapAndEvaluate()
        }
    }

    @objc func appLaunched(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            if activeLaunchBounces[id] != nil {
                activeLaunchBounces[id]?.finishedLaunching = true
            }
            if id == musicAppBundleID || id == spotifyAppBundleID {
                handleMusicPlayerAppLaunched(bundleID: id)
            }
        }
        appsChanged()
    }

    @objc func appTerminated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let id = app.bundleIdentifier {
            if canPinApp(id) {
                let pinned = allPinnedAppIDs(in: config.blocks)
                recentAppIDs = updateRecentApps(recentAppIDs, terminatedID: id, pinnedIDs: pinned)
            }
            if id == musicAppBundleID || id == spotifyAppBundleID {
                handleMusicPlayerAppTerminated(bundleID: id)
            }
        }
        appsChanged()
    }

    @objc func appsChanged() {
        // 종료 알림 시점에는 목록이 아직 안 바뀌었을 수 있어 다음 차례에 읽는다.
        DispatchQueue.main.async {
            self.refreshApps()
            if self.config.appearance.hideMode == .smart {
                self.refreshSmartHideOverlapAndEvaluate()
            }
        }
    }

    func refreshApps() {
        if isDragging || isExternalDragging {
            pendingAppsRefresh = true
            return
        }
        var running: [String: NSRunningApplication] = [:]
        var order: [String] = []
        if testOnlyInjectedRunning, injectedTestResources != nil {
            order = injectedRunningAppOrder
        } else {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
                let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
                if running.updateValue(app, forKey: id) == nil { order.append(id) }
            }
            for id in injectedRunningAppOrder where !order.contains(id) {
                order.append(id)
            }
        }
        let position = config.appearance.position
        let orientationChanged = position != renderedPosition
        let blocks = blocksToShow(config.blocks, running: order, installed: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }, needsUsage: configError != nil)
        guard orientationChanged || blocks != shown else { return }

        if orientationChanged {
            bar.arrangedSubviews.forEach { $0.removeFromSuperview() }
            recentPlate = nil
            recentSignature = []
            minimizedPlate = nil
            minimizedSignature = []
            stacksPlate = nil
            renderedStacks = []
            widgetPlates = []
            widgetPagerView = nil
            renderedWidgetPlanSignature = ""
        }

        // 방향이 같으면 바뀐 블록만 새로 만든다(최근 앱·최소화 창·폴더 스택·위젯 판은 분리 관리).
        let auxiliaryPlates: [NSView?] = [recentPlate, minimizedPlate, stacksPlate, widgetPagerView] + widgetPlates.map { Optional($0 as NSView) }
        let currentBlockViews = bar.arrangedSubviews.filter { view in
            !auxiliaryPlates.contains(where: { $0 === view })
        }
        var old = orientationChanged ? [] : Array(zip(shown, currentBlockViews))
        let views = blocks.map { block in
            if let index = old.firstIndex(where: { $0.0 == block }) { return old.remove(at: index).1 }
            return blockView(block, running: running, position: position)
        }
        old.forEach { $0.1.removeFromSuperview() }
        for (index, view) in views.enumerated() {
            if index >= bar.arrangedSubviews.count || bar.arrangedSubviews[index] !== view {
                bar.insertArrangedSubview(view, at: index)
            }
        }
        appsBlockRows = [:]
        for (block, view) in zip(blocks, views) where block.type == .apps {
            if let idx = block.blockIndex, let plate = view as? BlockPlateView {
                appsBlockRows[idx] = (glass: plate, row: plate.contentStack, hasTitle: block.title != nil)
            }
        }
        shown = blocks
        renderedPosition = position
        refreshRecentPlate(runningIDs: Set(order))
        refreshStacksPlate()
        positionAuxiliaryPlates()
        layoutBar()
        reattachActiveLaunchBouncesIfNeeded()
        refreshOpenFolderIfNeeded()
        refreshMinimizedWindows()
        refreshAppResources()
    }

    // MARK: 실행 중 앱별 CPU·RAM % (libproc, 백그라운드 3초 갱신)

    @objc func refreshAppResources() {
        pollAppResources(force: false)
    }

    func pollAppResources(force: Bool) {
        if let injectedTestResources {
            cachedAppResources = injectedTestResources
            applyResourcesToVisibleTiles()
            return
        }
        guard !isBarAutoHidden, !resourcePollInFlight else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, shouldSkipResourceSample(now: now, lastSample: lastResourceSampleUptime) {
            return
        }
        var seen: Set<String> = []
        let roots: [RunningAppProcessRoot] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier > 0 else { return nil }
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            guard seen.insert(id).inserted else { return nil }
            let prefix = app.bundleURL?.path ?? ""
            return RunningAppProcessRoot(appID: id, mainPID: app.processIdentifier, bundlePathPrefix: prefix)
        }
        guard !roots.isEmpty else {
            if !cachedAppResources.isEmpty {
                cachedAppResources = [:]
                applyResourcesToVisibleTiles()
            }
            return
        }
        lastResourceSampleUptime = now
        resourcePollInFlight = true
        let sampler = resourceSampler
        resourceQueue.async { [weak self] in
            let next = sampler.sample(appRoots: roots)
            DispatchQueue.main.async {
                guard let self else { return }
                self.resourcePollInFlight = false
                self.cachedAppResources = next
                self.applyResourcesToVisibleTiles()
            }
        }
    }

    func applyResourcesToVisibleTiles() {
        let iconW = currentIconWidth()
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                guard let btn = tileButton(for: view), !btn.appID.isEmpty,
                      let resView = btn.resourceView else { continue }
                resView.apply(iconSize: iconW, style: resourceStyle, usage: cachedAppResources[btn.appID])
            }
        }
        if let hovered = hoveredBalloonButton, nameBalloonPanel?.isVisible == true {
            showNameBalloon(for: hovered)
        }
    }

    func positionAuxiliaryPlates() {
        let aux: [NSView] = ([recentPlate, minimizedPlate, stacksPlate].compactMap { $0 as NSView? })
            + widgetPlates.map { $0 as NSView }
            + ([widgetPagerView].compactMap { $0 as NSView? })
        for plate in aux where plate.superview === bar {
            bar.removeArrangedSubview(plate)
            plate.removeFromSuperview()
        }
        for plate in aux {
            bar.addArrangedSubview(plate)
        }
    }

    func refreshRecentPlate(runningIDs: Set<String>) {
        let pinned = allPinnedAppIDs(in: config.blocks)
        let ids = visibleRecentApps(recentAppIDs, running: runningIDs, pinnedIDs: pinned, installed: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        })
        guard ids != recentSignature || (ids.isEmpty && recentPlate != nil) || (!ids.isEmpty && recentPlate == nil) else { return }
        recentSignature = ids
        if let existing = recentPlate {
            bar.removeArrangedSubview(existing)
            existing.removeFromSuperview()
            recentPlate = nil
        }
        guard !ids.isEmpty else { return }
        let position = config.appearance.position
        let tiles = ids.map { id in
            tile(AppEntry(id: id, running: false), app: nil, pinnedBlockIndex: nil, position: position)
        }
        let row = stack(tiles, position.isVertical ? .vertical : .horizontal, spacing: 6,
                        align: position.isVertical ? .centerX : .centerY)
        recentPlate = BlockPlateView(content: row, isVertical: position.isVertical, opacity: config.appearance.opacity, resourceStyle: resourceStyle)
    }

    func refreshStacksPlate() {
        let position = config.appearance.position
        let validStacks = config.stacks
        guard validStacks != renderedStacks || position != renderedStacksPosition || (validStacks.isEmpty && stacksPlate != nil) else { return }
        renderedStacks = validStacks
        renderedStacksPosition = position
        if let existing = stacksPlate {
            bar.removeArrangedSubview(existing)
            existing.removeFromSuperview()
            stacksPlate = nil
        }
        downloadsStackButton = nil
        guard !validStacks.isEmpty else {
            syncDownloadMonitoring()
            return
        }
        let tiles: [NSView] = validStacks.enumerated().map { idx, folderStack in
            let url = folderStack.expandedURL
            let button = BarButton(title: "", target: self, action: #selector(toggleStackPopover(_:)))
            button.stackIndex = idx
            button.url = url
            button.isBordered = false
            button.image = NSWorkspace.shared.icon(forFile: url.path)
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyUpOrDown
            button.hoverTitle = folderStack.displayName
            button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
            let stackMenu = StackIconMenu(stackIndex: idx)
            stackMenu.delegate = self
            button.menu = stackMenu
            button.setAccessibilityLabel("\(folderStack.displayName) 폴더")
            let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
            iconWidths.add(width)
            width.isActive = true
            button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
            if downloadsStackButton == nil && isDownloadsFolderURL(url) {
                downloadsStackButton = button
                button.setDownloadProgress(downloadIndicatorState, reduceMotion: currentMotion.reduceMotion)
            }
            return makeTileContainer(button: button, running: false, position: position)
        }
        let row = stack(tiles, position.isVertical ? .vertical : .horizontal, spacing: 6,
                        align: position.isVertical ? .centerX : .centerY)
        stacksPlate = BlockPlateView(content: row, isVertical: position.isVertical, opacity: config.appearance.opacity, resourceStyle: resourceStyle)
        syncDownloadMonitoring()
    }

    @objc func toggleStackPopover(_ sender: BarButton) {
        hideNameBalloon()
        if let existing = stackPopover, existing.isShown {
            existing.performClose(nil)
            stackPopover = nil
            return
        }
        guard let idx = sender.stackIndex, config.stacks.indices.contains(idx) else { return }
        let folderStack = config.stacks[idx]
        let entries = listStackEntries(at: folderStack.expandedURL, sortBy: folderStack.sortBy)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.delegate = self
        let vc = NSViewController()
        let contentView: NSView
        if entries.isEmpty {
            let empty = label("비어 있음", size: 12, color: .secondaryLabelColor)
            let box = stack([empty], .vertical, spacing: 8, align: .centerX)
            box.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 16, right: 24)
            contentView = box
        } else if folderStack.viewMode == .list {
            let rows: [NSView] = entries.map { fileURL in
                let btn = BarButton(title: "  " + fileURL.lastPathComponent, target: self, action: #selector(openStackFile(_:)))
                btn.stackFileURL = fileURL
                btn.isBordered = false
                btn.image = NSWorkspace.shared.icon(forFile: fileURL.path)
                btn.image?.size = NSSize(width: 18, height: 18)
                btn.imagePosition = .imageLeading
                btn.alignment = .left
                btn.font = .systemFont(ofSize: 12)
                btn.widthAnchor.constraint(equalToConstant: 240).isActive = true
                return btn
            }
            let listStack = stack(rows, .vertical, spacing: 4, align: .leading)
            listStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
            contentView = makeStackScrollView(documentContent: listStack,
                                              viewportSize: stackScrollViewportSize(entryCount: entries.count, viewMode: .list))
        } else {
            let cols = 4
            var gridRows: [NSView] = []
            for rowStart in stride(from: 0, to: entries.count, by: cols) {
                let slice = entries[rowStart..<min(rowStart + cols, entries.count)]
                let cells: [NSView] = slice.map { fileURL in
                    let iconBtn = BarButton(title: "", target: self, action: #selector(openStackFile(_:)))
                    iconBtn.stackFileURL = fileURL
                    iconBtn.isBordered = false
                    iconBtn.image = NSWorkspace.shared.icon(forFile: fileURL.path)
                    iconBtn.imagePosition = .imageOnly
                    iconBtn.imageScaling = .scaleProportionallyUpOrDown
                    iconBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
                    iconBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
                    let nameLbl = NSTextField(labelWithString: fileURL.lastPathComponent)
                    nameLbl.font = .systemFont(ofSize: 10)
                    nameLbl.lineBreakMode = .byTruncatingMiddle
                    nameLbl.alignment = .center
                    nameLbl.maximumNumberOfLines = 2
                    nameLbl.widthAnchor.constraint(equalToConstant: 68).isActive = true
                    return stack([iconBtn, nameLbl], .vertical, spacing: 3, align: .centerX)
                }
                gridRows.append(stack(cells, .horizontal, spacing: 8, align: .top))
            }
            let gridStack = stack(gridRows, .vertical, spacing: 10, align: .leading)
            gridStack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
            contentView = makeStackScrollView(documentContent: gridStack,
                                              viewportSize: stackScrollViewportSize(entryCount: entries.count, viewMode: .grid))
        }
        let openInFinderBtn = NSButton(title: "Finder 에서 열기", target: self, action: #selector(openStackFolderInFinderFromButton(_:)))
        openInFinderBtn.tag = idx
        openInFinderBtn.bezelStyle = .rounded
        openInFinderBtn.controlSize = .small
        let footer = stack([openInFinderBtn], .horizontal, spacing: 0, align: .centerY)
        footer.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 8, right: 10)
        let root = stack([contentView, footer], .vertical, spacing: 4, align: .centerX)
        vc.view = root
        pop.contentViewController = vc
        let edge: NSRectEdge = switch config.appearance.position {
        case .bottom: .maxY
        case .top: .minY
        case .left: .maxX
        case .right: .minX
        }
        pop.appearance = NSApp.effectiveAppearance
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: edge)
        stackPopover = pop
    }

    @objc func openStackFile(_ sender: BarButton) {
        stackPopover?.performClose(nil)
        stackPopover = nil
        guard let url = sender.stackFileURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func openStackFolderInFinderFromButton(_ sender: NSButton) {
        stackPopover?.performClose(nil)
        stackPopover = nil
        guard config.stacks.indices.contains(sender.tag) else { return }
        NSWorkspace.shared.open(config.stacks[sender.tag].expandedURL)
    }

    func editStacks(_ transform: @escaping ([FolderStack]) -> [FolderStack]) {
        guard configError == nil else { return }
        do {
            let updated = try Config.update(at: configURL, fallback: config, .stacks(transform))
            config.stacks = updated.stacks
            lastError = nil
            refreshStacksPlate()
            positionAuxiliaryPlates()
            layoutBar()
            refreshSettingsWindowIfOpen()
        } catch {
            reportError("폴더 스택 저장 실패", error)
        }
    }

    @objc func addFolderStack() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        openPanel.prompt = "Dock 에 추가"
        NSApp.activate(ignoringOtherApps: true)
        guard openPanel.runModal() == .OK, let url = openPanel.url else { return }
        let path = url.path
        editStacks { current in
            if current.contains(where: { $0.expandedURL.path == path }) { return current }
            return current + [FolderStack(path: path)]
        }
    }

    @objc func setStackSortBy(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? [String], payload.count == 2,
              let idx = Int(payload[0]), let sort = StackSortBy(rawValue: payload[1]) else { return }
        editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next[idx].sortBy = sort
            return next
        }
    }

    @objc func setStackViewMode(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? [String], payload.count == 2,
              let idx = Int(payload[0]), let mode = StackViewMode(rawValue: payload[1]) else { return }
        editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next[idx].viewMode = mode
            return next
        }
    }

    @objc func openStackInFinder(_ sender: NSMenuItem) {
        guard let idx = sender.representedObject as? Int, config.stacks.indices.contains(idx) else { return }
        NSWorkspace.shared.open(config.stacks[idx].expandedURL)
    }

    @objc func removeFolderStack(_ sender: NSMenuItem) {
        guard let idx = sender.representedObject as? Int else { return }
        editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next.remove(at: idx)
            return next
        }
    }

    // MARK: 자동 가리기 · 확대

    func installPointerMonitors() {
        if let pointerGlobalMonitor { NSEvent.removeMonitor(pointerGlobalMonitor) }
        if let pointerLocalMonitor { NSEvent.removeMonitor(pointerLocalMonitor) }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        pointerGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            let pt = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handlePointerMoved(at: pt)
            }
        }
        pointerLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let pt = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handlePointerMoved(at: pt)
            }
            return event
        }
    }

    func syncEdgeSensorPanel() {
        guard config.appearance.hideMode != .never, isBarAutoHidden, let screen = NSScreen.screens.first else {
            if edgeSensorPanel.isVisible {
                edgeSensorPanel.orderOut(nil)
            }
            return
        }
        let strip = autoHideEdgeStripFrame(
            screen: screen.frame,
            position: config.appearance.position,
            thickness: autoHideTriggerThickness
        )
        if edgeSensorPanel.frame != strip {
            edgeSensorPanel.setFrame(strip, display: false)
        }
        if !edgeSensorPanel.isVisible {
            edgeSensorPanel.orderFrontRegardless()
        }
    }

    func makeAutoHideContext(at screenPoint: NSPoint, screen: NSScreen) -> AutoHideContext {
        let barRect = visibleBarFrame.size == .zero ? panel.frame : visibleBarFrame
        var popups: [CGRect] = []
        if let balloon = nameBalloonPanel, balloon.isVisible {
            popups.append(balloon.frame)
        }
        if let fp = folderPanel, fp.isVisible {
            popups.append(fp.frame)
        }
        if let stackWin = stackPopover?.contentViewController?.view.window, stackPopover?.isShown == true {
            popups.append(stackWin.frame)
        }
        if let usageWin = popover.contentViewController?.view.window, popover.isShown {
            popups.append(usageWin.frame)
        }
        let modalOpen = !openMenus.isEmpty
            || folderPanel != nil
            || popover.isShown
            || (stackPopover?.isShown ?? false)
            || appDrawer.isOpen
        return AutoHideContext(
            hideMode: config.appearance.hideMode,
            hasOverlappingWindow: smartHideOverlaps,
            isCurrentlyHidden: isBarAutoHidden,
            pointer: screenPoint,
            screen: screen.frame,
            position: config.appearance.position,
            visibleBarFrame: barRect,
            popupFrames: popups,
            hasOpenPopup: modalOpen,
            isDragging: isDragging || isExternalDragging
        )
    }

    func setBarAutoHidden(_ hidden: Bool) {
        guard isBarAutoHidden != hidden else { return }
        isBarAutoHidden = hidden
        syncSmartHideTimer(evaluateImmediately: false)
        autoHideTransitionToken += 1
        let token = autoHideTransitionToken
        panel.alphaValue = 1.0  // 불투명도 변화 없이 위치만 슬라이드

        if hidden {
            hideNameBalloon()
            resetMagnification()
            resetHybridResourceReveal(animated: false)
            panel.ignoresMouseEvents = true
            syncEdgeSensorPanel()
            let dur = currentMotion.autoHideHideDuration
            performLayoutBar(animatedDuration: dur, timingFunction: autoHideEaseIn) { [weak self] in
                guard let self, self.autoHideTransitionToken == token, self.isBarAutoHidden else { return }
                self.panel.orderOut(nil)
                self.syncEdgeSensorPanel()
            }
        } else {
            syncEdgeSensorPanel()
            let dur = currentMotion.autoHideShowDuration
            if !panel.isVisible, let screen = NSScreen.screens.first {
                let baseSize = visibleBarFrame.size == .zero ? bar.fittingSize : visibleBarFrame.size
                let visOrigin = visibleBarFrame.size == .zero
                    ? barOrigin(size: baseSize, screen: screen.frame, visible: screen.visibleFrame,
                                dock: readSystemDock(), replaceSystemDock: config.replaceSystemDock,
                                position: config.appearance.position)
                    : visibleBarFrame.origin
                let startOrigin = hiddenBarOrigin(visibleOrigin: visOrigin, size: baseSize,
                                                  screen: screen.frame, position: config.appearance.position)
                panel.setFrame(NSRect(origin: startOrigin, size: baseSize), display: false)
            }
            panel.alphaValue = 1.0
            panel.ignoresMouseEvents = (ProcessInfo.processInfo.environment["SNIKT_TEST_HOVER_APP_ID"] != nil)
            panel.orderFrontRegardless()
            performLayoutBar(animatedDuration: dur, timingFunction: autoHideEaseOut)
            // 자동 가리기에서 복귀 시 숨어 있던 구간을 평균내지 않도록 기준을 초기화하고 즉시 재수집 + 1.6초 뒤 CPU 차분 확정.
            let sampler = resourceSampler
            resourceQueue.async { sampler.resetBaseline() }
            pollAppResources(force: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + resourceFollowUpDelay) { [weak self] in
                self?.refreshAppResources()
            }
        }
    }

    func evaluateAutoHide(at screenPoint: NSPoint) {
        guard NSScreen.screens.first != nil else { return }
        var initialPoint: NSPoint? = screenPoint
        autoHideTimers.evaluate(
            contextProvider: { [weak self] in
                guard let self, let scr = NSScreen.screens.first else { return nil }
                let pt = initialPoint ?? self.currentPointerLocation()
                initialPoint = nil
                return self.makeAutoHideContext(at: pt, screen: scr)
            },
            setHidden: { [weak self] hidden in
                self?.setBarAutoHidden(hidden)
            }
        )
    }

    func querySmartHideOverlap(screen: NSScreen) -> Bool {
        let rawDockRect = visibleBarFrame.size == .zero ? panel.frame : visibleBarFrame
        let dockRect = smartHideDockRect(visibleBarFrame: rawDockRect, headroom: bar.edgeInsets)
        guard dockRect.width > 0, dockRect.height > 0 else { return false }
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        var appHiddenByPID: [pid_t: Bool] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            appHiddenByPID[app.processIdentifier] = app.isHidden
        }
        let primaryHeight = screen.frame.height
        let windows: [SmartHideWindowInfo] = rawList.compactMap { dict in
            guard let pidNum = dict[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNum = dict[kCGWindowLayer as String] as? NSNumber,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            let pid = pid_t(pidNum.int32Value)
            let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            let isRegular = appHiddenByPID[pid] != nil
            let isHidden = appHiddenByPID[pid] ?? false
            return SmartHideWindowInfo(
                bounds: quartzRectToAppKit(cgRect, primaryScreenHeight: primaryHeight),
                layer: layerNum.intValue,
                ownerPID: pid,
                isMinimized: false,
                isHiddenApp: isHidden,
                isRegularApp: isRegular,
                isOnScreen: isOnScreen
            )
        }
        return smartHideHasOverlappingWindow(
            windows: windows,
            dockFrame: dockRect,
            screen: screen.frame,
            sniktPID: ProcessInfo.processInfo.processIdentifier
        )
    }

    func pollAutoHideTick() {
        switch config.appearance.hideMode {
        case .never:
            smartHideOverlaps = false
        case .smart:
            refreshSmartHideOverlapAndEvaluate()
        case .always:
            smartHideOverlaps = false
            guard !isBarAutoHidden else { return }
            evaluateAutoHide(at: currentPointerLocation())
        }
    }

    func refreshSmartHideOverlapAndEvaluate() {
        guard config.appearance.hideMode == .smart, let screen = NSScreen.screens.first else { return }
        smartHideOverlaps = querySmartHideOverlap(screen: screen)
        evaluateAutoHide(at: currentPointerLocation())
    }

    func syncSmartHideTimer(evaluateImmediately: Bool = true) {
        if config.appearance.hideMode != .smart {
            smartHideOverlaps = false
        }
        autoHideTimers.syncPollTimer(
            hideMode: config.appearance.hideMode,
            isCurrentlyHidden: isBarAutoHidden
        ) { [weak self] in
            self?.pollAutoHideTick()
        }
        if evaluateImmediately && config.appearance.hideMode == .smart {
            refreshSmartHideOverlapAndEvaluate()
        }
    }

    // MARK: 로그인 시 자동 시작 (SMAppService.mainApp)

    private var startAtLoginAttemptedKey: String { startAtLoginAttemptedDefaultsKey }

    var canManageCurrentStartAtLogin: Bool {
        canManageStartAtLogin(bundlePath: Bundle.main.bundlePath, env: ProcessInfo.processInfo.environment)
    }

    func setStartAtLoginError(_ message: String?) {
        let normalized = (message?.isEmpty == true) ? nil : message
        startAtLoginLastError = normalized
        savePersistedStartAtLoginError(normalized, defaults: .standard)
    }

    func currentStartAtLoginStatus() -> StartAtLoginStatus {
        guard canManageCurrentStartAtLogin else { return .notRegistered }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .notRegistered: return .notRegistered
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .notRegistered
        }
    }

    func syncStartAtLogin() {
        let canManage = canManageCurrentStartAtLogin
        guard canManage else { return }
        if startAtLoginLastError == nil {
            startAtLoginLastError = loadPersistedStartAtLoginError(defaults: .standard)
        }
        let status = currentStartAtLoginStatus()
        if status == .enabled {
            UserDefaults.standard.set(true, forKey: startAtLoginAttemptedKey)
            setStartAtLoginError(nil)
        } else if status == .requiresApproval {
            UserDefaults.standard.set(true, forKey: startAtLoginAttemptedKey)
        }
        let attempted = UserDefaults.standard.bool(forKey: startAtLoginAttemptedKey)
        let action = evaluateStartAtLoginSync(
            canManage: canManage,
            configEnabled: config.startAtLogin,
            status: status,
            alreadyAttempted: attempted
        )
        switch action {
        case .noOp:
            break
        case .register:
            UserDefaults.standard.set(true, forKey: startAtLoginAttemptedKey)
            do {
                try SMAppService.mainApp.register()
                setStartAtLoginError(nil)
            } catch {
                setStartAtLoginError(error.localizedDescription)
            }
        case .unregister:
            do {
                try SMAppService.mainApp.unregister()
                setStartAtLoginError(nil)
            } catch {
                setStartAtLoginError(error.localizedDescription)
            }
        }
        refreshSettingsWindowIfOpen()
    }

    @objc func toggleStartAtLogin() {
        guard canManageCurrentStartAtLogin else { return }
        let status = currentStartAtLoginStatus()
        if status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        let snapshot = config
        let enable = (status != .enabled)
        UserDefaults.standard.set(true, forKey: startAtLoginAttemptedKey)
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            setStartAtLoginError(nil)
            config.startAtLogin = enable
            do {
                config = try Config.update(at: configURL, fallback: snapshot, .startAtLogin(enable))
            } catch {
                reportError("로그인 자동 시작 설정 저장 실패", error)
            }
        } catch {
            setStartAtLoginError(error.localizedDescription)
        }
        refreshSettingsWindowIfOpen()
    }

    // MARK: 다운로드 폴더 진행 표시

    func syncDownloadMonitoring() {
        guard let btn = downloadsStackButton, let url = btn.url, !downloadMonitorPermissionDenied else {
            stopDownloadMonitoring()
            return
        }
        if monitoredDownloadsURL != url {
            stopDownloadMonitoring()
            startDownloadMonitoring(for: url)
        } else {
            btn.setDownloadProgress(downloadIndicatorState, reduceMotion: currentMotion.reduceMotion)
        }
    }

    func startDownloadMonitoring(for url: URL) {
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            cachedDownloadsTempFileCount = names.filter(isIncompleteDownloadFilename).count
        } catch let err as NSError where err.code == NSFileReadNoPermissionError || err.code == Int(EACCES) || err.code == Int(EPERM) {
            downloadMonitorPermissionDenied = true
            downloadIndicatorState = .idle
            downloadsStackButton?.setDownloadProgress(.idle, reduceMotion: currentMotion.reduceMotion)
            return
        } catch {
            return
        }
        monitoredDownloadsURL = url
        downloadProgressSubscriber = Progress.addSubscriber(forFileURL: url) { [weak self] progress in
            let box = UncheckedBox(progress)
            let key = ObjectIdentifier(progress)
            Task { @MainActor [weak self] in
                guard let self, self.monitoredDownloadsURL == url else { return }
                let p = box.value
                let obs: [NSKeyValueObservation] = [
                    p.observe(\.completedUnitCount) { [weak self] _, _ in
                        Task { @MainActor [weak self] in self?.recomputeDownloadProgress(rescanTempFiles: false) }
                    },
                    p.observe(\.totalUnitCount) { [weak self] _, _ in
                        Task { @MainActor [weak self] in self?.recomputeDownloadProgress(rescanTempFiles: false) }
                    },
                    p.observe(\.isIndeterminate) { [weak self] _, _ in
                        Task { @MainActor [weak self] in self?.recomputeDownloadProgress(rescanTempFiles: false) }
                    },
                    p.observe(\.fractionCompleted) { [weak self] _, _ in
                        Task { @MainActor [weak self] in self?.recomputeDownloadProgress(rescanTempFiles: false) }
                    },
                ]
                self.trackedDownloadProgresses[key] = (progress: p, observations: obs)
                self.recomputeDownloadProgress(rescanTempFiles: false)
            }
            return { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let removed = self.trackedDownloadProgresses.removeValue(forKey: key) {
                        self.downloadCancelTracker.recordItemFinished(wasCancelled: removed.progress.isCancelled)
                    }
                    self.recomputeDownloadProgress(rescanTempFiles: false)
                }
            }
        }
        let fd = open(url.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.recomputeDownloadProgress(rescanTempFiles: true)
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            downloadsDirWatchSource = source
        }
        recomputeDownloadProgress(rescanTempFiles: false)
    }

    func stopDownloadMonitoring() {
        if let sub = downloadProgressSubscriber {
            Progress.removeSubscriber(sub)
            downloadProgressSubscriber = nil
        }
        trackedDownloadProgresses.removeAll()
        downloadsDirWatchSource?.cancel()
        downloadsDirWatchSource = nil
        monitoredDownloadsURL = nil
        cachedDownloadsTempFileCount = 0
        downloadCancelTracker.reset()
        downloadIndicatorState = .idle
        downloadsStackButton?.setDownloadProgress(.idle, reduceMotion: currentMotion.reduceMotion)
    }

    func recomputeDownloadProgress(rescanTempFiles: Bool) {
        guard let url = monitoredDownloadsURL, !downloadMonitorPermissionDenied else { return }
        if rescanTempFiles {
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
                cachedDownloadsTempFileCount = names.filter(isIncompleteDownloadFilename).count
            } catch let err as NSError where err.code == NSFileReadNoPermissionError || err.code == Int(EACCES) || err.code == Int(EPERM) {
                downloadMonitorPermissionDenied = true
                stopDownloadMonitoring()
                return
            } catch {
                cachedDownloadsTempFileCount = 0
            }
        }
        let samples = trackedDownloadProgresses.values.map { entry in
            DownloadProgressSample(
                completedUnitCount: entry.progress.completedUnitCount,
                totalUnitCount: entry.progress.totalUnitCount,
                isIndeterminate: entry.progress.isIndeterminate
            )
        }
        let next = aggregateDownloadProgress(published: samples, tempFileCount: cachedDownloadsTempFileCount)
        let prev = downloadIndicatorState
        downloadIndicatorState = next
        downloadsStackButton?.setDownloadProgress(next, reduceMotion: currentMotion.reduceMotion)
        let cancelled = downloadCancelTracker.consumeCancelledForTransition(to: next)
        if shouldBounceOnDownloadTransition(from: prev, to: next, reduceMotion: currentMotion.reduceMotion, wasCancelled: cancelled),
           let btn = downloadsStackButton {
            playLaunchBounce(on: btn, alreadyRunning: true)
        }
    }

    func handlePointerMoved(at screenPoint: NSPoint) {
        evaluateAutoHide(at: screenPoint)

        let barRect = visibleBarFrame.size == .zero ? panel.frame : visibleBarFrame
        let pointerOverBar = !isDragging && !isExternalDragging && !isBarAutoHidden
            && barRect.insetBy(dx: -12, dy: -12).contains(screenPoint)
        if config.appearance.magnification && !currentMotion.reduceMotion && pointerOverBar {
            applyMagnification(at: screenPoint)
        } else if isMagnified {
            resetMagnification()
        }
        if resourceStyle == .hybrid && pointerOverBar {
            updateHybridResourceReveal(at: screenPoint)
        } else if isHybridRevealingNumbers {
            resetHybridResourceReveal(animated: !currentMotion.reduceMotion)
        }
    }

    func orderedVisibleTileButtons() -> [BarButton] {
        var result: [BarButton] = []
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews where !view.isHidden {
                if let btn = tileButton(for: view), btn.window === panel {
                    result.append(btn)
                }
            }
        }
        return result
    }

    func updateHybridResourceReveal(at screenPoint: NSPoint) {
        let isVertical = config.appearance.position.isVertical
        let buttons = orderedVisibleTileButtons()
        let centers: [CGFloat] = buttons.map { btn in
            let rect = panel.convertToScreen(btn.convert(btn.bounds, to: nil))
            return isVertical ? rect.midY : rect.midX
        }
        let coord = isVertical ? screenPoint.y : screenPoint.x
        let maxSnap = max(48, currentIconWidth() * 1.15)
        let revealed = hybridNumberRevealedIndices(pointerCoordinate: coord, tileCenters: centers, maxSnapDistance: maxSnap)
        let animate = !currentMotion.reduceMotion
        var anyShowing = false
        for (idx, btn) in buttons.enumerated() {
            let show = revealed.contains(idx)
            btn.resourceView?.setHybridShowingNumber(show, animated: animate)
            if show && btn.resourceView != nil { anyShowing = true }
        }
        isHybridRevealingNumbers = anyShowing || !revealed.isEmpty
    }

    func resetHybridResourceReveal(animated: Bool) {
        for btn in orderedVisibleTileButtons() {
            btn.resourceView?.setHybridShowingNumber(false, animated: animated)
        }
        isHybridRevealingNumbers = false
    }

    func applyMagnification(at screenPoint: NSPoint) {
        let isVertical = config.appearance.position.isVertical
        let radius = max(72, currentIconWidth() * 2.2)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                guard let btn = tileButton(for: view), btn.window === panel else { continue }
                btn.wantsLayer = true
                guard let layer = btn.layer else { continue }
                let rect = panel.convertToScreen(btn.convert(btn.bounds, to: nil))
                let dist = isVertical ? (screenPoint.y - rect.midY) : (screenPoint.x - rect.midX)
                let baseScale = magnifiedScale(distance: dist, radius: radius, maxScale: 1.45)
                let scale = effectiveMagnificationScale(baseScale: baseScale, isBouncing: isButtonBouncing(btn))
                let cx = btn.bounds.midX
                let cy: CGFloat = 0
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, cx, cy, 0)
                t = CATransform3DScale(t, scale, scale, 1)
                t = CATransform3DTranslate(t, -cx, -cy, 0)
                layer.transform = t
            }
        }
        CATransaction.commit()
        isMagnified = true
    }

    func resetMagnification() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(currentMotion.reduceMotion ? 0 : 0.14)
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                if let btn = tileButton(for: view), let layer = btn.layer {
                    layer.transform = CATransform3DIdentity
                }
            }
        }
        CATransaction.commit()
        isMagnified = false
    }

    @objc func changeHideMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let nextMode = DockHideMode(rawValue: raw),
              nextMode != config.appearance.hideMode else { return }
        let snapshot = config
        config.appearance.hideMode = nextMode
        commitAppearance({ var a = $0; a.hideMode = nextMode; return a }, fallback: snapshot)
        openMenus.removeAll()
        syncSmartHideTimer()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.evaluateAutoHide(at: self.currentPointerLocation())
        }
    }

    @objc func toggleMagnification() {
        let snapshot = config
        let nextVal = !config.appearance.magnification
        config.appearance.magnification = nextVal
        if !nextVal { resetMagnification() }
        commitAppearance({ var a = $0; a.magnification = nextVal; return a }, fallback: snapshot)
    }

    // MARK: 열린 창 · 최소화 창 · 알림 배지 (손쉬운 사용 권한이 있을 때 백그라운드 조회)

    func focusAXWindow(_ handle: AXWindowHandle) {
        let snap = handle.snapshot
        axQueue.async { [weak self] in
            raiseAXWindowOffMain(snapshot: snap)
            DispatchQueue.main.async {
                if let app = NSRunningApplication(processIdentifier: snap.pid) {
                    if app.isHidden { app.unhide() }
                    app.activate(options: [.activateAllWindows])
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self?.refreshMinimizedWindows()
                }
            }
        }
    }

    @objc func selectContextWindow(_ sender: NSMenuItem) {
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        guard let handle = sender.representedObject as? AXWindowHandle else { return }
        focusAXWindow(handle)
    }

    @objc func restoreMinimizedWindow(_ sender: BarButton) {
        hideNameBalloon()
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        guard let handle = sender.axWindow else { return }
        focusAXWindow(handle)
    }

    func makeMinimizedTileIcon(appIcon: NSImage?) -> NSImage {
        NSImage(size: NSSize(width: 96, height: 96), flipped: true) { rect in
            let card = rect.insetBy(dx: 8, dy: 12)
            let path = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 2
            path.stroke()
            if let appIcon {
                appIcon.draw(in: NSRect(x: 42, y: 42, width: 44, height: 44), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
            return true
        }
    }

    func badgeText(for appID: String, displayName: String?) -> String? {
        if let byID = cachedBadgesByBundleID[appID] { return byID }
        if let displayName, let byTitle = cachedBadgesByTitle[displayName] { return byTitle }
        return nil
    }

    func applyBadgesToVisibleTiles() {
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                guard let btn = tileButton(for: view), !btn.appID.isEmpty else { continue }
                btn.setBadgeText(badgeText(for: btn.appID, displayName: btn.hoverTitle))
            }
        }
    }

    @objc func refreshMinimizedWindows() {
        guard !isDragging, !isExternalDragging else { return }
        guard isAccessibilityTrusted() else {
            cachedWindowsByPID = [:]
            if !cachedBadgesByBundleID.isEmpty || !cachedBadgesByTitle.isEmpty {
                cachedBadgesByBundleID = [:]
                cachedBadgesByTitle = [:]
                applyBadgesToVisibleTiles()
            }
            if minimizedPlate != nil {
                applyMinimizedSnapshots([])
            }
            return
        }
        guard !axPollInFlight else { return }
        axPollInFlight = true
        let apps: [(pid: pid_t, appID: String, appName: String)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular && !app.isTerminated else { return nil }
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            return (app.processIdentifier, id, app.localizedName ?? id)
        }
        let dockPID = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.dock" && !$0.isTerminated }?.processIdentifier
        axQueue.async { [weak self] in
            let snap = fetchAXPollSnapshot(apps: apps, dockPID: dockPID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.axPollInFlight = false
                self.cachedWindowsByPID = snap.windowsByPID
                if snap.badgesByBundleID != self.cachedBadgesByBundleID || snap.badgesByTitle != self.cachedBadgesByTitle {
                    self.cachedBadgesByBundleID = snap.badgesByBundleID
                    self.cachedBadgesByTitle = snap.badgesByTitle
                    self.applyBadgesToVisibleTiles()
                }
                if !self.isDragging && !self.isExternalDragging {
                    self.applyMinimizedSnapshots(snap.minimized)
                }
            }
        }
    }

    func applyMinimizedSnapshots(_ minimized: [AXWindowSnapshot]) {
        let sig = minimized.map { "\($0.pid):\($0.windowIndex):\($0.title)" }
        guard sig != minimizedSignature else { return }
        minimizedSignature = sig

        if let existing = minimizedPlate {
            bar.removeArrangedSubview(existing)
            existing.removeFromSuperview()
            minimizedPlate = nil
        }
        if !minimized.isEmpty {
            let position = config.appearance.position
            let tiles: [NSView] = minimized.map { snap in
                let handle = AXWindowHandle(snapshot: snap)
                let running = NSRunningApplication(processIdentifier: snap.pid)
                let icon = running?.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? running?.icon
                let button = BarButton(title: "", target: self, action: #selector(restoreMinimizedWindow(_:)))
                button.axWindow = handle
                button.isBordered = false
                button.image = makeMinimizedTileIcon(appIcon: icon)
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyUpOrDown
                let labelTitle = snap.title.isEmpty ? snap.appName : "\(snap.appName) — \(snap.title)"
                button.hoverTitle = labelTitle
                button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
                button.setAccessibilityLabel("최소화된 창: \(labelTitle)")
                let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
                iconWidths.add(width)
                width.isActive = true
                button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
                return makeTileContainer(button: button, running: false, position: position)
            }
            let row = stack(tiles, position.isVertical ? .vertical : .horizontal, spacing: 6,
                            align: position.isVertical ? .centerX : .centerY)
            let plate = BlockPlateView(content: row, isVertical: position.isVertical, opacity: config.appearance.opacity, resourceStyle: resourceStyle)
            minimizedPlate = plate
            positionAuxiliaryPlates()
        }
        layoutBar()
    }

    func makeAppDrawerIcon() -> NSImage {
        NSImage(size: NSSize(width: 96, height: 96), flipped: true) { rect in
            let box = rect.insetBy(dx: 6, dy: 6)
            let tilePath = NSBezierPath(roundedRect: box, xRadius: 20, yRadius: 20)
            let topColor = NSColor(calibratedRed: 0.24, green: 0.42, blue: 0.86, alpha: 0.96)
            let bottomColor = NSColor(calibratedRed: 0.14, green: 0.22, blue: 0.56, alpha: 0.96)
            if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
                gradient.draw(in: tilePath, angle: 90)
            } else {
                topColor.setFill()
                tilePath.fill()
            }
            NSColor.white.withAlphaComponent(0.26).setStroke()
            tilePath.lineWidth = 1.5
            tilePath.stroke()

            let pad: CGFloat = 22
            let gap: CGFloat = 7
            let cell = (rect.width - pad * 2 - gap * 2) / 3
            let palette: [NSColor] = [
                NSColor.white.withAlphaComponent(0.95),
                NSColor(calibratedRed: 0.72, green: 0.90, blue: 1.0, alpha: 0.95),
                NSColor(calibratedRed: 0.80, green: 0.82, blue: 1.0, alpha: 0.95),
            ]
            for row in 0..<3 {
                for col in 0..<3 {
                    let dotRect = NSRect(
                        x: pad + CGFloat(col) * (cell + gap),
                        y: pad + CGFloat(row) * (cell + gap),
                        width: cell,
                        height: cell
                    )
                    palette[(row + col) % palette.count].setFill()
                    NSBezierPath(roundedRect: dotRect, xRadius: 4, yRadius: 4).fill()
                }
            }
            return true
        }
    }

    func drawerTile(position: DockPosition) -> NSView {
        let button = BarButton(title: "", target: self, action: #selector(toggleAppDrawer))
        button.isBordered = false
        button.image = makeAppDrawerIcon()
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.hoverTitle = "앱 서랍"
        button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
        button.menu = menu
        button.setAccessibilityLabel("앱 서랍")
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
        drawerBarButton = button

        let tileView = makeTileContainer(button: button, running: false, position: position)
        button.tileView = tileView
        return tileView
    }

    @objc func toggleAppDrawer() {
        if popover.isShown { popover.performClose(nil) }
        closeExpandedFolder(animate: false)
        appDrawer.toggle()
    }

    func pinAppFromDrawer(_ bundleID: String) {
        guard configError == nil, canPinApp(bundleID) else { return }
        editBlocks { pinApp(bundleID, into: $0) }
    }

    func findBarButtonForApp(_ bundleID: String) -> BarButton? {
        for plate in blockPlates() {
            for tile in plate.contentStack.arrangedSubviews {
                if let btn = tileButton(for: tile), btn.appID == bundleID {
                    return btn
                }
            }
        }
        return nil
    }

    func findFolderButtonContainingApp(_ bundleID: String) -> BarButton? {
        var matchingLocations: [(blockIndex: Int, itemIndex: Int)] = []
        for (blockIdx, block) in config.blocks.enumerated() where block.type == .apps {
            for (itemIdx, item) in (block.apps ?? []).enumerated() {
                if case .folder(let folder) = item, folder.apps.contains(bundleID) {
                    matchingLocations.append((blockIdx, itemIdx))
                }
            }
        }
        guard !matchingLocations.isEmpty else { return nil }
        for plate in blockPlates() {
            for tile in plate.contentStack.arrangedSubviews {
                if let btn = tileButton(for: tile), let loc = btn.folderLocation,
                   matchingLocations.contains(where: { $0.blockIndex == loc.blockIndex && $0.itemIndex == loc.itemIndex }) {
                    return btn
                }
            }
        }
        return nil
    }

    func findBounceTargetButton(for appID: String, fallbackToDrawer: Bool) -> BarButton? {
        if let appBtn = findBarButtonForApp(appID) { return appBtn }
        if let folderBtn = findFolderButtonContainingApp(appID) { return folderBtn }
        if fallbackToDrawer, let drawerBtn = drawerBarButton, drawerBtn.superview != nil {
            return drawerBtn
        }
        return nil
    }

    func launchAppFromDrawer(bundleID: String, url: URL) {
        let wasRunning = isAppCurrentlyRunning(bundleID)
        appDrawer.close(animate: true)
        let directBtn = findBarButtonForApp(bundleID) ?? findFolderButtonContainingApp(bundleID)
        if let barBtn = directBtn ?? drawerBarButton {
            playLaunchBounce(on: barBtn, alreadyRunning: wasRunning, appID: bundleID, fallbackToDrawer: directBtn == nil)
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error {
                NSLog("앱을 열지 못함: %@", error.localizedDescription)
                DispatchQueue.main.async { self?.stopLaunchBounce(for: bundleID, immediate: true) }
            }
        }
    }

    /// 블록은 모두 같은 두께·같은 모양의 판이다.
    /// 고정 앱(apps) 판은 항상 [앱 서랍] → 고정 앱들 → [휴지통] 순서로 배치한다.
    func blockView(_ block: ShownBlock, running: [String: NSRunningApplication], position: DockPosition) -> NSView {
        let isVertical = position.isVertical
        var views: [NSView] = switch block.type {
        case .usage: [usageButton]
        case .trash: []
        case .apps:
            appsPlateEntries(for: block.items).map { entry in
                switch entry {
                case .drawer:
                    drawerTile(position: position)
                case .pinned(.app(let appEntry)):
                    tile(appEntry, app: running[appEntry.id], pinnedBlockIndex: block.blockIndex, position: position)
                case .pinned(.folder(let folder)):
                    folderTile(folder, blockIndex: block.blockIndex ?? 0, running: running, position: position)
                case .trash:
                    trashTile(position: position)
                }
            }
        case .running:
            block.apps.map { tile($0, app: running[$0.id], pinnedBlockIndex: nil, position: position) }
        }
        if let title = block.title {
            let field = label(title, size: 11, weight: .semibold, color: BarContrastStyle.primaryTextColor)
            field.lineBreakMode = .byTruncatingTail
            let maxW = field.widthAnchor.constraint(lessThanOrEqualToConstant: isVertical ? 48 : 116)
            if isVertical { usageWrapConstraints.add(maxW) }
            maxW.isActive = true
            views.insert(wrapWithContrastBacking(field, cornerRadius: 6, x: 6, y: 2), at: 0)
        }
        let row = stack(views, isVertical ? .vertical : .horizontal, spacing: 6, align: isVertical ? .centerX : .centerY)
        let plate = BlockPlateView(content: row, isVertical: isVertical,
                                   opacity: config.appearance.opacity,
                                   resourceStyle: resourceStyle)
        plate.menu = block.type == .usage ? usageMenu : menu
        return plate
    }

    func makeTileContainer(button: BarButton, running: Bool, position: DockPosition, showResources: Bool = false) -> NSStackView {
        let built = buildTileContainerView(
            button: button,
            running: running,
            position: position,
            iconSize: config.appearance.iconSize,
            showResources: showResources,
            usage: cachedAppResources[button.appID],
            resourceStyle: resourceStyle
        )
        button.resourceView = built.resourceView
        button.isRunningAppTile = running && showResources
        if let hCon = built.resourceSlotHeightConstraint {
            resourceSlotHeights.add(hCon)
        }
        return built.container
    }

    var trashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")
    }

    func trashIconImage(isFull: Bool) -> NSImage? {
        let file = isFull
            ? "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FullTrashIcon.icns"
            : "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns"
        return NSImage(contentsOfFile: file)
            ?? NSImage(systemSymbolName: isFull ? "trash.fill" : "trash", accessibilityDescription: "휴지통")
    }

    func updateTrashIcon() {
        trashButton?.image = trashIconImage(isFull: trashIsNonEmpty(at: trashURL))
    }

    func startWatchingTrash() {
        trashWatchSource?.cancel()
        trashWatchSource = nil
        let fd = open(trashURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            self?.updateTrashIcon()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        trashWatchSource = source
    }

    func trashTile(position: DockPosition) -> NSView {
        let button = BarButton(title: "", target: self, action: #selector(openTrash))
        button.isBordered = false
        button.image = trashIconImage(isFull: trashIsNonEmpty(at: trashURL))
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.hoverTitle = "휴지통"
        button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
        let trashMenu = TrashIconMenu()
        trashMenu.delegate = self
        button.menu = trashMenu
        button.setAccessibilityLabel("휴지통")
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
        trashButton = button
        let tileView = makeTileContainer(button: button, running: false, position: position)
        button.tileView = tileView
        return tileView
    }

    @objc func openTrash() {
        hideNameBalloon()
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        if let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            NSWorkspace.shared.open([trashURL], withApplicationAt: finderURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { NSLog("휴지통을 열지 못함: %@", error.localizedDescription) }
            }
        } else {
            NSWorkspace.shared.open(trashURL)
        }
    }

    @objc func emptyTrash() {
        hideNameBalloon()
        let state = trashState(at: trashURL)
        guard state != .empty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "휴지통을 비우시겠습니까?"
        alert.informativeText = "휴지통에 있는 항목이 영구적으로 삭제되며 되돌릴 수 없습니다."
        alert.addButton(withTitle: "휴지통 비우기")
        alert.addButton(withTitle: "취소")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let url = trashURL
        if state == .unreadable {
            DispatchQueue.global(qos: .utility).async {
                let result = Result {
                    try runCommand(["/usr/bin/osascript", "-e", #"tell application "Finder" to empty trash"#], timeout: 60)
                }
                DispatchQueue.main.async {
                    self.updateTrashIcon()
                    if case .failure(let error) = result {
                        self.reportError("Finder 로 휴지통 비우기 실패 (자동화 권한 확인 필요)", error)
                    }
                }
            }
        } else {
            DispatchQueue.global(qos: .utility).async {
                let errors = emptyDirectoryContents(at: url)
                DispatchQueue.main.async {
                    self.updateTrashIcon()
                    if let first = errors.first {
                        self.reportError("휴지통 일부 항목 삭제 실패 (\(errors.count)건)", first)
                    }
                }
            }
        }
    }

    // MARK: 이름 풍선

    func handleButtonHover(_ button: BarButton, entered: Bool) {
        guard ProcessInfo.processInfo.environment["SNIKT_TEST_HOVER_APP_ID"] == nil else { return }
        if entered {
            showNameBalloon(for: button)
        } else if hoveredBalloonButton === button {
            hideNameBalloon()
        }
    }

    func showNameBalloon(for button: BarButton) {
        guard !isDragging, !isExternalDragging, !appDrawer.isOpen,
              let title = button.hoverTitle, !title.isEmpty,
              let screen = NSScreen.screens.first,
              button.window === panel else { return }
        hoveredBalloonButton = button
        let balloon: NSPanel
        let textField: NSTextField
        if let existing = nameBalloonPanel, let lbl = nameBalloonLabel {
            balloon = existing
            textField = lbl
        } else {
            let lbl = label("", size: 12, weight: .medium)
            let plate = glassPlate(lbl, radius: 8, x: 10, y: 4)
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.appearance = NSAppearance(named: .darkAqua)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            p.contentView = plate
            nameBalloonPanel = p
            nameBalloonLabel = lbl
            balloon = p
            textField = lbl
        }
        textField.stringValue = formatTileBalloonTitle(
            baseTitle: title,
            isRunningApp: button.isRunningAppTile,
            style: resourceStyle,
            usage: button.appID.isEmpty ? nil : cachedAppResources[button.appID]
        )
        balloon.contentView?.layoutSubtreeIfNeeded()
        let size = balloon.contentView?.fittingSize ?? CGSize(width: 80, height: 24)
        let baseView: NSView = (config.appearance.position == .top) ? (button.tileView ?? button) : button
        var anchorRect = panel.convertToScreen(baseView.convert(baseView.bounds, to: nil))
        if config.appearance.magnification && !currentMotion.reduceMotion {
            let grow = button.bounds.width * 0.45
            anchorRect.size.height += grow
            anchorRect = anchorRect.insetBy(dx: -grow * 0.5, dy: 0)
        }
        let origin = nameBalloonOrigin(anchorRect: anchorRect, balloonSize: size, position: config.appearance.position, screen: screen.frame)
        balloon.setFrame(NSRect(origin: origin, size: size), display: true)
        balloon.orderFrontRegardless()
    }

    func hideNameBalloon() {
        hoveredBalloonButton = nil
        nameBalloonPanel?.orderOut(nil)
    }

    func makeFolderPreviewImage(previewAppIDs: [String], running: [String: NSRunningApplication]) -> NSImage {
        let icons: [NSImage] = previewAppIDs.prefix(4).map { id in
            let url = running[id]?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            return url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? running[id]?.icon ?? NSImage()
        }
        return NSImage(size: NSSize(width: 96, height: 96), flipped: true) { rect in
            let box = rect.insetBy(dx: 4, dy: 4)
            let bgPath = NSBezierPath(roundedRect: box, xRadius: 21, yRadius: 21)
            NSColor.labelColor.withAlphaComponent(0.11).setFill()
            bgPath.fill()
            NSColor.labelColor.withAlphaComponent(0.22).setStroke()
            bgPath.lineWidth = 1.5
            bgPath.stroke()

            let pad: CGFloat = 13
            let gap: CGFloat = 6
            let cell = (rect.width - pad * 2 - gap) / 2
            for (idx, icon) in icons.enumerated() {
                let col = CGFloat(idx % 2)
                let row = CGFloat(idx / 2)
                let target = NSRect(x: pad + col * (cell + gap),
                                    y: pad + row * (cell + gap),
                                    width: cell, height: cell)
                icon.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
            return true
        }
    }

    func folderTile(_ folder: ShownFolder, blockIndex: Int, running: [String: NSRunningApplication], position: DockPosition) -> NSView {
        let loc = FolderLocation(blockIndex: blockIndex, itemIndex: folder.itemIndex, firstAppID: folder.firstConfigAppID)
        let button = BarButton(title: "", target: self, action: nil)
        button.pinnedBlockIndex = blockIndex
        button.folderLocation = loc
        button.isBordered = false
        button.image = makeFolderPreviewImage(previewAppIDs: folder.previewApps, running: running)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.hoverTitle = folder.name
        button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
        let folderMenu = FolderIconMenu(location: loc)
        folderMenu.delegate = self
        button.menu = folderMenu
        button.onLeftMouseDown = { [weak self] btn, event in self?.handleFolderMouseDown(btn, event: event) }
        button.setAccessibilityLabel(folder.running ? "\(folder.name) 폴더, 실행 중" : "\(folder.name) 폴더")
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true

        let container = makeTileContainer(button: button, running: folder.running, position: position)
        button.tileView = container
        return container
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
        button.hoverTitle = name
        button.setBadgeText(badgeText(for: entry.id, displayName: name))
        button.onHoverChange = { [weak self] btn, entered in self?.handleButtonHover(btn, entered: entered) }
        let itemMenu = AppIconMenu(appID: entry.id, isPinned: pinnedBlockIndex != nil, pid: app?.processIdentifier)
        itemMenu.delegate = self
        button.menu = itemMenu
        button.onLeftMouseDown = { [weak self] btn, event in self?.handleAppMouseDown(btn, event: event) }
        button.setAccessibilityLabel(entry.running ? "\(name), 실행 중" : name)
        let width = button.widthAnchor.constraint(equalToConstant: config.appearance.iconSize)
        iconWidths.add(width)
        width.isActive = true
        button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true

        let container = makeTileContainer(button: button, running: entry.running, position: position, showResources: entry.running)
        button.tileView = container
        return container
    }

    // MARK: 아이콘 끌기·놓기·편집

    func currentIconWidth() -> CGFloat {
        iconWidths.allObjects.first(where: { ($0.firstItem as? NSView)?.window != nil })?.constant ?? config.appearance.iconSize
    }

    func tileButton(for view: NSView) -> BarButton? {
        (view as? NSStackView)?.arrangedSubviews.compactMap { $0 as? BarButton }.first
    }

    func tilePinnedTarget(for view: NSView) -> PinnedTarget? {
        tileButton(for: view)?.pinnedTarget
    }

    func appsDropAreas(excluding excludedTile: NSView? = nil) -> [AppsBlockDropArea] {
        let iconLen = currentIconWidth()
        return appsBlockRows.keys.sorted().compactMap { blockIndex in
            guard let entry = appsBlockRows[blockIndex], entry.glass.window != nil else { return nil }
            let glassRect = panel.convertToScreen(entry.glass.convert(entry.glass.bounds, to: nil))
            let start = entry.hasTitle ? 1 : 0
            let icons: [AppsBlockDropArea.IconSlot] = entry.row.arrangedSubviews.dropFirst(start).compactMap { view in
                guard view !== dropPlaceholder,
                      !retiringPlaceholders.contains(ObjectIdentifier(view)),
                      view !== excludedTile,
                      !view.isHidden,
                      let btn = tileButton(for: view), let target = btn.pinnedTarget else { return nil }
                let rect = panel.convertToScreen(btn.convert(btn.bounds, to: nil))
                let acceptsFolder: Bool = switch target {
                case .app(let id): canPutAppInFolder(id)
                case .folder: true
                }
                return AppsBlockDropArea.IconSlot(target: target, midX: rect.midX, midY: rect.midY,
                                                  length: iconLen, acceptsFolderDrop: acceptsFolder)
            }
            return AppsBlockDropArea(blockIndex: blockIndex, frame: glassRect, icons: icons)
        }
    }

    func setHighlightedDropTarget(blockIndex: Int, target: PinnedTarget) {
        let nextButton: BarButton? = appsBlockRows[blockIndex]?.row.arrangedSubviews.compactMap { view -> BarButton? in
            guard !view.isHidden, let btn = tileButton(for: view), btn.pinnedTarget == target else { return nil }
            return btn
        }.first
        if highlightedDropButton === nextButton { return }
        highlightedDropButton?.setDropHighlighted(false)
        nextButton?.setDropHighlighted(true)
        highlightedDropButton = nextButton
    }

    func clearHighlightedDropTarget() {
        highlightedDropButton?.setDropHighlighted(false)
        highlightedDropButton = nil
    }

    func showDropPlaceholder(blockIndex: Int, before: PinnedTarget?) {
        clearHighlightedDropTarget()
        if currentDropSlot?.blockIndex == blockIndex && currentDropSlot?.before == before { return }
        guard let entry = appsBlockRows[blockIndex] else {
            clearDropPlaceholder(animate: false)
            return
        }
        let duration = currentMotion.dragShiftDuration
        let isVertical = config.appearance.position.isVertical
        let iconW = currentIconWidth()

        let oldSpacer = dropPlaceholder
        let oldConstraint = dropPlaceholderMainConstraint
        dropPlaceholder = nil
        dropPlaceholderMainConstraint = nil

        let spacer = NSView()
        spacer.wantsLayer = true
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let initialMain: CGFloat = duration > 0 ? 0.1 : iconW
        let mainConstraint = isVertical
            ? spacer.heightAnchor.constraint(equalToConstant: initialMain)
            : spacer.widthAnchor.constraint(equalToConstant: initialMain)
        let crossConstraint = isVertical
            ? spacer.widthAnchor.constraint(equalToConstant: iconW)
            : spacer.heightAnchor.constraint(equalToConstant: iconW)
        NSLayoutConstraint.activate([mainConstraint, crossConstraint])

        let slots: [AppsPlateSlotKind] = entry.row.arrangedSubviews.enumerated().map { idx, view in
            if entry.hasTitle && idx == 0 { return .title }
            if view === oldSpacer || retiringPlaceholders.contains(ObjectIdentifier(view)) { return .placeholder }
            if let btn = tileButton(for: view) {
                if btn === drawerBarButton { return .drawer }
                if btn === trashButton { return .trash }
                if !view.isHidden, let target = btn.pinnedTarget { return .pinned(target) }
            }
            return .placeholder
        }
        let insertAt = appsPlatePlaceholderIndex(in: slots, before: before)
        entry.row.insertArrangedSubview(spacer, at: insertAt)

        dropPlaceholder = spacer
        dropPlaceholderMainConstraint = mainConstraint
        currentDropSlot = (blockIndex, before)

        if duration > 0 {
            if let oldSpacer {
                retiringPlaceholders.insert(ObjectIdentifier(oldSpacer))
            }
            bar.layoutSubtreeIfNeeded()
            oldConstraint?.constant = 0
            mainConstraint.constant = iconW
            performLayoutBar(animatedDuration: duration)
            if let oldSpacer {
                let id = ObjectIdentifier(oldSpacer)
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak oldSpacer] in
                    guard let self else { return }
                    self.retiringPlaceholders.remove(id)
                    oldSpacer?.removeFromSuperview()
                    if !self.isDragging && !self.isExternalDragging {
                        self.layoutBar()
                    }
                }
            }
        } else {
            oldSpacer?.removeFromSuperview()
            layoutBar()
        }
    }

    func clearDropPlaceholder(animate: Bool) {
        guard let placeholder = dropPlaceholder else { return }
        let mainConstraint = dropPlaceholderMainConstraint
        dropPlaceholder = nil
        dropPlaceholderMainConstraint = nil
        currentDropSlot = nil

        let duration = animate ? currentMotion.dragShiftDuration : 0
        if duration > 0, let mainConstraint {
            let id = ObjectIdentifier(placeholder)
            retiringPlaceholders.insert(id)
            mainConstraint.constant = 0
            performLayoutBar(animatedDuration: duration)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak placeholder] in
                guard let self else { return }
                self.retiringPlaceholders.remove(id)
                placeholder?.removeFromSuperview()
                if !self.isDragging && !self.isExternalDragging {
                    self.layoutBar()
                }
            }
        } else {
            placeholder.removeFromSuperview()
            if animate { layoutBar() }
        }
    }

    func purgeRetiringPlaceholders() {
        for (_, entry) in appsBlockRows {
            for view in entry.row.arrangedSubviews where retiringPlaceholders.contains(ObjectIdentifier(view)) {
                view.removeFromSuperview()
            }
        }
        retiringPlaceholders.removeAll()
    }

    func makeDragGhost(image: NSImage?, size: CGFloat, badgeTitle: String = "삭제") -> (panel: NSPanel, removeBadge: NSView, badgeLabel: NSTextField) {
        let iconView = NSImageView(image: image ?? NSImage())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.widthAnchor.constraint(equalToConstant: size).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: size).isActive = true

        let text = label(badgeTitle, size: 11, weight: .semibold)
        let badge = glassPlate(text, radius: 8, x: 8, y: 2)
        badge.isHidden = true

        let content = stack([iconView, badge], .vertical, spacing: 4, align: .centerX)
        let ghost = NSPanel(contentRect: NSRect(x: 0, y: 0, width: max(size + 36, 92), height: size + 28),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghost.appearance = NSAppearance(named: .darkAqua)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        ghost.ignoresMouseEvents = true
        ghost.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        ghost.contentView = content
        return (ghost, badge, text)
    }

    func applyBarDropVisualFeedback(_ drop: DockDropResult, ghost: (panel: NSPanel, removeBadge: NSView, badgeLabel: NSTextField)?) {
        switch drop {
        case .move(let blockIndex, let beforeAppID):
            showDropPlaceholder(blockIndex: blockIndex, before: beforeAppID.map(PinnedTarget.app))
            ghost?.removeBadge.isHidden = true
            ghost?.panel.alphaValue = 1
        case .moveBeforeTarget(let blockIndex, let before):
            showDropPlaceholder(blockIndex: blockIndex, before: before)
            ghost?.removeBadge.isHidden = true
            ghost?.panel.alphaValue = 1
        case .onto(let blockIndex, let target):
            clearDropPlaceholder(animate: true)
            setHighlightedDropTarget(blockIndex: blockIndex, target: target)
            ghost?.removeBadge.isHidden = true
            ghost?.panel.alphaValue = 1
        case .remove:
            clearDropPlaceholder(animate: true)
            clearHighlightedDropTarget()
            ghost?.badgeLabel.stringValue = "삭제"
            ghost?.removeBadge.isHidden = false
            ghost?.panel.alphaValue = 0.65
        case .cancel:
            clearDropPlaceholder(animate: true)
            clearHighlightedDropTarget()
            ghost?.removeBadge.isHidden = true
            ghost?.panel.alphaValue = 0.9
        }
    }

    func handleFolderMouseDown(_ button: BarButton, event: NSEvent) {
        guard let loc = button.folderLocation else { return }
        let startScreen = NSEvent.mouseLocation
        let canDrag = configError == nil
        var started = false
        var ghost: (panel: NSPanel, removeBadge: NSView, badgeLabel: NSTextField)?
        var finalDrop: DockDropResult = .cancel
        var baselineAreas: [AppsBlockDropArea] = []
        let iconW = currentIconWidth()

        panel.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let screenPos = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    self.suppressNextFolderToggle = nil
                    self.closeExpandedFolder()
                    self.isDragging = true
                    button.tileView?.isHidden = true
                    let g = self.makeDragGhost(image: button.image, size: iconW)
                    ghost = g
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                    g.panel.orderFrontRegardless()
                    self.layoutBar()
                    baselineAreas = self.appsDropAreas(excluding: button.tileView)
                }
                if let g = ghost {
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                }
                let drop = classifyDrop(point: screenPos, barFrame: self.panel.frame,
                                        appsBlocks: baselineAreas,
                                        removable: false, position: self.config.appearance.position,
                                        canFolderDrop: false)
                finalDrop = drop
                self.applyBarDropVisualFeedback(drop, ghost: ghost)
            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let local = button.convert(event.locationInWindow, from: nil)
                    if button.bounds.contains(local) {
                        if self.suppressNextFolderToggle == loc {
                            self.suppressNextFolderToggle = nil
                        } else {
                            self.toggleExpandedFolder(for: loc, anchorButton: button)
                        }
                    } else {
                        self.suppressNextFolderToggle = nil
                    }
                    return
                }
                finalDrop = classifyDrop(point: screenPos, barFrame: self.panel.frame,
                                         appsBlocks: baselineAreas,
                                         removable: false, position: self.config.appearance.position,
                                         canFolderDrop: false)
            default:
                break
            }
        }

        guard started else { return }
        ghost?.panel.orderOut(nil)
        clearDropPlaceholder(animate: false)
        purgeRetiringPlaceholders()
        clearHighlightedDropTarget()
        button.tileView?.isHidden = false
        isDragging = false

        switch finalDrop {
        case .move(let targetBlock, let beforeAppID):
            editBlocks { movePinnedItem(loc.pinnedTarget, in: $0, fromBlock: loc.blockIndex, toBlock: targetBlock, before: beforeAppID.map(PinnedTarget.app)) }
        case .moveBeforeTarget(let targetBlock, let before):
            editBlocks { movePinnedItem(loc.pinnedTarget, in: $0, fromBlock: loc.blockIndex, toBlock: targetBlock, before: before) }
        case .onto, .remove, .cancel:
            finishDragWithoutEdit()
        }
    }

    func handleAppMouseDown(_ button: BarButton, event: NSEvent) {
        let startScreen = NSEvent.mouseLocation
        let canDrag = configError == nil && canPinApp(button.appID)
        let isRemovable = button.pinnedBlockIndex != nil && canRemovePinnedApp(button.appID)
        let allowFolderOnto = canPutAppInFolder(button.appID)
        var started = false
        var ghost: (panel: NSPanel, removeBadge: NSView, badgeLabel: NSTextField)?
        var finalDrop: DockDropResult = .cancel
        var baselineAreas: [AppsBlockDropArea] = []
        var stickyOnto: StickyOntoTarget?
        let iconW = currentIconWidth()

        panel.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let screenPos = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    self.suppressNextFolderToggle = nil
                    self.closeExpandedFolder()
                    self.isDragging = true
                    button.tileView?.isHidden = true
                    let g = self.makeDragGhost(image: button.image, size: iconW)
                    ghost = g
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                    g.panel.orderFrontRegardless()
                    self.layoutBar()
                    baselineAreas = self.appsDropAreas(excluding: button.tileView)
                }
                if let g = ghost {
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - iconW / 2 - 20))
                }
                let liveAreas = self.dropPlaceholder != nil ? self.appsDropAreas(excluding: button.tileView) : nil
                let classified = classifyDropWithBaseline(
                    point: screenPos, barFrame: self.panel.frame,
                    baselineBlocks: baselineAreas, liveBlocks: liveAreas, stickyOnto: stickyOnto,
                    removable: isRemovable, position: self.config.appearance.position,
                    canFolderDrop: allowFolderOnto
                )
                stickyOnto = classified.stickyOnto
                finalDrop = classified.result
                self.applyBarDropVisualFeedback(classified.result, ghost: ghost)
            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let local = button.convert(event.locationInWindow, from: nil)
                    if button.bounds.contains(local) {
                        self.performAppTileClick(button, modifiers: event.modifierFlags)
                    }
                    return
                }
                let liveAreas = self.dropPlaceholder != nil ? self.appsDropAreas(excluding: button.tileView) : nil
                let classified = classifyDropWithBaseline(
                    point: screenPos, barFrame: self.panel.frame,
                    baselineBlocks: baselineAreas, liveBlocks: liveAreas, stickyOnto: stickyOnto,
                    removable: isRemovable, position: self.config.appearance.position,
                    canFolderDrop: allowFolderOnto
                )
                stickyOnto = classified.stickyOnto
                finalDrop = classified.result
            default:
                break
            }
        }

        guard started else { return }
        ghost?.panel.orderOut(nil)
        clearDropPlaceholder(animate: false)
        purgeRetiringPlaceholders()
        clearHighlightedDropTarget()
        button.tileView?.isHidden = false
        isDragging = false

        switch finalDrop {
        case .move(let targetBlock, let beforeAppID):
            editBlocks { movePinnedApp(button.appID, in: $0, toBlock: targetBlock, before: beforeAppID) }
        case .moveBeforeTarget(let targetBlock, let before):
            editBlocks { movePinnedItem(.app(button.appID), in: $0, toBlock: targetBlock, before: before) }
        case .onto(let targetBlock, let target):
            editBlocks { putAppInFolder(button.appID, into: $0, blockIndex: targetBlock, target: target) }
        case .remove:
            editBlocks { removePinnedApp(button.appID, from: $0) }
        case .cancel:
            finishDragWithoutEdit()
        }
    }

    func finishDragWithoutEdit() {
        clearHighlightedDropTarget()
        let needsRefresh = pendingAppsRefresh || shown.contains { $0.type == .apps && $0.items.isEmpty }
        pendingAppsRefresh = false
        if needsRefresh { refreshApps() }
        layoutBar()
    }

    func externalClassify(urls: [URL], at point: NSPoint) -> DockDropResult {
        let ids = urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter(canPinApp)
        let allowFolder = !ids.isEmpty && ids.allSatisfy(canPutAppInFolder)
        let baseline = externalBaselineDropAreas ?? appsDropAreas()
        let live = dropPlaceholder != nil ? appsDropAreas() : nil
        let classified = classifyDropWithBaseline(
            point: point, barFrame: panel.frame,
            baselineBlocks: baseline, liveBlocks: live, stickyOnto: externalStickyOnto,
            removable: false, position: config.appearance.position, canFolderDrop: allowFolder
        )
        externalStickyOnto = classified.stickyOnto
        return classified.result
    }

    func barButton(at screenPoint: NSPoint) -> BarButton? {
        for plate in blockPlates() {
            for view in plate.contentStack.arrangedSubviews {
                if let btn = tileButton(for: view), !btn.appID.isEmpty, btn.window === panel {
                    let rect = panel.convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -6, dy: -6)
                    if rect.contains(screenPoint) { return btn }
                }
            }
        }
        return nil
    }

    func liveTrashHitRect() -> NSRect? {
        guard let tb = trashButton, tb.window === panel else { return nil }
        return panel.convertToScreen(tb.convert(tb.bounds, to: nil)).insetBy(dx: -2, dy: -2)
    }

    func isPointOverTrash(_ screenPoint: NSPoint, isAppBundleDrag: Bool) -> Bool {
        if isAppBundleDrag,
           externalBaselineTrashRect == nil,
           dropPlaceholder == nil,
           retiringPlaceholders.isEmpty {
            externalBaselineTrashRect = liveTrashHitRect()
        }
        return isExternalDragOverTrash(
            point: screenPoint,
            liveTrashRect: liveTrashHitRect(),
            baselineTrashRect: externalBaselineTrashRect,
            isAppBundleDrag: isAppBundleDrag
        )
    }

    func setHighlightedButton(_ nextButton: BarButton?) {
        if highlightedDropButton === nextButton { return }
        highlightedDropButton?.setDropHighlighted(false)
        nextButton?.setDropHighlighted(true)
        highlightedDropButton = nextButton
    }

    func handleExternalDrag(urls: [URL], at point: NSPoint) -> NSDragOperation {
        hideNameBalloon()
        let allApps = !urls.isEmpty && urls.allSatisfy { $0.pathExtension.lowercased() == "app" && Bundle(url: $0)?.bundleIdentifier != nil }
        if isPointOverTrash(point, isAppBundleDrag: allApps) {
            clearDropPlaceholder(animate: true)
            setHighlightedButton(trashButton)
            return .move
        }
        if !allApps {
            clearDropPlaceholder(animate: true)
            if let targetBtn = barButton(at: point), appURL(for: targetBtn.appID, fallback: targetBtn.url) != nil {
                setHighlightedButton(targetBtn)
                return .copy
            }
            clearHighlightedDropTarget()
            return []
        }
        guard configError == nil else { return [] }
        if !isExternalDragging {
            isExternalDragging = true
            closeExpandedFolder()
            layoutBar()
            externalBaselineDropAreas = appsDropAreas()
            if externalBaselineTrashRect == nil {
                externalBaselineTrashRect = liveTrashHitRect()
            }
            externalStickyOnto = nil
        }
        let drop = externalClassify(urls: urls, at: point)
        switch drop {
        case .move(let blockIndex, let beforeAppID):
            showDropPlaceholder(blockIndex: blockIndex, before: beforeAppID.map(PinnedTarget.app))
        case .moveBeforeTarget(let blockIndex, let before):
            showDropPlaceholder(blockIndex: blockIndex, before: before)
        case .onto(let blockIndex, let target):
            clearDropPlaceholder(animate: true)
            setHighlightedDropTarget(blockIndex: blockIndex, target: target)
        case .remove, .cancel:
            if let first = (externalBaselineDropAreas ?? appsDropAreas()).first {
                showDropPlaceholder(blockIndex: first.blockIndex, before: nil)
            }
        }
        return .copy
    }

    func handleExternalExit() {
        clearDropPlaceholder(animate: true)
        clearHighlightedDropTarget()
        externalBaselineDropAreas = nil
        externalBaselineTrashRect = nil
        externalStickyOnto = nil
        guard isExternalDragging else { return }
        isExternalDragging = false
        finishDragWithoutEdit()
    }

    func handleExternalDrop(urls: [URL], at point: NSPoint) -> Bool {
        hideNameBalloon()
        let allApps = !urls.isEmpty && urls.allSatisfy { $0.pathExtension.lowercased() == "app" && Bundle(url: $0)?.bundleIdentifier != nil }
        if isPointOverTrash(point, isAppBundleDrag: allApps) {
            clearDropPlaceholder(animate: false)
            purgeRetiringPlaceholders()
            clearHighlightedDropTarget()
            externalBaselineDropAreas = nil
            externalBaselineTrashRect = nil
            externalStickyOnto = nil
            isExternalDragging = false
            finishDragWithoutEdit()
            NSWorkspace.shared.recycle(urls) { _, error in
                DispatchQueue.main.async {
                    if let error {
                        self.reportError("휴지통 이동 실패", error)
                    }
                    self.updateTrashIcon()
                }
            }
            return true
        }
        if !allApps {
            clearDropPlaceholder(animate: false)
            purgeRetiringPlaceholders()
            clearHighlightedDropTarget()
            externalBaselineDropAreas = nil
            externalBaselineTrashRect = nil
            externalStickyOnto = nil
            isExternalDragging = false
            finishDragWithoutEdit()
            if let targetBtn = barButton(at: point), let appFileURL = appURL(for: targetBtn.appID, fallback: targetBtn.url) {
                let targetAppID = targetBtn.appID
                NSWorkspace.shared.open(urls, withApplicationAt: appFileURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                    if let error {
                        NSLog("앱으로 파일 열기 실패: %@", error.localizedDescription)
                        DispatchQueue.main.async { self?.stopLaunchBounce(for: targetAppID, immediate: true) }
                    }
                }
                playLaunchBounce(on: targetBtn, alreadyRunning: isAppCurrentlyRunning(targetAppID), appID: targetAppID)
                return true
            }
            return false
        }
        let drop = externalClassify(urls: urls, at: point)
        let savedSlot = currentDropSlot
        clearDropPlaceholder(animate: false)
        purgeRetiringPlaceholders()
        clearHighlightedDropTarget()
        externalBaselineDropAreas = nil
        externalBaselineTrashRect = nil
        externalStickyOnto = nil
        isExternalDragging = false
        guard configError == nil else { finishDragWithoutEdit(); return false }
        let ids = urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter(canPinApp)
        guard !ids.isEmpty else { finishDragWithoutEdit(); return false }
        editBlocks { blocks in
            var next = blocks
            switch drop {
            case .onto(let blockIndex, var target):
                for id in ids where canPutAppInFolder(id) {
                    let prev = next
                    next = putAppInFolder(id, into: next, blockIndex: blockIndex, target: target)
                    if next != prev, case .app(let firstID) = target {
                        target = .folder(index: 0, firstAppID: firstID)
                    }
                }
            case .move(let blockIndex, let beforeAppID):
                for id in ids {
                    next = pinAppToTarget(id, into: next, blockIndex: blockIndex, before: beforeAppID.map(PinnedTarget.app))
                }
            case .moveBeforeTarget(let blockIndex, let before):
                for id in ids {
                    next = pinAppToTarget(id, into: next, blockIndex: blockIndex, before: before)
                }
            case .remove, .cancel:
                let fallbackBlock = savedSlot?.blockIndex ?? self.appsDropAreas().first?.blockIndex
                for id in ids {
                    next = pinAppToTarget(id, into: next, blockIndex: fallbackBlock, before: savedSlot?.before)
                }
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

    @objc func createFolderForContextApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        editBlocks { createNewFolder(with: id, in: $0) }
    }

    @objc func extractContextAppFromFolder(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        editBlocks { extractAppFromFolder(id, in: $0) }
    }

    func runningApps(for id: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular && !app.isTerminated else { return false }
            let bundleID = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            return bundleID == id
        }
    }

    func runningApp(for id: String, preferredPID: pid_t? = nil) -> NSRunningApplication? {
        let matches = runningApps(for: id)
        if let preferredPID, let exact = matches.first(where: { $0.processIdentifier == preferredPID }) {
            return exact
        }
        return matches.first
    }

    func appURL(for id: String, fallback: URL? = nil) -> URL? {
        runningApp(for: id)?.bundleURL
            ?? fallback
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    func revealAppInFinder(appID: String, fallbackURL: URL? = nil) {
        guard let url = appURL(for: appID, fallback: fallbackURL) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func openContextApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        if let app = runningApp(for: id) {
            if app.isHidden { app.unhide() }
            app.activate(options: [.activateAllWindows])
            return
        }
        guard let url = appURL(for: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { NSLog("앱을 열지 못함: %@", error.localizedDescription) }
        }
    }

    @objc func showContextAppInFinder(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        revealAppInFinder(appID: id)
    }

    func notifyInfo(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func toggleContextAppLoginItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let url = appURL(for: id) else { return }
        let appPath = url.path
        let appName = url.deletingPathExtension().lastPathComponent
        let wasKnown = knownLoginItemPaths != nil
        // 1단계: 현재 로그인 항목 목록을 먼저 조회한 뒤, planLoginItemAction 으로 추가/삭제/유지를 결정한다.
        let queryScript = """
        tell application "System Events"
            set allPaths to path of every login item
            set AppleScript's text item delimiters to linefeed
            return allPaths as text
        end tell
        """
        let mutateScript = """
        on run argv
            set mode to item 1 of argv
            set targetPath to item 2 of argv
            set targetName to item 3 of argv
            tell application "System Events"
                if mode is "remove" then
                    delete (every login item whose path is targetPath)
                else if mode is "add" then
                    make login item at end with properties {name:targetName, path:targetPath, hidden:false}
                end if
                set allPaths to path of every login item
                set AppleScript's text item delimiters to linefeed
                return allPaths as text
            end tell
        end run
        """
        DispatchQueue.global(qos: .utility).async {
            let queryResult = Result { try runCommand(["/usr/bin/osascript", "-e", queryScript], timeout: 60) }
            switch queryResult {
            case .failure(let error):
                DispatchQueue.main.async {
                    self.reportError("로그인 시 열기 조회 실패 (자동화 권한 확인 필요)", error)
                }
            case .success(let data):
                let currentPaths = Set(String(decoding: data, as: UTF8.self)
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .map(String.init))
                let action = planLoginItemAction(wasStateKnown: wasKnown, isCurrentlyEnabled: currentPaths.contains(appPath))
                if action == .keepExisting {
                    DispatchQueue.main.async {
                        self.knownLoginItemPaths = currentPaths
                        self.notifyInfo("로그인 시 열기", "\(appName) 은(는) 이미 로그인 시 열기에 등록되어 있습니다.")
                    }
                    return
                }
                let modeArg = action == .add ? "add" : "remove"
                let mutateResult = Result { try runCommand(["/usr/bin/osascript", "-e", mutateScript, modeArg, appPath, appName], timeout: 60) }
                DispatchQueue.main.async {
                    switch mutateResult {
                    case .success(let outData):
                        let updatedPaths = Set(String(decoding: outData, as: UTF8.self)
                            .split(separator: "\n", omittingEmptySubsequences: true)
                            .map(String.init))
                        self.knownLoginItemPaths = updatedPaths
                        let msg = action == .add
                            ? "\(appName) 을(를) 로그인 시 열기에 추가했습니다."
                            : "\(appName) 을(를) 로그인 시 열기에서 삭제했습니다."
                        self.notifyInfo("로그인 시 열기", msg)
                    case .failure(let error):
                        self.knownLoginItemPaths = currentPaths
                        self.reportError("로그인 시 열기 변경 실패 (자동화 권한 확인 필요)", error)
                    }
                }
            }
        }
    }

    @objc func showAllContextAppWindows(_ sender: NSMenuItem) {
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        guard let payload = sender.representedObject as? AppActionPayload,
              let app = runningApp(for: payload.appID, preferredPID: payload.pid) else { return }
        let pid = app.processIdentifier
        if app.isHidden { app.unhide() }
        if isAccessibilityTrusted() {
            axQueue.async {
                unminimizeAllAXWindowsOffMain(pid: pid)
                DispatchQueue.main.async {
                    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
                }
            }
        } else {
            app.activate(options: [.activateAllWindows])
        }
    }

    @objc func hideContextApp(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AppActionPayload,
              let app = runningApp(for: payload.appID, preferredPID: payload.pid) else { return }
        app.hide()
    }

    @objc func unhideContextApp(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AppActionPayload,
              let app = runningApp(for: payload.appID, preferredPID: payload.pid) else { return }
        app.unhide()
        app.activate(options: [.activateAllWindows])
    }

    @objc func hideOtherContextApps(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AppActionPayload else { return }
        if let target = runningApp(for: payload.appID, preferredPID: payload.pid) {
            if target.isHidden { target.unhide() }
            target.activate(options: [.activateAllWindows])
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            let bundleID = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            if bundleID != payload.appID {
                app.hide()
            }
        }
    }

    private func validatedRunningAppForTermination(_ payload: AppActionPayload?) -> NSRunningApplication? {
        guard let payload, let targetPID = payload.pid else { return nil }
        let snapshot: [RunningAppTarget] = NSWorkspace.shared.runningApplications.map { app in
            RunningAppTarget(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier ?? "pid:\(app.processIdentifier)",
                isTerminated: app.isTerminated
            )
        }
        guard let verifiedPID = validatedTerminationPID(targetPID: targetPID, expectedBundleID: payload.appID, runningApps: snapshot) else {
            return nil
        }
        return NSRunningApplication(processIdentifier: verifiedPID)
    }

    @objc func quitContextApp(_ sender: NSMenuItem) {
        guard let app = validatedRunningAppForTermination(sender.representedObject as? AppActionPayload) else { return }
        app.terminate()
    }

    @objc func forceQuitContextApp(_ sender: NSMenuItem) {
        guard let app = validatedRunningAppForTermination(sender.representedObject as? AppActionPayload) else { return }
        app.forceTerminate()
    }

    @objc func openContextFolder(_ sender: NSMenuItem) {
        guard let loc = sender.representedObject as? FolderLocation else { return }
        if let btn = findFolderButton(for: loc) {
            openExpandedFolder(for: loc, anchorButton: btn, animate: true)
        }
    }

    // MARK: 앱 폴더 펼친 판

    func findShownFolder(for loc: FolderLocation) -> (ShownFolder, FolderLocation)? {
        guard let shownBlock = shown.first(where: { $0.type == .apps && $0.blockIndex == loc.blockIndex }) else { return nil }
        for item in shownBlock.items {
            guard case .folder(let folder) = item else { continue }
            if folder.itemIndex == loc.itemIndex && (loc.firstAppID == nil || folder.firstConfigAppID == loc.firstAppID) {
                return (folder, FolderLocation(blockIndex: loc.blockIndex, itemIndex: folder.itemIndex, firstAppID: folder.firstConfigAppID))
            }
        }
        if let firstID = loc.firstAppID {
            for item in shownBlock.items {
                if case .folder(let folder) = item,
                   folder.firstConfigAppID == firstID || folder.apps.contains(where: { $0.id == firstID }) {
                    return (folder, FolderLocation(blockIndex: loc.blockIndex, itemIndex: folder.itemIndex, firstAppID: folder.firstConfigAppID))
                }
            }
        }
        return nil
    }

    func findFolderButton(for loc: FolderLocation) -> BarButton? {
        guard let entry = appsBlockRows[loc.blockIndex] else { return nil }
        for view in entry.row.arrangedSubviews {
            if let btn = tileButton(for: view), let bLoc = btn.folderLocation {
                if bLoc == loc || (loc.firstAppID != nil && bLoc.firstAppID == loc.firstAppID) {
                    return btn
                }
            }
        }
        return nil
    }

    func toggleExpandedFolder(for loc: FolderLocation, anchorButton: BarButton) {
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        if openFolderLocation == loc, folderPanel != nil {
            closeExpandedFolder()
        } else {
            openExpandedFolder(for: loc, anchorButton: anchorButton, animate: true)
        }
    }

    func refreshOpenFolderIfNeeded() {
        guard let currentLoc = openFolderLocation, folderPanel != nil else { return }
        if isEditingFolderTitle {
            pendingFolderRefresh = true
            return
        }
        pendingFolderRefresh = false
        guard let (_, updatedLoc) = findShownFolder(for: currentLoc),
              let anchor = findFolderButton(for: updatedLoc) else {
            closeExpandedFolder()
            return
        }
        openExpandedFolder(for: updatedLoc, anchorButton: anchor, animate: false)
    }

    func closeExpandedFolder(commitPendingTitle: Bool = true, animate: Bool = true) {
        if commitPendingTitle {
            commitFolderTitleIfEditing()
        }
        isEditingFolderTitle = false
        cancelledFolderRename = false
        pendingFolderRefresh = false
        removeFolderMonitors()
        let closingPanel = folderPanel
        folderPanel = nil
        folderGlassView = nil
        openFolderLocation = nil
        openFolderAnchorButton = nil
        folderTitleButton = nil
        folderTitleEditor = nil
        folderCellButtons = []
        if let closingPanel {
            animatePopupDismiss(closingPanel, animate: animate)
            if animate {
                evaluateAutoHide(at: currentPointerLocation())
            }
        }
    }

    func animatePopupPresent(_ popup: NSPanel, targetFrame: CGRect, animate: Bool) {
        let duration = animate ? currentMotion.popupOpenDuration : 0
        guard duration > 0 else {
            popup.alphaValue = 1
            popup.setFrame(targetFrame, display: true)
            popup.makeKeyAndOrderFront(nil)
            return
        }
        let startFrame = edgeOffsetRect(targetFrame, toward: config.appearance.position, distance: 10)
        popup.alphaValue = 0
        popup.setFrame(startFrame, display: false)
        if let root = popup.contentView {
            root.wantsLayer = true
            if let layer = root.layer {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 0.96
                scale.toValue = 1.0
                scale.duration = duration
                scale.timingFunction = uiEaseOut
                layer.add(scale, forKey: "popupScaleIn")
            }
        }
        popup.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = uiEaseOut
            popup.animator().alphaValue = 1
            popup.animator().setFrame(targetFrame, display: true)
        }
    }

    func animatePopupDismiss(_ popup: NSPanel, animate: Bool) {
        let duration = animate ? currentMotion.popupCloseDuration : 0
        guard duration > 0, popup.isVisible else {
            popup.orderOut(nil)
            return
        }
        let endFrame = edgeOffsetRect(popup.frame, toward: config.appearance.position, distance: 8)
        popup.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = uiEaseOut
            popup.animator().alphaValue = 0
            popup.animator().setFrame(endFrame, display: true)
        }, completionHandler: {
            Task { @MainActor in
                popup.orderOut(nil)
            }
        })
    }

    func removeFolderMonitors() {
        if let folderGlobalMonitor { NSEvent.removeMonitor(folderGlobalMonitor) }
        if let folderLocalMonitor { NSEvent.removeMonitor(folderLocalMonitor) }
        folderGlobalMonitor = nil
        folderLocalMonitor = nil
    }

    func installFolderMonitors() {
        removeFolderMonitors()
        folderGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closeExpandedFolder()
            }
        }
        folderLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let fp = self.folderPanel else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.cancelledFolderRename = true
                self.closeExpandedFolder(commitPendingTitle: false)
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== fp {
                    if event.type == .leftMouseDown,
                       let anchor = self.openFolderAnchorButton,
                       event.window === anchor.window {
                        let pt = anchor.convert(event.locationInWindow, from: nil)
                        if anchor.bounds.contains(pt) {
                            self.suppressNextFolderToggle = self.openFolderLocation
                        }
                    }
                    self.closeExpandedFolder()
                }
            }
            return event
        }
    }

    @objc func beginEditingFolderTitle() {
        guard configError == nil,
              let fp = folderPanel,
              let titleButton = folderTitleButton,
              let editor = folderTitleEditor else { return }
        isEditingFolderTitle = true
        cancelledFolderRename = false
        titleButton.isHidden = true
        editor.isHidden = false
        NSApp.activate(ignoringOtherApps: true)
        fp.makeKeyAndOrderFront(nil)
        fp.makeFirstResponder(editor)
        editor.selectText(nil)
    }

    func commitFolderTitleIfEditing() {
        guard isEditingFolderTitle, !cancelledFolderRename,
              let loc = openFolderLocation,
              let editor = folderTitleEditor else { return }
        isEditingFolderTitle = false
        let hadPendingRefresh = pendingFolderRefresh
        pendingFolderRefresh = false
        let nextName = editor.stringValue
        folderTitleEditor?.isHidden = true
        folderTitleButton?.isHidden = false
        let trimmed = nextName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? AppFolder.defaultName : trimmed
        folderTitleButton?.title = finalName
        let prevShown = shown
        editBlocks { renameFolder(to: finalName, in: $0, blockIndex: loc.blockIndex, target: loc.pinnedTarget) }
        if hadPendingRefresh && shown == prevShown && folderPanel != nil {
            refreshOpenFolderIfNeeded()
        }
    }

    func openExpandedFolder(for loc: FolderLocation, anchorButton: BarButton, animate: Bool) {
        guard let screen = NSScreen.screens.first,
              let (folder, resolvedLoc) = findShownFolder(for: loc) else {
            closeExpandedFolder()
            return
        }
        if popover.isShown { popover.performClose(nil) }
        closeExpandedFolder(animate: false)

        let cellSize = CGSize(width: 76, height: 78)
        let spacing = CGSize(width: 10, height: 12)
        let headerHeight: CGFloat = 44
        let padding = CGSize(width: 18, height: 16)
        let anchorRect = panel.convertToScreen(anchorButton.convert(anchorButton.bounds, to: nil))
        let metrics = folderPanelLayout(
            itemCount: folder.apps.count,
            screen: screen.frame,
            visible: screen.visibleFrame,
            anchorRect: anchorRect,
            barFrame: panel.frame,
            position: config.appearance.position,
            cellSize: cellSize,
            spacing: spacing,
            headerHeight: headerHeight,
            padding: padding
        )

        var runningMap: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            if let bid = app.bundleIdentifier { runningMap[bid] = app }
        }

        let titleBtn = NSButton(title: folder.name, target: self, action: #selector(beginEditingFolderTitle))
        titleBtn.isBordered = false
        titleBtn.font = .systemFont(ofSize: 14, weight: .semibold)
        titleBtn.contentTintColor = .labelColor
        titleBtn.toolTip = "클릭하여 폴더 이름 바꾸기"
        titleBtn.setAccessibilityLabel("\(folder.name), 폴더 이름 바꾸기")

        let editor = NSTextField(string: folder.name)
        editor.font = .systemFont(ofSize: 14, weight: .semibold)
        editor.alignment = .center
        editor.isBordered = true
        editor.bezelStyle = .roundedBezel
        editor.focusRingType = .default
        editor.delegate = self
        editor.isHidden = true
        editor.widthAnchor.constraint(equalToConstant: min(220, metrics.frame.width - 36)).isActive = true

        let headerContainer = NSView()
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.heightAnchor.constraint(equalToConstant: 30).isActive = true
        for v in [titleBtn, editor] {
            v.translatesAutoresizingMaskIntoConstraints = false
            headerContainer.addSubview(v)
            NSLayoutConstraint.activate([
                v.centerXAnchor.constraint(equalTo: headerContainer.centerXAnchor),
                v.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            ])
        }

        var cellButtons: [BarButton] = []
        var gridRows: [[NSView]] = []
        for rowIdx in 0..<metrics.rows {
            var rowViews: [NSView] = []
            for colIdx in 0..<metrics.columns {
                let idx = rowIdx * folderGridColumns + colIdx
                if idx < folder.apps.count {
                    let (cell, btn) = makeFolderAppCell(folder.apps[idx], app: runningMap[folder.apps[idx].id],
                                                        inFolder: resolvedLoc, cellSize: cellSize)
                    cellButtons.append(btn)
                    rowViews.append(cell)
                } else {
                    let empty = NSView()
                    empty.translatesAutoresizingMaskIntoConstraints = false
                    NSLayoutConstraint.activate([
                        empty.widthAnchor.constraint(equalToConstant: cellSize.width),
                        empty.heightAnchor.constraint(equalToConstant: cellSize.height),
                    ])
                    rowViews.append(empty)
                }
            }
            gridRows.append(rowViews)
        }
        let grid = NSGridView(views: gridRows)
        grid.columnSpacing = spacing.width
        grid.rowSpacing = spacing.height
        grid.translatesAutoresizingMaskIntoConstraints = false

        let gridBody: NSView
        if metrics.isScrollable {
            let docView = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: metrics.frame.width - padding.width * 2, height: metrics.contentHeight))
            docView.addSubview(grid)
            NSLayoutConstraint.activate([
                grid.topAnchor.constraint(equalTo: docView.topAnchor),
                grid.centerXAnchor.constraint(equalTo: docView.centerXAnchor),
            ])
            let scroll = NSScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = docView
            NSLayoutConstraint.activate([
                scroll.widthAnchor.constraint(equalToConstant: metrics.frame.width - padding.width * 2),
                scroll.heightAnchor.constraint(equalToConstant: metrics.viewportHeight),
            ])
            gridBody = scroll
        } else {
            gridBody = grid
        }

        let vStack = stack([headerContainer, gridBody], .vertical, spacing: 12, align: .centerX)
        let root = NSView(frame: NSRect(origin: .zero, size: metrics.frame.size))
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = 22
        glass.alphaValue = CGFloat(config.appearance.opacity)
        glass.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glass)
        GlassScrimBox(radius: glass.cornerRadius).fill(root, above: glass)

        let body = inset(vStack, x: padding.width, y: padding.height)
        body.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(body)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            glass.topAnchor.constraint(equalTo: root.topAnchor),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: root.topAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let fp = FolderPanel(contentRect: metrics.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        fp.appearance = NSAppearance(named: .darkAqua)
        fp.isOpaque = false
        fp.backgroundColor = .clear
        fp.hasShadow = true
        fp.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        fp.hidesOnDeactivate = false
        fp.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        fp.contentView = root
        fp.onEscape = { [weak self] in
            self?.cancelledFolderRename = true
            self?.closeExpandedFolder(commitPendingTitle: false)
        }

        folderPanel = fp
        folderGlassView = glass
        openFolderLocation = resolvedLoc
        openFolderAnchorButton = anchorButton
        folderTitleButton = titleBtn
        folderTitleEditor = editor
        folderCellButtons = cellButtons
        installFolderMonitors()
        animatePopupPresent(fp, targetFrame: metrics.frame, animate: animate)
    }

    func makeFolderAppCell(_ entry: AppEntry, app: NSRunningApplication?,
                           inFolder loc: FolderLocation, cellSize: CGSize) -> (NSView, BarButton) {
        let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.id)
        let name = app?.localizedName ?? url.map { FileManager.default.displayName(atPath: $0.path) } ?? entry.id
        let button = BarButton(title: "", target: self, action: nil)
        button.appID = entry.id
        button.url = url
        button.pinnedBlockIndex = loc.blockIndex
        button.isBordered = false
        button.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app?.icon
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = name
        let itemMenu = AppIconMenu(appID: entry.id, isPinned: true, inFolder: loc, pid: app?.processIdentifier)
        itemMenu.delegate = self
        button.menu = itemMenu
        button.onLeftMouseDown = { [weak self] btn, event in
            self?.handleFolderItemMouseDown(btn, inFolder: loc, event: event)
        }
        button.setAccessibilityLabel(entry.running ? "\(name), 실행 중" : name)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 48),
            button.heightAnchor.constraint(equalToConstant: 48),
        ])

        let caption = label(name, size: 11)
        caption.font = .systemFont(ofSize: 11)
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        caption.widthAnchor.constraint(equalToConstant: cellSize.width - 4).isActive = true

        let mark = makeRunningMarkView(visible: entry.running)
        let cell = stack([button, caption, mark], .vertical, spacing: 2, align: .centerX)
        cell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cell.widthAnchor.constraint(equalToConstant: cellSize.width),
            cell.heightAnchor.constraint(equalToConstant: cellSize.height),
        ])
        button.tileView = cell
        return (cell, button)
    }

    func folderBeforeAppID(at screenPoint: NSPoint, excluding draggedButton: BarButton) -> String? {
        guard let fp = folderPanel else { return nil }
        let candidates: [(id: String, rect: CGRect)] = folderCellButtons.compactMap { btn in
            guard btn !== draggedButton, btn.window === fp else { return nil }
            let rect = fp.convertToScreen(btn.convert(btn.bounds, to: nil))
            return (btn.appID, rect)
        }
        for item in candidates {
            if screenPoint.y > item.rect.maxY + 6 { return item.id }
            if screenPoint.y >= item.rect.minY - 6 && screenPoint.x <= item.rect.midX { return item.id }
        }
        return nil
    }

    func handleFolderItemMouseDown(_ button: BarButton, inFolder loc: FolderLocation, event: NSEvent) {
        guard let fp = folderPanel else { return }
        let startScreen = NSEvent.mouseLocation
        let canDrag = configError == nil && canPinApp(button.appID)
        let allowFolderOnto = canPutAppInFolder(button.appID)
        var started = false
        var ghost: (panel: NSPanel, removeBadge: NSView, badgeLabel: NSTextField)?
        enum FolderDragOutcome {
            case none
            case reorderInFolder(beforeAppID: String?)
            case barDrop(DockDropResult)
            case extractOut
        }
        var outcome: FolderDragOutcome = .none
        var baselineAreas: [AppsBlockDropArea] = []
        var stickyOnto: StickyOntoTarget?

        fp.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let screenPos = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    self.suppressNextFolderToggle = nil
                    self.commitFolderTitleIfEditing()
                    self.isDragging = true
                    baselineAreas = self.appsDropAreas()
                    button.tileView?.alphaValue = 0.3
                    let g = self.makeDragGhost(image: button.image, size: 48, badgeTitle: "폴더에서 빼기")
                    ghost = g
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - 44))
                    g.panel.orderFrontRegardless()
                }
                if let g = ghost {
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - 44))
                }
                if fp.frame.insetBy(dx: -12, dy: -12).contains(screenPos) {
                    stickyOnto = nil
                    self.clearDropPlaceholder(animate: true)
                    self.clearHighlightedDropTarget()
                    ghost?.removeBadge.isHidden = true
                    ghost?.panel.alphaValue = 1
                    outcome = .reorderInFolder(beforeAppID: self.folderBeforeAppID(at: screenPos, excluding: button))
                } else {
                    let liveAreas = self.dropPlaceholder != nil ? self.appsDropAreas() : nil
                    let classified = classifyDropWithBaseline(
                        point: screenPos, barFrame: self.panel.frame,
                        baselineBlocks: baselineAreas, liveBlocks: liveAreas, stickyOnto: stickyOnto,
                        removable: false, position: self.config.appearance.position,
                        canFolderDrop: allowFolderOnto
                    )
                    stickyOnto = classified.stickyOnto
                    let barDrop = classified.result
                    switch barDrop {
                    case .move, .moveBeforeTarget, .onto:
                        self.applyBarDropVisualFeedback(barDrop, ghost: ghost)
                        outcome = .barDrop(barDrop)
                    case .remove, .cancel:
                        self.clearDropPlaceholder(animate: true)
                        self.clearHighlightedDropTarget()
                        ghost?.badgeLabel.stringValue = "폴더에서 빼기"
                        ghost?.removeBadge.isHidden = false
                        ghost?.panel.alphaValue = 0.95
                        outcome = .extractOut
                    }
                }
            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let local = button.convert(event.locationInWindow, from: nil)
                    if button.bounds.contains(local) {
                        self.performAppTileClick(button, modifiers: event.modifierFlags, folderAnchor: self.openFolderAnchorButton)
                    }
                }
            default:
                break
            }
        }

        guard started else { return }
        ghost?.panel.orderOut(nil)
        clearDropPlaceholder(animate: false)
        purgeRetiringPlaceholders()
        clearHighlightedDropTarget()
        button.tileView?.alphaValue = 1
        isDragging = false

        switch outcome {
        case .none:
            finishDragWithoutEdit()
        case .reorderInFolder(let beforeID):
            editBlocks { reorderAppInFolder(button.appID, before: beforeID, in: $0, blockIndex: loc.blockIndex, target: loc.pinnedTarget) }
        case .extractOut:
            editBlocks { extractAppFromFolder(button.appID, in: $0) }
        case .barDrop(let drop):
            switch drop {
            case .move(let targetBlock, let beforeAppID):
                editBlocks { movePinnedApp(button.appID, in: $0, toBlock: targetBlock, before: beforeAppID) }
            case .moveBeforeTarget(let targetBlock, let before):
                editBlocks { movePinnedItem(.app(button.appID), in: $0, toBlock: targetBlock, before: before) }
            case .onto(let targetBlock, let target):
                editBlocks { putAppInFolder(button.appID, into: $0, blockIndex: targetBlock, target: target) }
            case .remove, .cancel:
                editBlocks { extractAppFromFolder(button.appID, in: $0) }
            }
        }
    }

    func isAppCurrentlyRunning(_ id: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard app.activationPolicy == .regular && !app.isTerminated else { return false }
            let bundleID = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            return bundleID == id
        }
    }

    func isAppFinishedLaunching(_ id: String) -> Bool {
        guard let app = runningApp(for: id) else { return false }
        return app.isFinishedLaunching
    }

    func isButtonBouncing(_ button: BarButton) -> Bool {
        activeLaunchBounces.values.contains { $0.button === button }
    }

    func clearMagnificationOnButton(_ button: BarButton) {
        button.wantsLayer = true
        guard let layer = button.layer else { return }
        applyMagnificationReset(to: layer, duration: currentMotion.bounceMagnificationResetDuration, timingFunction: uiEaseOut)
    }

    func restoreMagnificationAfterBounceIfNeeded() {
        guard config.appearance.magnification,
              !currentMotion.reduceMotion,
              !isDragging, !isExternalDragging, !isBarAutoHidden else { return }
        let pt = currentPointerLocation()
        let barRect = visibleBarFrame.size == .zero ? panel.frame : visibleBarFrame
        if barRect.insetBy(dx: -12, dy: -12).contains(pt) {
            applyMagnification(at: pt)
        }
    }

    func addBounceKeyframe(to layer: CALayer, vector: CGVector, duration: TimeInterval) {
        let anim = CAKeyframeAnimation(keyPath: "transform.translation")
        anim.duration = duration
        anim.values = [
            NSValue(size: .zero),
            NSValue(size: NSSize(width: vector.dx, height: vector.dy)),
            NSValue(size: .zero),
        ]
        anim.keyTimes = [0.0, 0.45, 1.0]
        anim.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeIn),
        ]
        anim.isRemovedOnCompletion = true
        layer.removeAnimation(forKey: "launchBounce")
        layer.add(anim, forKey: "launchBounce")
    }

    func stopLaunchBounce(for appID: String, immediate: Bool) {
        guard let state = activeLaunchBounces.removeValue(forKey: appID) else { return }
        if immediate, let button = state.button {
            let targetView = button.tileView ?? button
            targetView.layer?.removeAnimation(forKey: "launchBounce")
        }
        restoreMagnificationAfterBounceIfNeeded()
    }

    func reattachActiveLaunchBouncesIfNeeded() {
        guard !activeLaunchBounces.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let keys = Array(activeLaunchBounces.keys)
        for appID in keys {
            guard var state = activeLaunchBounces[appID] else { continue }
            let resolved = findBounceTargetButton(for: appID, fallbackToDrawer: state.fallbackToDrawer)
            if let existing = state.button, existing.superview != nil, existing === resolved {
                continue
            }
            state.button?.tileView?.layer?.removeAnimation(forKey: "launchBounce")
            let finished = state.finishedLaunching || isAppFinishedLaunching(appID)
            let step = nextLaunchBounceStep(
                completedCycles: state.completedCycles,
                elapsed: now - state.startedAt,
                isFinishedLaunching: finished,
                hasTargetTile: resolved != nil,
                reduceMotion: currentMotion.reduceMotion
            )
            if step == .keepBouncing, let newBtn = resolved {
                launchBounceTokenCounter += 1
                let newToken = launchBounceTokenCounter
                state = ActiveLaunchBounce(
                    token: newToken,
                    appID: state.appID,
                    button: newBtn,
                    fallbackToDrawer: state.fallbackToDrawer,
                    startedAt: state.startedAt,
                    completedCycles: state.completedCycles,
                    finishedLaunching: finished
                )
                activeLaunchBounces[appID] = state
                runColdLaunchBounceCycle(for: appID, token: newToken)
            } else {
                stopLaunchBounce(for: appID, immediate: true)
            }
        }
    }

    func runColdLaunchBounceCycle(for appID: String, token: Int) {
        guard var state = activeLaunchBounces[appID], state.token == token else { return }
        let resolvedButton: BarButton? = {
            if let existing = state.button, existing.superview != nil { return existing }
            return findBounceTargetButton(for: appID, fallbackToDrawer: state.fallbackToDrawer)
        }()
        guard let button = resolvedButton else {
            stopLaunchBounce(for: appID, immediate: true)
            return
        }
        if state.button !== button {
            state.button = button
            activeLaunchBounces[appID] = state
        }
        let duration = currentMotion.coldLaunchBounceDuration
        guard duration > 0 else {
            stopLaunchBounce(for: appID, immediate: true)
            return
        }
        clearMagnificationOnButton(button)
        let targetView = button.tileView ?? button
        targetView.wantsLayer = true
        guard let layer = targetView.layer else {
            stopLaunchBounce(for: appID, immediate: true)
            return
        }
        let iconH = max(24, button.bounds.height > 0 ? button.bounds.height : currentIconWidth())
        let amplitude = (iconH * launchBounceHeightRatio).rounded()
        let vec = inwardBounceVector(for: config.appearance.position, amplitude: amplitude, isFlipped: targetView.isFlipped)
        addBounceKeyframe(to: layer, vector: vec, duration: duration)

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, var current = self.activeLaunchBounces[appID], current.token == token else { return }
            current.completedCycles += 1
            let elapsed = ProcessInfo.processInfo.systemUptime - current.startedAt
            let finished = current.finishedLaunching || self.isAppFinishedLaunching(appID)
            let targetBtn: BarButton? = {
                if let existing = current.button, existing.superview != nil { return existing }
                return self.findBounceTargetButton(for: appID, fallbackToDrawer: current.fallbackToDrawer)
            }()
            current.button = targetBtn
            self.activeLaunchBounces[appID] = current
            switch nextLaunchBounceStep(completedCycles: current.completedCycles,
                                        elapsed: elapsed,
                                        isFinishedLaunching: finished,
                                        hasTargetTile: targetBtn != nil,
                                        reduceMotion: self.currentMotion.reduceMotion) {
            case .keepBouncing:
                self.runColdLaunchBounceCycle(for: appID, token: token)
            case .stopAfterCurrentCycle:
                self.activeLaunchBounces.removeValue(forKey: appID)
                self.restoreMagnificationAfterBounceIfNeeded()
            case .stopImmediately:
                self.stopLaunchBounce(for: appID, immediate: true)
            }
        }
    }

    func playLaunchBounce(on button: BarButton, alreadyRunning: Bool, appID: String? = nil, fallbackToDrawer: Bool = false) {
        let motion = currentMotion
        if !alreadyRunning {
            guard motion.coldLaunchBounceDuration > 0 else { return }
            let bounceKey = appID ?? (button.appID.isEmpty ? "btn:\(ObjectIdentifier(button).hashValue)" : button.appID)
            launchBounceTokenCounter += 1
            let token = launchBounceTokenCounter
            activeLaunchBounces[bounceKey] = ActiveLaunchBounce(
                token: token,
                appID: bounceKey,
                button: button,
                fallbackToDrawer: fallbackToDrawer,
                startedAt: ProcessInfo.processInfo.systemUptime,
                completedCycles: 0,
                finishedLaunching: false
            )
            runColdLaunchBounceCycle(for: bounceKey, token: token)
            return
        }

        let duration = motion.runningBounceDuration
        guard duration > 0 else { return }
        let targetView = button.tileView ?? button
        targetView.wantsLayer = true
        guard let layer = targetView.layer else { return }
        let iconW = max(24, button.bounds.width > 0 ? button.bounds.width : currentIconWidth())
        let amplitude = (iconW * 0.16).rounded()
        let vec = inwardBounceVector(for: config.appearance.position, amplitude: amplitude, isFlipped: targetView.isFlipped)
        addBounceKeyframe(to: layer, vector: vec, duration: duration)
    }

    func launchApp(_ sender: BarButton, completion: (@MainActor () -> Void)? = nil) {
        let launchingID = sender.appID
        if let running = runningApp(for: launchingID), running.isHidden {
            running.unhide()
            running.activate(options: [.activateAllWindows])
        }
        guard let url = sender.url else {
            let activated = NSWorkspace.shared.runningApplications.first { "pid:\($0.processIdentifier)" == launchingID }?.activate() ?? false
            if !activated {
                stopLaunchBounce(for: launchingID, immediate: true)
            }
            if shouldPerformPostOpenHide(hasAppURL: false, activatedFallbackPIDApp: activated, openErrorPresent: false) {
                completion?()
            }
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error {
                NSLog("앱을 열지 못함: %@", error.localizedDescription)
                DispatchQueue.main.async { self?.stopLaunchBounce(for: launchingID, immediate: true) }
            }
            if shouldPerformPostOpenHide(hasAppURL: true, activatedFallbackPIDApp: false, openErrorPresent: error != nil),
               let completion {
                DispatchQueue.main.async { completion() }
            }
        }
    }

    func openOrActivateApp(_ sender: BarButton, bounceAnchor: BarButton?, completion: (@MainActor () -> Void)? = nil) {
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        let wasRunning = isAppCurrentlyRunning(sender.appID)
        if let bounceAnchor {
            if !wasRunning {
                playLaunchBounce(on: bounceAnchor, alreadyRunning: false, appID: sender.appID)
            }
        } else {
            playLaunchBounce(on: sender, alreadyRunning: wasRunning, appID: sender.appID)
        }
        launchApp(sender, completion: completion)
    }

    /// 실행과 전환이 같은 길: 실행 중이면 앞으로 나오고 닫히거나 최소화된 창도 다시 열린다(다시 열기 이벤트).
    @objc func openApp(_ sender: BarButton) {
        openOrActivateApp(sender, bounceAnchor: nil)
    }

    func performAppTileClick(_ button: BarButton, modifiers: NSEvent.ModifierFlags, folderAnchor: BarButton? = nil) {
        let targetRunning = runningApp(for: button.appID)
        let frontmost = NSWorkspace.shared.frontmostApplication
        let isTargetActiveAndVisible: Bool = {
            guard let app = targetRunning, !app.isHidden else { return false }
            return app.isActive || frontmost?.processIdentifier == app.processIdentifier
        }()
        let action = classifyAppTileClick(
            hasCommand: modifiers.contains(.command),
            hasOption: modifiers.contains(.option),
            isTargetActiveAndVisible: isTargetActiveAndVisible
        )
        if folderAnchor != nil {
            closeExpandedFolder(animate: true)
        }
        switch action {
        case .revealInFinder:
            revealAppInFinder(appID: button.appID, fallbackURL: button.url)
        case .hideTarget:
            if appDrawer.isOpen { appDrawer.close(animate: true) }
            targetRunning?.hide()
        case .openAndHidePrevious:
            let prevToHide = frontmost
            openOrActivateApp(button, bounceAnchor: folderAnchor) { [weak self] in
                guard let self, let prev = prevToHide, !prev.isTerminated, !prev.isHidden else { return }
                let prevID = prev.bundleIdentifier ?? "pid:\(prev.processIdentifier)"
                if prevID != button.appID && prev.processIdentifier != self.runningApp(for: button.appID)?.processIdentifier {
                    prev.hide()
                }
            }
        case .openAndHideOthers:
            openOrActivateApp(button, bounceAnchor: folderAnchor) {
                for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && !app.isHidden {
                    let bundleID = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
                    if bundleID != button.appID {
                        app.hide()
                    }
                }
            }
        case .openOrActivate:
            openOrActivateApp(button, bounceAnchor: folderAnchor)
        }
    }

    // MARK: 사용량

    @objc func refreshUsageNow() {
        usageManual = true
        refreshUsage()
    }

    @objc func refreshUsage() {
        let command = config.usageCommand
        guard shouldRunUsage(running: usageRunning, configBroken: configError != nil, shown: shown) else { return }
        usageRunning = true
        if command.isEmpty {
            var initialState = usageState
            if usageManual {
                initialState.prepareManualRefresh()
                usageManual = false
            }
            let stateSnapshot = initialState
            let claudeDirect = config.claudeDirectUsageEnabled
            DispatchQueue.global(qos: .utility).async {
                let collected = collectBuiltinUsage(.live(), state: stateSnapshot, claudeDirect: claudeDirect)
                DispatchQueue.main.async {
                    self.usageRunning = false
                    guard command == self.config.usageCommand else { return }  // 그사이 명령이 바뀌었으면 버린다
                    self.usageState = collected.state
                    guard claudeDirect == self.config.claudeDirectUsageEnabled else {  // 그사이 토글이 바뀌었으면 다시 조회
                        self.refreshUsage()
                        return
                    }
                    self.providers = collected.providers
                    self.usageBroken = 0
                    self.usageError = nil
                    self.updatedAt = Date()
                    self.showUsage()
                    self.refreshSettingsWindowIfOpen()
                }
            }
            return
        }
        usageManual = false
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try parseUsage(runCommand(command)) }
            DispatchQueue.main.async {
                self.usageRunning = false
                guard command == self.config.usageCommand else { return }  // 그사이 명령이 바뀌었으면 버린다
                let outcome = applyUsageCommandResult(
                    result,
                    previous: self.providers,
                    previousBroken: self.usageBroken,
                    previousUpdatedAt: self.updatedAt,
                    hidden: self.config.hiddenProviders,
                    now: Date(),
                    state: self.usageState
                )
                self.providers = outcome.providers
                self.usageBroken = outcome.broken
                self.updatedAt = outcome.updatedAt
                self.usageError = outcome.error
                self.usageState = outcome.state
                self.showUsage()
                self.refreshSettingsWindowIfOpen()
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
                applyBarTextStyle(notice)
                notice.alignment = .center
                let w = notice.widthAnchor.constraint(lessThanOrEqualToConstant: max(44, config.appearance.iconSize + 8))
                usageWrapConstraints.add(w)
                w.isActive = true
                content = stack([barLabel("AI", size: 10, weight: .semibold), notice],
                                .vertical, spacing: 2, align: .centerX)
            } else {
                content = stack([barLabel("AI 사용량", size: 11, weight: .semibold),
                                 barLabel(message, size: 11)],
                                .vertical, spacing: 3, align: .leading)
            }
        } else if isVertical {
            content = stack(visible.map(verticalProviderView), .vertical, spacing: 10, align: .centerX)
            content.alphaValue = usageError == nil ? 1 : 0.4
        } else {
            content = stack(visible.map(providerView), .horizontal, spacing: 16, align: .top)
            content.alphaValue = usageError == nil ? 1 : 0.4
        }
        let padded = inset(content, x: 8, y: 5)  // 배경 판 없이 여백만 둔다
        padded.translatesAutoresizingMaskIntoConstraints = false
        usageButton.subviews.forEach { $0.removeFromSuperview() }
        usageButton.addSubview(padded)
        NSLayoutConstraint.activate([
            padded.leadingAnchor.constraint(equalTo: usageButton.leadingAnchor),
            padded.trailingAnchor.constraint(equalTo: usageButton.trailingAnchor),
            padded.topAnchor.constraint(equalTo: usageButton.topAnchor),
            padded.bottomAnchor.constraint(equalTo: usageButton.bottomAnchor),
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
        usageNotice(configBroken: configError != nil,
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
        let text = barLabel(percentText(pct), size: 10, weight: .medium)
        text.alignment = .center
        let item = stack([icon, text], .vertical, spacing: 2, align: .centerX)
        let detail = provider.meters.map { "\($0.name) \(percentText($0.leftPct))" }.joined(separator: " · ")
        item.toolTip = detail.isEmpty ? provider.label : "\(provider.label): \(detail)"
        return item
    }

    func providerView(_ provider: Provider) -> NSView {
        let meters: [(name: String, leftPct: Double?)] = provider.meters.isEmpty ? [("", nil)] : provider.meters.map { ($0.name, $0.leftPct) }
        let views = meters.map { meter in
            let text = barLabel("\(meter.name) \(percentText(meter.leftPct))".trimmingCharacters(in: .whitespaces),
                                size: 11)
            let gauge = Gauge(meter.leftPct)
            let column = stack([text, gauge], .vertical, spacing: 3, align: .leading)
            column.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
            gauge.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            return column
        }
        let name = barLabel(provider.label, size: 11, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true
        let icon = makeProviderIconView(provider)
        let values = stack([name, stack(views, .horizontal, spacing: 8, align: .top)], .vertical, spacing: 3, align: .leading)
        return stack([icon, values], .horizontal, spacing: 6, align: .centerY)
    }

    func bundledProviderIconPath(_ name: String) -> String? {
        Bundle.main.resourceURL?.appendingPathComponent(name).path
    }

    func providerIcon(_ provider: Provider) -> NSImage {
        let colors: [NSColor] = [.systemIndigo, .systemBrown, .systemPurple, .systemBlue]
        let source = iconSource(
            for: provider,
            icons: config.icons,
            badgeColors: colors.count,
            readable: { NSImage(contentsOfFile: $0) != nil },
            installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
            bundledReadable: { name in
                guard let path = bundledProviderIconPath(name) else { return false }
                return NSImage(contentsOfFile: path) != nil
            }
        )
        switch source {
        case .file(let path):
            return NSImage(contentsOfFile: path) ?? NSImage()
        case .app(let id):
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
        case .bundled(let name):
            return bundledProviderIconPath(name).flatMap { NSImage(contentsOfFile: $0) } ?? NSImage()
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
        if appDrawer.isOpen { appDrawer.close(animate: true) }
        if popover.isShown { return popover.performClose(nil) }
        popover.contentViewController = popoverContent()
        let edge = NSRectEdge(rectEdge: inwardRectEdge(for: config.appearance.position, isFlipped: usageButton.isFlipped))
        popover.appearance = NSApp.effectiveAppearance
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
        } else {
            let visible = shownProviders
            if !visible.isEmpty {
                rows.append(usageTable(visible))
                for provider in visible {
                    if let text = provider.note, !text.isEmpty {
                        rows.append(note("\(provider.label): \(text)"))
                    }
                }
            } else if !providers.isEmpty {
                rows.append(label("표시할 에이전트 없음", color: .secondaryLabelColor))
            } else if updatedAt != nil {
                rows.append(note("Claude Code, Codex, agy, Grok Build 중 하나에 로그인하면 여기에 표시됩니다."))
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
        if configError != nil {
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
        let showBilling = visible.contains { !$0.hasSessionOrWeekly && ($0.billing?.totalPercentUsed != nil || $0.billingResetAt != nil) }
        let showTokens = visible.contains { $0.tokens?.today != nil || $0.tokens?.last30d != nil }
        var headers = ["", "세션 초기화", "주간 초기화"]
        if showBilling { headers.append("한도 초기화") }
        if showTokens { headers.append(contentsOf: ["오늘 토큰", "30일 토큰"]) }
        let head = headers.map { label($0, size: 11, color: .secondaryLabelColor) }
        let grid = NSGridView(views: [head] + visible.map { provider in
            var row: [NSView] = [
                label(provider.label, weight: .semibold),
                label(resetText(provider.session)),
                label(resetText(provider.weekly)),
            ]
            if showBilling { row.append(label(billingResetText(provider))) }
            if showTokens {
                row.append(contentsOf: [
                    label(tokenText(provider.tokens?.today)),
                    label(tokenText(provider.tokens?.last30d)),
                ])
            }
            return row
        })
        grid.columnSpacing = 18
        grid.rowSpacing = 8
        if showTokens {
            let tokenStart = showBilling ? 4 : 3
            for column in tokenStart...(tokenStart + 1) { grid.column(at: column).xPlacement = .trailing }
        }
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
        setProviderHidden(id: id, shouldHide: shouldHide)
    }

    func setClaudeDirectUsage(_ enabled: Bool) {
        guard configError == nil else { return }
        do {
            let updated = try Config.update(at: configURL, fallback: config, .claudeDirectUsageEnabled(enabled))
            config.claudeDirectUsageEnabled = updated.claudeDirectUsageEnabled
            lastError = nil
        } catch {
            reportError("설정 저장 실패", error)
            refreshSettingsWindowIfOpen()
            return
        }
        let toggled = applyClaudeDirectUsageToggle(
            enabled: enabled,
            usageCommand: config.usageCommand,
            providers: providers,
            state: usageState
        )
        providers = toggled.providers
        usageState = toggled.state
        if !enabled && config.usageCommand.isEmpty {
            showUsage()
        }
        refreshSettingsWindowIfOpen()
        refreshUsageNow()
    }

    func setProviderHidden(id: String, shouldHide: Bool) {
        guard configError == nil else { return }
        do {
            let updated = try Config.update(at: configURL, fallback: config, .hiddenProviders {
                settingHiddenProvider(id, hidden: shouldHide, in: $0)
            })
            config.hiddenProviders = updated.hiddenProviders
            lastError = nil
        } catch {
            reportError("설정 저장 실패", error)
            refreshSettingsWindowIfOpen()
            return
        }
        if shouldHide {
            usageState.dropProvider(id)
        }
        showUsage()
        refreshSettingsWindowIfOpen()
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
        refreshSettingsWindowIfOpen()
    }

    func transitionBarPosition(from oldPosition: DockPosition, to newPosition: DockPosition, rebuild: @escaping @MainActor () -> Void) {
        positionTransitionToken += 1
        let token = positionTransitionToken
        let motion = currentMotion
        guard motion.isEnabled, panel.isVisible else {
            panel.alphaValue = 1
            rebuild()
            return
        }
        let exitFrame = edgeOffsetRect(panel.frame, toward: oldPosition, distance: 8)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = motion.positionExitDuration
            ctx.timingFunction = uiEaseOut
            panel.animator().alphaValue = 0
            panel.animator().setFrame(exitFrame, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.positionTransitionToken == token else { return }
                rebuild()
                let targetFrame = self.panel.frame
                let enterStart = edgeOffsetRect(targetFrame, toward: newPosition, distance: 10)
                self.panel.setFrame(enterStart, display: false)
                self.panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = motion.positionEnterDuration
                    ctx.timingFunction = self.uiEaseOut
                    self.panel.animator().alphaValue = 1
                    self.panel.animator().setFrame(targetFrame, display: true)
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.positionTransitionToken == token else { return }
                        self.evaluateAutoHide(at: self.currentPointerLocation())
                    }
                })
            }
        })
    }

    func commitAppearance(_ transform: @escaping (Appearance) -> Appearance, fallback: Config) {
        guard configError == nil else { return }
        do {
            let oldPos = renderedPosition
            let oldSize = config.appearance.iconSize
            let updated = try Config.update(at: configURL, fallback: fallback, .appearance(transform))
            let positionChanged = updated.appearance.position != oldPos
            let sizeChanged = updated.appearance.iconSize != oldSize
            config.appearance = updated.appearance
            lastError = nil
            if positionChanged {
                if popover.isShown { popover.performClose(nil) }
                closeExpandedFolder(animate: false)
                transitionBarPosition(from: oldPos, to: updated.appearance.position) {
                    self.refreshApps()
                    self.showUsage()
                }
            } else {
                applyOpacity()
                performLayoutBar(animatedDuration: sizeChanged ? currentMotion.sizeTransitionDuration : 0)
            }
        } catch {
            let oldPos = renderedPosition
            let positionReverted = fallback.appearance.position != oldPos
            config.appearance = fallback.appearance
            if positionReverted {
                transitionBarPosition(from: oldPos, to: fallback.appearance.position) {
                    self.refreshApps()
                    self.showUsage()
                }
            } else {
                applyOpacity()
                layoutBar()
            }
            reportError("설정 저장 실패", error)
        }
        refreshSettingsWindowIfOpen()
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
        sender.notifyTrackStep(sender.doubleValue)
    }

    @objc func opacitySliderMoved(_ sender: MenuSlider) {
        sender.notifyTrackStep(sender.doubleValue)
    }

    func makeSliderMenuItem(title: String, value: Double, min: Double, max: Double,
                            format: @escaping (Double) -> String,
                            action: Selector,
                            onJumpChange: ((Double) -> Void)? = nil,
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
        if let onJumpChange {
            slider.onPressJump = { next in
                valueField.stringValue = format(next)
                onJumpChange(next)
            }
        }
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
        let rawResult = Result { try Config.loadWithMigrationWarning(from: configURL) }
        let result = rawResult.map(\.config)
        let migrationError: Error? = if case .success(let pair) = rawResult { pair.migrationError } else { nil }
        let outcome = evaluateConfigLoad(result, configURL: configURL,
                                         previous: config, previousError: configError,
                                         hasRestoreFile: dockController.hasRestoreFile,
                                         isStartup: isStartup)
        if case .success(let loaded) = result {
            let oldPosition = renderedPosition
            let oldSize = config.appearance.iconSize
            let posChanged = !isStartup && loaded.appearance.position != oldPosition
            let sizeChanged = !isStartup && loaded.appearance.iconSize != oldSize
            if loaded.usageCommand != config.usageCommand {
                (providers, usageBroken, updatedAt, usageError) = ([], 0, nil, nil)
                usageState = UsageState()
            }
            if loaded.appearance.position != config.appearance.position {
                if popover.isShown { popover.performClose(nil) }
                closeExpandedFolder(animate: false)
            }
            let nextResourceStyle = Self.readActiveResourceStyle()
            if nextResourceStyle != resourceStyle {
                resourceStyle = nextResourceStyle
                bar.arrangedSubviews.forEach { $0.removeFromSuperview() }
                recentPlate = nil
                recentSignature = []
                minimizedPlate = nil
                minimizedSignature = []
                stacksPlate = nil
                renderedStacks = []
                widgetPlates = []
                widgetPagerView = nil
                renderedWidgetPlanSignature = ""
                shown = []
            }
            (config, configError, lastError) = (loaded, nil, nil)
            if let migrationError {
                reportError("설정 병합 저장 실패(메모리에만 적용됨)", migrationError)
            }
            applySyncAction(outcome.syncAction, alertOnFailure: !isStartup)
            syncStartAtLogin()
            if posChanged {
                transitionBarPosition(from: oldPosition, to: loaded.appearance.position) {
                    self.refreshApps()
                    self.showUsage()
                    self.syncWidgetControllers()
                    self.applyOpacity()
                    self.syncSmartHideTimer()
                }
            } else {
                refreshApps()
                showUsage()
                syncWidgetControllers()
                applyOpacity()
                performLayoutBar(animatedDuration: sizeChanged ? currentMotion.sizeTransitionDuration : 0)
                if !isStartup {
                    syncSmartHideTimer()
                    evaluateAutoHide(at: currentPointerLocation())
                }
            }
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
        refreshSettingsWindowIfOpen()
    }

    @objc func reloadConfig() {
        applyConfigLoad(isStartup: false)
    }

    @objc func openConfig() { NSWorkspace.shared.open(configURL) }
    @objc func quit() { NSApp.terminate(nil) }
}

@MainActor extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ targetMenu: NSMenu) {
        openMenus.insert(ObjectIdentifier(targetMenu))
        autoHideTimers.cancelTransitionTimers()
    }

    func menuDidClose(_ targetMenu: NSMenu) {
        openMenus.remove(ObjectIdentifier(targetMenu))
        if openMenus.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.evaluateAutoHide(at: self.currentPointerLocation())
            }
        }
    }

    private func makeHideModeMenuItem() -> NSMenuItem {
        let hideModeItem = NSMenuItem(title: DockHideMode.settingTitle, action: nil, keyEquivalent: "")
        let hideModeMenu = NSMenu(title: DockHideMode.settingTitle)
        hideModeMenu.autoenablesItems = false
        for mode in DockHideMode.allCases {
            let sub = NSMenuItem(title: mode.label, action: #selector(changeHideMode(_:)), keyEquivalent: "")
            sub.target = self
            sub.representedObject = mode.rawValue
            sub.toolTip = mode.modeDescription
            sub.state = config.appearance.hideMode == mode ? .on : .off
            sub.isEnabled = configError == nil
            hideModeMenu.addItem(sub)
        }
        hideModeItem.submenu = hideModeMenu
        hideModeItem.isEnabled = configError == nil
        return hideModeItem
    }

    private func makeWidgetsPerSetMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "세트당 위젯", action: nil, keyEquivalent: "")
        let subMenu = NSMenu(title: "세트당 위젯")
        subMenu.autoenablesItems = false
        for option in WidgetsPerSet.allCases {
            let sub = NSMenuItem(title: option.label, action: #selector(setWidgetsPerSetFromMenu(_:)), keyEquivalent: "")
            sub.target = self
            sub.representedObject = option.rawValue
            sub.state = config.widgetsPerSet == option ? .on : .off
            sub.isEnabled = configError == nil
            subMenu.addItem(sub)
        }
        item.submenu = subMenu
        item.isEnabled = configError == nil
        return item
    }

    private func makeAppContextMenuItem(_ entry: AppContextMenuEntry, appID: String, isPinned: Bool, pid: pid_t?, appPath: String?, showPID: Bool = false) -> NSMenuItem {
        let selector: Selector = switch entry.action {
        case .open: #selector(openContextApp(_:))
        case .showInFinder: #selector(showContextAppInFinder(_:))
        case .toggleKeepInDock: isPinned ? #selector(unpinContextApp(_:)) : #selector(pinContextApp(_:))
        case .toggleLoginItem: #selector(toggleContextAppLoginItem(_:))
        case .createFolder: #selector(createFolderForContextApp(_:))
        case .extractFromFolder: #selector(extractContextAppFromFolder(_:))
        case .showAllWindows: #selector(showAllContextAppWindows(_:))
        case .hide: #selector(hideContextApp(_:))
        case .unhide: #selector(unhideContextApp(_:))
        case .hideOthers: #selector(hideOtherContextApps(_:))
        case .quit: #selector(quitContextApp(_:))
        case .forceQuit: #selector(forceQuitContextApp(_:))
        }
        var title = entry.title
        if showPID, let pid, (entry.action == .quit || entry.action == .forceQuit) {
            title = "\(entry.title) (PID \(pid))"
        }
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        switch entry.action {
        case .showAllWindows, .hide, .unhide, .hideOthers, .quit, .forceQuit:
            item.representedObject = AppActionPayload(appID: appID, pid: pid)
        default:
            item.representedObject = appID
        }
        if entry.action == .toggleLoginItem {
            if let appPath, let known = knownLoginItemPaths {
                item.state = known.contains(appPath) ? .on : .off
            } else {
                item.state = .mixed
                item.title = "로그인 시 열기 (상태 미확인)"
            }
        } else {
            item.state = entry.isChecked ? .on : .off
        }
        item.isEnabled = entry.isEnabled
        if entry.isAlternate {
            item.isAlternate = true
            item.keyEquivalentModifierMask = [.option]
        }
        return item
    }

    func menuNeedsUpdate(_ targetMenu: NSMenu) {
        suppressNextFolderToggle = nil
        hideNameBalloon()
        targetMenu.appearance = NSApp.effectiveAppearance  // 어두운 막대 창이 아니라 시스템 외형을 따른다
        targetMenu.removeAllItems()
        if let stackMenu = targetMenu as? StackIconMenu, config.stacks.indices.contains(stackMenu.stackIndex) {
            let stackObj = config.stacks[stackMenu.stackIndex]
            let sortItem = NSMenuItem(title: "정렬 기준", action: nil, keyEquivalent: "")
            let sortMenu = NSMenu(title: "정렬 기준")
            sortMenu.autoenablesItems = false
            for sort in StackSortBy.allCases {
                let sub = NSMenuItem(title: sort.label, action: #selector(setStackSortBy(_:)), keyEquivalent: "")
                sub.target = self
                sub.representedObject = ["\(stackMenu.stackIndex)", sort.rawValue]
                sub.state = stackObj.sortBy == sort ? .on : .off
                sub.isEnabled = configError == nil
                sortMenu.addItem(sub)
            }
            sortItem.submenu = sortMenu
            targetMenu.addItem(sortItem)

            let viewItem = NSMenuItem(title: "보기 방식", action: nil, keyEquivalent: "")
            let viewMenu = NSMenu(title: "보기 방식")
            viewMenu.autoenablesItems = false
            for mode in StackViewMode.allCases {
                let sub = NSMenuItem(title: mode.label, action: #selector(setStackViewMode(_:)), keyEquivalent: "")
                sub.target = self
                sub.representedObject = ["\(stackMenu.stackIndex)", mode.rawValue]
                sub.state = stackObj.viewMode == mode ? .on : .off
                sub.isEnabled = configError == nil
                viewMenu.addItem(sub)
            }
            viewItem.submenu = viewMenu
            targetMenu.addItem(viewItem)

            let openItem = NSMenuItem(title: "Finder 에서 열기", action: #selector(openStackInFinder(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = stackMenu.stackIndex
            targetMenu.addItem(openItem)

            let removeItem = NSMenuItem(title: "Dock 에서 제거", action: #selector(removeFolderStack(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.representedObject = stackMenu.stackIndex
            removeItem.isEnabled = configError == nil
            targetMenu.addItem(removeItem)
            targetMenu.addItem(.separator())
        }
        if let widgetMenu = targetMenu as? WidgetContextMenu {
            let kind = widgetMenu.kind
            let norm = normalizeWidgetItems(config.widgets)
            let idx = norm.firstIndex(where: { $0.type == kind }) ?? 0

            let hideItem = NSMenuItem(title: "\(kind.label) 위젯 끄기", action: #selector(toggleWidgetFromMenu(_:)), keyEquivalent: "")
            hideItem.target = self
            hideItem.representedObject = kind.rawValue
            hideItem.isEnabled = configError == nil
            targetMenu.addItem(hideItem)

            let earlierItem = NSMenuItem(title: "앞으로 이동", action: #selector(moveWidgetEarlierFromMenu(_:)), keyEquivalent: "")
            earlierItem.target = self
            earlierItem.representedObject = kind.rawValue
            earlierItem.isEnabled = configError == nil && idx > 0
            targetMenu.addItem(earlierItem)

            let laterItem = NSMenuItem(title: "뒤로 이동", action: #selector(moveWidgetLaterFromMenu(_:)), keyEquivalent: "")
            laterItem.target = self
            laterItem.representedObject = kind.rawValue
            laterItem.isEnabled = configError == nil && idx < norm.count - 1
            targetMenu.addItem(laterItem)
            targetMenu.addItem(.separator())
        }
        if targetMenu is TrashIconMenu {
            let openItem = NSMenuItem(title: "열기", action: #selector(openTrash), keyEquivalent: "")
            openItem.target = self
            targetMenu.addItem(openItem)
            let state = trashState(at: trashURL)
            let emptyItem = NSMenuItem(title: "휴지통 비우기…", action: #selector(emptyTrash), keyEquivalent: "")
            emptyItem.target = self
            emptyItem.isEnabled = state != .empty
            targetMenu.addItem(emptyItem)
            targetMenu.addItem(.separator())
        }
        if let folderMenu = targetMenu as? FolderIconMenu {
            let openItem = NSMenuItem(title: "폴더 열기", action: #selector(openContextFolder), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = folderMenu.location
            targetMenu.addItem(openItem)
            targetMenu.addItem(.separator())
        }
        if let appItemMenu = targetMenu as? AppIconMenu {
            let instances = runningApps(for: appItemMenu.appID)
            let running = runningApp(for: appItemMenu.appID, preferredPID: appItemMenu.pid)
            let url = appURL(for: appItemMenu.appID)
            let targetPID = running?.processIdentifier
            let multipleInstances = instances.count > 1
            if multipleInstances, let targetPID {
                let instHeader = NSMenuItem(title: "실행 중 인스턴스 \(instances.count)개 (PID \(targetPID))", action: nil, keyEquivalent: "")
                instHeader.isEnabled = false
                targetMenu.addItem(instHeader)
            }
            if let running {
                if isAccessibilityTrusted() {
                    let wins = cachedWindowsByPID[running.processIdentifier] ?? []
                    if !wins.isEmpty {
                        for win in wins.prefix(12) {
                            let labelText = win.title.isEmpty ? "(제목 없음)" : win.title
                            let prefix = win.isMinimized ? "◇ " : ""
                            let winItem = NSMenuItem(title: prefix + labelText, action: #selector(selectContextWindow(_:)), keyEquivalent: "")
                            winItem.target = self
                            winItem.representedObject = AXWindowHandle(snapshot: win)
                            targetMenu.addItem(winItem)
                        }
                        targetMenu.addItem(.separator())
                    }
                } else {
                    let hint = NSMenuItem(
                        title: AccessibilityPermissionUI.appMenuHintTitle,
                        action: #selector(openAccessibilitySettings),
                        keyEquivalent: ""
                    )
                    hint.target = self
                    hint.isEnabled = true
                    targetMenu.addItem(hint)
                    targetMenu.addItem(.separator())
                }
            }
            let spec = appContextMenuSpec(
                appID: appItemMenu.appID,
                isPinned: appItemMenu.isPinned,
                inFolder: appItemMenu.inFolder != nil,
                isRunning: running != nil,
                isHidden: running?.isHidden ?? false,
                hasURL: url != nil,
                configEditable: configError == nil
            )
            if !spec.options.isEmpty {
                let optionsItem = NSMenuItem(title: "옵션", action: nil, keyEquivalent: "")
                let optionsSubmenu = NSMenu(title: "옵션")
                optionsSubmenu.autoenablesItems = false
                for entry in spec.options {
                    optionsSubmenu.addItem(makeAppContextMenuItem(entry, appID: appItemMenu.appID, isPinned: appItemMenu.isPinned, pid: targetPID, appPath: url?.path))
                }
                optionsItem.submenu = optionsSubmenu
                targetMenu.addItem(optionsItem)
            }
            if !spec.actions.isEmpty {
                if !spec.options.isEmpty { targetMenu.addItem(.separator()) }
                for entry in spec.actions {
                    targetMenu.addItem(makeAppContextMenuItem(entry, appID: appItemMenu.appID, isPinned: appItemMenu.isPinned, pid: targetPID, appPath: url?.path, showPID: multipleInstances))
                }
            }
            targetMenu.addItem(.separator())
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
        if !(targetMenu is AppIconMenu) && !(targetMenu is FolderIconMenu) && !(targetMenu is TrashIconMenu) && !(targetMenu is StackIconMenu) && !(targetMenu is WidgetContextMenu) {
            let snapshot = config
            let sizeItem = makeSliderMenuItem(
                title: "크기",
                value: Double(config.appearance.iconSize),
                min: Double(Appearance.minIconSize),
                max: Double(Appearance.maxIconSize),
                format: { "\(Int($0.rounded()))" },
                action: #selector(sizeSliderMoved(_:)),
                onJumpChange: { [weak self] val in
                    guard let self else { return }
                    let prev = self.config.appearance.iconSize
                    let next = Appearance.clampIconSize(CGFloat(val.rounded()))
                    self.config.appearance.iconSize = next
                    let dur = abs(next - prev) >= 4 ? self.currentMotion.sizeTransitionDuration : 0
                    self.performLayoutBar(animatedDuration: dur)
                },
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
                value: Appearance.transparencyPercent(fromOpacity: config.appearance.opacity),
                min: 0,
                max: Appearance.transparencyPercent(fromOpacity: Appearance.minOpacity),
                format: { "\(Int($0.rounded()))%" },
                action: #selector(opacitySliderMoved(_:)),
                onLiveChange: { [weak self] val in
                    guard let self else { return }
                    self.config.appearance.opacity = Appearance.opacity(fromTransparencyPercent: val)
                    self.applyOpacity()
                },
                onCommitValue: { [weak self] val in
                    guard let self else { return }
                    let finalOpacity = Appearance.opacity(fromTransparencyPercent: val)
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

            targetMenu.addItem(makeHideModeMenuItem())

            let magItem = NSMenuItem(title: "확대", action: #selector(toggleMagnification), keyEquivalent: "")
            magItem.target = self
            magItem.state = config.appearance.magnification ? .on : .off
            magItem.isEnabled = configError == nil
            targetMenu.addItem(magItem)

            let widgetsItem = NSMenuItem(title: "위젯", action: nil, keyEquivalent: "")
            let widgetsSubmenu = NSMenu(title: "위젯")
            widgetsSubmenu.autoenablesItems = false
            for entry in normalizeWidgetItems(config.widgets) {
                let sub = NSMenuItem(title: entry.type.label, action: #selector(toggleWidgetFromMenu(_:)), keyEquivalent: "")
                sub.target = self
                sub.representedObject = entry.type.rawValue
                sub.state = entry.enabled ? .on : .off
                sub.isEnabled = configError == nil
                widgetsSubmenu.addItem(sub)
            }
            widgetsSubmenu.addItem(.separator())
            widgetsSubmenu.addItem(makeWidgetsPerSetMenuItem())
            widgetsItem.submenu = widgetsSubmenu
            widgetsItem.isEnabled = configError == nil
            targetMenu.addItem(widgetsItem)

            let addStackItem = NSMenuItem(title: "폴더 스택 추가 (다운로드 등)…", action: #selector(addFolderStack), keyEquivalent: "")
            addStackItem.target = self
            addStackItem.isEnabled = configError == nil
            targetMenu.addItem(addStackItem)
            targetMenu.addItem(.separator())
        } else {
            targetMenu.addItem(makeHideModeMenuItem())
        }
        let loginDisplay = startAtLoginMenuDisplay(
            canManage: canManageCurrentStartAtLogin,
            status: currentStartAtLoginStatus(),
            lastError: startAtLoginLastError,
            configError: configError
        )
        let loginItem = NSMenuItem(title: loginDisplay.title, action: #selector(toggleStartAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = loginDisplay.checked ? .on : .off
        loginItem.isEnabled = loginDisplay.enabled
        targetMenu.addItem(loginItem)

        let replaceItem = NSMenuItem(title: "원래 Dock 숨기기", action: #selector(toggleReplaceSystemDock), keyEquivalent: "")
        replaceItem.target = self
        replaceItem.state = config.replaceSystemDock ? .on : .off
        replaceItem.isEnabled = configError == nil
        targetMenu.addItem(replaceItem)
        targetMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "설정…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        targetMenu.addItem(settingsItem)
        for (title, action) in [("사용량 지금 갱신", #selector(refreshUsageNow)), ("설정 파일 열기", #selector(openConfig)),
                                ("설정 다시 읽기", #selector(reloadConfig)), ("Snikt 종료", #selector(quit))] {
            targetMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }
}

@MainActor extension AppDelegate: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        removeClickMonitor()
        evaluateAutoHide(at: currentPointerLocation())
    }
}

@MainActor extension AppDelegate: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) {
        commitFolderTitleIfEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelledFolderRename = true
            closeExpandedFolder(commitPendingTitle: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitFolderTitleIfEditing()
            folderPanel?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

// MARK: 위젯 4개 (음악 · 배터리 · 다음 일정 · 시계)

@MainActor extension AppDelegate {
    func isWidgetAuxiliaryView(_ view: NSView) -> Bool {
        if view === widgetPagerView { return true }
        return widgetPlates.contains { $0 === view }
    }

    func nonWidgetArrangedSubviews() -> [NSView] {
        bar.arrangedSubviews.filter { !$0.isHidden && !isWidgetAuxiliaryView($0) }
    }

    func nonWidgetBarMeasuredLength(position: DockPosition, headroom: NSEdgeInsets) -> CGFloat {
        let views = nonWidgetArrangedSubviews()
        let contentSum = views.reduce(CGFloat(0)) { acc, v in
            let sz = v.fittingSize
            return acc + (position.isVertical ? sz.height : sz.width)
        }
        let gaps = CGFloat(max(0, views.count - 1)) * bar.spacing
        let pad = position.isVertical ? (headroom.top + headroom.bottom) : (headroom.left + headroom.right)
        return contentSum + gaps + pad
    }

    func updateWidgetsForLayout(maxBarLen: CGFloat, effectiveIconSize: CGFloat, position: DockPosition, headroom: NSEdgeInsets) {
        let nonWidgetViews = nonWidgetArrangedSubviews()
        let nonWidgetLen = nonWidgetBarMeasuredLength(position: position, headroom: headroom)
        let remaining = max(0, maxBarLen - nonWidgetLen)
        let enabled = config.enabledWidgets
        var plan = planWidgetLayout(
            enabled: enabled,
            remainingLength: remaining,
            hasLeadingPlates: !nonWidgetViews.isEmpty,
            iconSize: effectiveIconSize,
            isVertical: position.isVertical,
            spacing: bar.spacing,
            currentPage: widgetPageIndex,
            widgetsPerSet: config.widgetsPerSet
        )
        widgetPageIndex = plan.activePage

        func renderPlan(_ targetPlan: WidgetLayoutPlan) {
            for plate in widgetPlates {
                bar.removeArrangedSubview(plate)
                plate.removeFromSuperview()
            }
            widgetPlates = []
            if let pager = widgetPagerView {
                bar.removeArrangedSubview(pager)
                pager.removeFromSuperview()
                widgetPagerView = nil
            }
            liveClockTimeLabel = nil
            liveClockSecondsLabel = nil
            liveClockDateLabel = nil

            guard !targetPlan.visibleWidgets.isEmpty else { return }

            let crossThickness = position.isVertical
                ? (effectiveIconSize + 20)
                : uniformHorizontalPlateHeight(forIconSize: effectiveIconSize, style: resourceStyle)

            widgetPlates = targetPlan.visibleWidgets.map { planned in
                makeWidgetPlate(
                    planned: planned,
                    iconSize: effectiveIconSize,
                    position: position,
                    crossThickness: crossThickness,
                    pageCount: targetPlan.pageCount
                )
            }
            if targetPlan.showsPager {
                let pager = WidgetPagerView(
                    pageCount: targetPlan.pageCount,
                    activePage: targetPlan.activePage,
                    isVertical: position.isVertical,
                    crossThickness: crossThickness
                )
                pager.menu = menu
                pager.onSelectPage = { [weak self] target in
                    self?.selectWidgetPage(target, pageCount: targetPlan.pageCount)
                }
                pager.onScroll = { [weak self] event in
                    self?.handleWidgetScrollEvent(event, pageCount: targetPlan.pageCount)
                }
                widgetPagerView = pager
            }

            positionAuxiliaryPlates()
            for plate in widgetPlates {
                plate.applyMetrics(iconSize: effectiveIconSize, opacity: config.appearance.opacity, resourceStyle: resourceStyle)
            }
        }

        let sig = widgetRenderSignature(plan: plan, iconSize: effectiveIconSize, position: position)
        if sig != renderedWidgetPlanSignature {
            renderedWidgetPlanSignature = sig
            renderPlan(plan)
        }

        if !widgetPlates.isEmpty {
            let actualBarLen = position.isVertical ? bar.fittingSize.height : bar.fittingSize.width
            if actualBarLen > maxBarLen + 0.5 {
                let tightened = max(0, remaining - (actualBarLen - maxBarLen) - 1)
                plan = planWidgetLayout(
                    enabled: enabled,
                    remainingLength: tightened,
                    hasLeadingPlates: !nonWidgetViews.isEmpty,
                    iconSize: effectiveIconSize,
                    isVertical: position.isVertical,
                    spacing: bar.spacing,
                    currentPage: widgetPageIndex,
                    widgetsPerSet: config.widgetsPerSet
                )
                widgetPageIndex = plan.activePage
                renderedWidgetPlanSignature = widgetRenderSignature(plan: plan, iconSize: effectiveIconSize, position: position)
                renderPlan(plan)
            }
        }
    }

    private func widgetRenderSignature(plan: WidgetLayoutPlan, iconSize: CGFloat, position: DockPosition) -> String {
        let items = plan.visibleWidgets.map { "\($0.kind.rawValue):\($0.size.rawValue):\(Int($0.mainAxisLength))" }.joined(separator: ",")
        let musicDisplay = currentMusicDisplay()
        let musicKey: String = switch musicDisplay {
        case .idle: "idle"
        case .permissionNeeded: "perm"
        case .track(let bid, _, let t, let a, let p): "\(bid)|\(p)|\(t)|\(a)"
        }
        let battKey = "\(currentBatteryDisplay.hasInternalBattery)|\(currentBatteryDisplay.percent ?? -1)|\(currentBatteryDisplay.isCharging)|\(currentBatteryDisplay.statusText)|\(currentBatteryDisplay.accessories.map { "\($0.name):\($0.percent)" }.joined(separator: ";"))"
        let calKey: String = switch currentCalendarDisplay {
        case .permissionNeeded: "perm"
        case .empty(let d, let w): "empty|\(d)|\(w)"
        case .event(let d, let w, let t, let tm): "ev|\(d)|\(w)|\(t)|\(tm)"
        }
        return "\(position.rawValue)|\(Int(iconSize))|\(resourceStyle.rawValue)|p\(plan.activePage)/\(plan.pageCount)|[\(items)]|m(\(musicKey))|b(\(battKey))|c(\(calKey))"
    }

    func selectWidgetPage(_ targetPage: Int, pageCount: Int) {
        let clamped = min(max(0, targetPage), max(0, pageCount - 1))
        guard clamped != widgetPageIndex else { return }
        widgetPageIndex = clamped
        renderedWidgetPlanSignature = ""
        layoutBar()
    }

    func handleWidgetScrollEvent(_ event: NSEvent, pageCount: Int) {
        guard pageCount > 1 else { return }
        let isMomentum = !event.momentumPhase.isEmpty
        let isBegan = event.phase.contains(.began)
        let isEnded = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if let step = widgetScrollPager.consume(
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            isBegan: isBegan,
            isEnded: isEnded,
            isMomentum: isMomentum,
            timestamp: event.timestamp
        ) {
            let next = stepWidgetPage(current: widgetPageIndex, pageCount: pageCount, delta: step)
            selectWidgetPage(next, pageCount: pageCount)
        }
    }

    func invalidateWidgetsAndRelayout() {
        renderedWidgetPlanSignature = ""
        layoutBar()
        if config.appearance.hideMode == .smart {
            refreshSmartHideOverlapAndEvaluate()
        }
    }

    // MARK: 위젯 생명주기 (꺼진 위젯은 타이머·감시·알림 구독 0)

    func syncWidgetControllers() {
        let enabledSet = Set(config.enabledWidgets)
        if enabledSet.contains(.music) {
            startMusicWidgetControllerIfNeeded()
        } else {
            stopMusicWidgetController()
        }
        if enabledSet.contains(.battery) {
            startBatteryWidgetControllerIfNeeded()
        } else {
            stopBatteryWidgetController()
        }
        if enabledSet.contains(.calendar) {
            startCalendarWidgetControllerIfNeeded()
        } else {
            stopCalendarWidgetController()
        }
        if enabledSet.contains(.clock) {
            startClockWidgetControllerIfNeeded()
        } else {
            stopClockWidgetController()
        }
        invalidateWidgetsAndRelayout()
    }

    func stopAllWidgetControllers() {
        stopMusicWidgetController()
        stopBatteryWidgetController()
        stopCalendarWidgetController()
        stopClockWidgetController()
    }

    // MARK: 1) 음악 위젯 (Music · Spotify 분산 알림 + 실행 중일 때만 AppleScript)

    func currentRunningMusicPlayerBundleIDs() -> Set<String> {
        var ids: Set<String> = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.isFinishedLaunching {
            if let bid = app.bundleIdentifier, (bid == musicAppBundleID || bid == spotifyAppBundleID) {
                ids.insert(bid)
            }
        }
        return ids
    }

    func currentMusicDisplay() -> MusicWidgetDisplay {
        resolveMusicWidgetDisplay(
            snapshots: musicSnapshots,
            runningBundleIDs: currentRunningMusicPlayerBundleIDs(),
            deniedBundleIDs: deniedMusicAutomationBundleIDs
        )
    }

    func startMusicWidgetControllerIfNeeded() {
        if musicDistributedObservers.isEmpty {
            let dnc = DistributedNotificationCenter.default()
            let musicObs = dnc.addObserver(
                forName: NSNotification.Name("com.apple.Music.playerInfo"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let parsed = parseMusicDistributedNotification(
                    bundleID: musicAppBundleID,
                    userInfo: note.userInfo ?? [:],
                    now: ProcessInfo.processInfo.systemUptime
                )
                guard let parsed else { return }
                Task { @MainActor [weak self] in
                    self?.applyMusicSnapshot(parsed)
                }
            }
            let spotifyObs = dnc.addObserver(
                forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let parsed = parseMusicDistributedNotification(
                    bundleID: spotifyAppBundleID,
                    userInfo: note.userInfo ?? [:],
                    now: ProcessInfo.processInfo.systemUptime
                )
                guard let parsed else { return }
                Task { @MainActor [weak self] in
                    self?.applyMusicSnapshot(parsed)
                }
            }
            musicDistributedObservers = [musicObs, spotifyObs]
            refreshRunningMusicPlayersViaAppleScript()
        }
    }

    func stopMusicWidgetController() {
        if !musicDistributedObservers.isEmpty {
            let dnc = DistributedNotificationCenter.default()
            for obs in musicDistributedObservers {
                dnc.removeObserver(obs)
            }
            musicDistributedObservers = []
        }
        musicSnapshots = [:]
        musicScriptInFlight = []
        deniedMusicAutomationBundleIDs.removeAll()
    }

    func applyMusicSnapshot(_ snapshot: MusicTrackSnapshot) {
        guard config.enabledWidgets.contains(.music) else { return }
        if snapshot.state == .stopped {
            musicSnapshots.removeValue(forKey: snapshot.bundleID)
        } else {
            musicSnapshots[snapshot.bundleID] = snapshot
        }
        invalidateWidgetsAndRelayout()
    }

    func handleMusicPlayerAppLaunched(bundleID: String) {
        guard config.enabledWidgets.contains(.music) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.queryMusicPlayerViaAppleScriptIfRunning(bundleID: bundleID)
        }
    }

    func handleMusicPlayerAppTerminated(bundleID: String) {
        deniedMusicAutomationBundleIDs.remove(bundleID)
        guard config.enabledWidgets.contains(.music) else { return }
        musicSnapshots.removeValue(forKey: bundleID)
        invalidateWidgetsAndRelayout()
    }

    func refreshRunningMusicPlayersViaAppleScript() {
        for bid in [musicAppBundleID, spotifyAppBundleID] {
            queryMusicPlayerViaAppleScriptIfRunning(bundleID: bid)
        }
    }

    func queryMusicPlayerViaAppleScriptIfRunning(bundleID: String) {
        let running = currentRunningMusicPlayerBundleIDs()
        guard shouldQueryMusicPlayerWithAppleScript(
            widgetEnabled: config.enabledWidgets.contains(.music),
            bundleID: bundleID,
            runningBundleIDs: running,
            deniedBundleIDs: deniedMusicAutomationBundleIDs
        ) else { return }
        guard musicScriptInFlight.insert(bundleID).inserted else { return }

        let script = """
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)"
                set st to (player state as string)
                if st is "playing" or st is "paused" then
                    set tName to (name of current track as string)
                    set tArtist to (artist of current track as string)
                    return st & "\t" & tName & "\t" & tArtist
                else
                    return "stopped\t\t"
                end if
            end tell
        end if
        return "stopped\t\t"
        """
        musicScriptQueue.async { [weak self] in
            let res = runOsascriptOffMain(source: script, timeout: 15.0)
            let parsed = parseMusicAppleScriptResult(
                output: res.output,
                errorText: res.errorText,
                bundleID: bundleID,
                now: ProcessInfo.processInfo.systemUptime
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.musicScriptInFlight.remove(bundleID)
                guard self.config.enabledWidgets.contains(.music) else { return }
                switch parsed {
                case .snapshot(let snap):
                    self.applyMusicSnapshot(snap)
                case .permissionDenied:
                    self.deniedMusicAutomationBundleIDs.insert(bundleID)
                    self.invalidateWidgetsAndRelayout()
                case .unavailable:
                    break
                }
            }
        }
    }

    func sendMusicControlAction(_ command: String, preferredBundleID: String?) {
        let running = currentRunningMusicPlayerBundleIDs()
        let targetID: String? = {
            if let pref = preferredBundleID, running.contains(pref) { return pref }
            if running.contains(musicAppBundleID) { return musicAppBundleID }
            if running.contains(spotifyAppBundleID) { return spotifyAppBundleID }
            return nil
        }()
        guard let bundleID = targetID,
              shouldQueryMusicPlayerWithAppleScript(
                  widgetEnabled: config.enabledWidgets.contains(.music),
                  bundleID: bundleID,
                  runningBundleIDs: running,
                  deniedBundleIDs: deniedMusicAutomationBundleIDs
              ) else { return }

        let script = """
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)"
                \(command)
            end tell
        end if
        """
        musicScriptQueue.async { [weak self] in
            let res = runOsascriptOffMain(source: script, timeout: 2.5)
            let parsedErr = parseMusicAppleScriptResult(output: nil, errorText: res.errorText, bundleID: bundleID)
            Task { @MainActor [weak self] in
                guard let self, self.config.enabledWidgets.contains(.music) else { return }
                if parsedErr == .permissionDenied {
                    self.deniedMusicAutomationBundleIDs.insert(bundleID)
                    self.invalidateWidgetsAndRelayout()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                        self?.queryMusicPlayerViaAppleScriptIfRunning(bundleID: bundleID)
                    }
                }
            }
        }
    }

    @objc func musicPlayPauseClicked(_ sender: NSButton) {
        let target = sender.identifier?.rawValue
        sendMusicControlAction("playpause", preferredBundleID: target)
    }

    @objc func musicPrevClicked(_ sender: NSButton) {
        let target = sender.identifier?.rawValue
        sendMusicControlAction("previous track", preferredBundleID: target)
    }

    @objc func musicNextClicked(_ sender: NSButton) {
        let target = sender.identifier?.rawValue
        sendMusicControlAction("next track", preferredBundleID: target)
    }

    func activateRunningMusicPlayer(_ bundleID: String?) {
        guard let bid = bundleID else { return }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bid && !$0.isTerminated }) {
            if app.isHidden { app.unhide() }
            app.activate(options: [.activateAllWindows])
        }
    }

    // MARK: 2) 배터리 위젯 (IOPowerSources 공개 API)

    func startBatteryWidgetControllerIfNeeded() {
        if batteryRunLoopSource == nil {
            let ptrBits = Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())
            let cb: IOPowerSourceCallbackType = { ctx in
                guard let ctx else { return }
                let rawBits = Int(bitPattern: ctx)
                Task { @MainActor in
                    guard let ptr = UnsafeMutableRawPointer(bitPattern: rawBits) else { return }
                    let me = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
                    me.refreshBatteryWidgetData()
                }
            }
            if let rawPtr = UnsafeMutableRawPointer(bitPattern: ptrBits),
               let src = IOPSNotificationCreateRunLoopSource(cb, rawPtr)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
                batteryRunLoopSource = src
            }
        }
        if batteryTimer == nil {
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshBatteryWidgetData() }
            }
            t.tolerance = 10
            RunLoop.main.add(t, forMode: .common)
            batteryTimer = t
        }
        refreshBatteryWidgetData()
    }

    func stopBatteryWidgetController() {
        if let src = batteryRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            batteryRunLoopSource = nil
        }
        batteryTimer?.invalidate()
        batteryTimer = nil
    }

    func refreshBatteryWidgetData() {
        guard config.enabledWidgets.contains(.battery) else { return }
        let next = parsePowerSourceDescriptions(readIOPowerSourceDescriptions())
        if next != currentBatteryDisplay {
            currentBatteryDisplay = next
            invalidateWidgetsAndRelayout()
        }
    }

    // MARK: 3) 다음 일정 위젯 (EventKit · 켰을 때 1회만 권한 요청)

    func currentCalendarAccessState() -> CalendarAccessState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted, .writeOnly:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func startCalendarWidgetControllerIfNeeded() {
        if calendarEventStore == nil {
            calendarEventStore = EKEventStore()
        }
        if calendarChangedObserver == nil, let store = calendarEventStore {
            calendarChangedObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshCalendarWidgetData() }
            }
        }
        if calendarTimer == nil {
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshCalendarWidgetData() }
            }
            t.tolerance = 10
            RunLoop.main.add(t, forMode: .common)
            calendarTimer = t
        }

        let access = currentCalendarAccessState()
        if shouldRequestCalendarAccess(
            widgetEnabled: config.enabledWidgets.contains(.calendar),
            accessState: access,
            alreadyRequestedInSession: didRequestCalendarAccessInSession
        ) {
            didRequestCalendarAccessInSession = true
            calendarEventStore?.requestFullAccessToEvents { [weak self] granted, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.config.enabledWidgets.contains(.calendar) else { return }
                    _ = granted
                    self.refreshCalendarWidgetData()
                }
            }
        }
        refreshCalendarWidgetData()
    }

    func stopCalendarWidgetController() {
        if let obs = calendarChangedObserver {
            NotificationCenter.default.removeObserver(obs)
            calendarChangedObserver = nil
        }
        calendarTimer?.invalidate()
        calendarTimer = nil
        calendarEventStore = nil
    }

    func refreshCalendarWidgetData() {
        guard config.enabledWidgets.contains(.calendar) else { return }
        let access = currentCalendarAccessState()
        let now = Date()
        var candidates: [CalendarEventCandidate] = []
        if access == .authorized, let store = calendarEventStore {
            let pred = store.predicateForEvents(
                withStart: now.addingTimeInterval(-12 * 3600),
                end: now.addingTimeInterval(25 * 3600),
                calendars: nil
            )
            candidates = store.events(matching: pred).map { ev in
                CalendarEventCandidate(
                    title: ev.title ?? "",
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: ev.isAllDay
                )
            }
        }
        let next = resolveCalendarWidgetDisplay(accessState: access, candidates: candidates, now: now)
        if next != currentCalendarDisplay {
            currentCalendarDisplay = next
            invalidateWidgetsAndRelayout()
        }
    }

    func openCalendarAppFromWidget() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    // MARK: 4) 시계 위젯 (권한 없음)

    func startClockWidgetControllerIfNeeded() {
        guard clockTimer == nil else { return }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshClockWidgetTick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        clockTimer = t
    }

    func stopClockWidgetController() {
        clockTimer?.invalidate()
        clockTimer = nil
        liveClockTimeLabel = nil
        liveClockSecondsLabel = nil
        liveClockDateLabel = nil
    }

    func refreshClockWidgetTick() {
        guard config.enabledWidgets.contains(.clock) else { return }
        guard let timeLbl = liveClockTimeLabel, let dateLbl = liveClockDateLabel else { return }
        let display = formatClockWidget(now: Date(), size: liveClockSize, isVertical: liveClockIsVertical)
        if timeLbl.stringValue != display.timeText {
            timeLbl.stringValue = display.timeText
        }
        if let secLbl = liveClockSecondsLabel, let sec = display.secondsText, secLbl.stringValue != sec {
            secLbl.stringValue = sec
        }
        if dateLbl.stringValue != display.dateText {
            dateLbl.stringValue = display.dateText
        }
    }

    // MARK: 위젯 판 렌더링

    private func makeSymbolIconButton(symbol: String, pointSize: CGFloat = 12, action: Selector, identifier: String?, accessibility: String) -> FirstMouseButton {
        let btn = FirstMouseButton(title: "", target: self, action: action)
        btn.isBordered = false
        btn.imagePosition = .imageOnly
        if let identifier { btn.identifier = NSUserInterfaceItemIdentifier(identifier) }
        btn.setAccessibilityLabel(accessibility)
        if let base = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibility) {
            let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
                .applying(.init(hierarchicalColor: ResourceVisualStyle.normalColor))
            btn.image = base.withSymbolConfiguration(cfg) ?? base
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 22),
            btn.heightAnchor.constraint(equalToConstant: 22),
        ])
        return btn
    }

    private func makeWidgetLeadingBadge(symbol: String, tint: NSColor, diameter: CGFloat = 32) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.cornerRadius = (diameter * 0.30).rounded()
        box.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: diameter),
            box.heightAnchor.constraint(equalToConstant: diameter),
        ])
        if let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: (diameter * 0.46).rounded(), weight: .semibold)
                .applying(.init(hierarchicalColor: ResourceVisualStyle.normalColor))
            let iv = NSImageView(image: base.withSymbolConfiguration(cfg) ?? base)
            iv.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(iv)
            NSLayoutConstraint.activate([
                iv.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                iv.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
        }
        return box
    }

    func makeWidgetPlate(planned: PlannedWidget, iconSize: CGFloat, position: DockPosition, crossThickness: CGFloat, pageCount: Int) -> BlockPlateView {
        let isVertical = position.isVertical
        // BlockPlateView 패딩(주축 24·교차축 12) + 안쪽 여백(가로: x=8·y=4 → 16·8 / 세로: x=4·y=5 → 8·10)
        let padX: CGFloat = isVertical ? 4 : 8
        let padY: CGFloat = isVertical ? 5 : 4
        let totalMainPad: CGFloat = 24 + (isVertical ? padY * 2 : padX * 2)
        let totalCrossPad: CGFloat = 12 + (isVertical ? padX * 2 : padY * 2)
        let innerMainLen = max(32, planned.mainAxisLength - totalMainPad)
        let innerCrossLen = isVertical
            ? max(36, crossThickness - totalCrossPad)
            : max(32, crossThickness - totalCrossPad)

        let box = WidgetScrollBoxView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.onScroll = { [weak self] event in
            self?.handleWidgetScrollEvent(event, pageCount: pageCount)
        }

        let content: NSView
        switch planned.kind {
        case .music:
            content = buildMusicWidgetContent(size: planned.size, isVertical: isVertical, innerCrossLen: innerCrossLen, box: box)
        case .battery:
            content = buildBatteryWidgetContent(size: planned.size, isVertical: isVertical, innerCrossLen: innerCrossLen)
        case .calendar:
            content = buildCalendarWidgetContent(size: planned.size, isVertical: isVertical, innerCrossLen: innerCrossLen, box: box)
        case .clock:
            content = buildClockWidgetContent(size: planned.size, isVertical: isVertical, innerCrossLen: innerCrossLen)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)

        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: isVertical ? innerCrossLen : innerMainLen),
            box.heightAnchor.constraint(lessThanOrEqualToConstant: isVertical ? innerMainLen : innerCrossLen),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
            content.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor),
        ])
        if isVertical {
            box.heightAnchor.constraint(equalToConstant: innerMainLen).isActive = true
        }

        let padded = inset(box, x: padX, y: padY)  // 배경 판 없이 여백만 둔다
        let wrapper = stack([padded], isVertical ? .vertical : .horizontal, spacing: 0, align: isVertical ? .centerX : .centerY)
        let plate = BlockPlateView(content: wrapper, isVertical: isVertical, opacity: config.appearance.opacity, resourceStyle: resourceStyle)
        let wMenu = WidgetContextMenu(kind: planned.kind)
        wMenu.delegate = self
        plate.menu = wMenu
        padded.menu = wMenu
        box.menu = wMenu
        return plate
    }

    private func buildMusicWidgetContent(size: WidgetDisplaySize, isVertical: Bool, innerCrossLen: CGFloat, box: WidgetScrollBoxView) -> NSView {
        let display = currentMusicDisplay()
        let badgeDiameter = min(32, max(24, innerCrossLen - 4))

        var activeBundle: String?
        let primaryStr: String
        let secondaryStr: String
        var isPlaying = false

        switch display {
        case .track(let bid, let appName, let title, let artist, let playing):
            activeBundle = bid
            primaryStr = title
            secondaryStr = artist.isEmpty ? appName : "\(artist) · \(appName)"
            isPlaying = playing
        case .permissionNeeded:
            primaryStr = "자동화 권한 필요"
            secondaryStr = "시스템 설정에서 허용"
        case .idle:
            primaryStr = "재생 중인 음악 없음"
            secondaryStr = "Music · Spotify"
        }

        box.onPrimaryClick = { [weak self] in
            self?.activateRunningMusicPlayer(activeBundle)
        }

        let compactVertical = isVertical || innerCrossLen < 38
        let titleLbl = barLabel(primaryStr, size: isVertical ? 9.5 : (compactVertical ? 11 : 12), weight: .semibold)
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subLbl = barLabel(secondaryStr, size: isVertical ? 8.5 : (compactVertical ? 9.5 : 10.5), weight: .regular)
        subLbl.lineBreakMode = .byTruncatingTail
        subLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let playBtn = makeSymbolIconButton(
            symbol: isPlaying ? "pause.fill" : "play.fill",
            pointSize: 12,
            action: #selector(musicPlayPauseClicked(_:)),
            identifier: activeBundle,
            accessibility: isPlaying ? "일시정지" : "재생"
        )
        playBtn.isEnabled = (activeBundle != nil) || !currentRunningMusicPlayerBundleIDs().isEmpty

        if isVertical {
            // 세로 막대에서는 배지를 생략해 작은 아이콘(32~39pt)에서도 제목과 재생 버튼이 판 밖으로 나가지 않게 한다.
            titleLbl.alignment = .center
            var rows: [NSView] = [titleLbl, playBtn]
            if size == .wide {
                subLbl.alignment = .center
                rows.insert(subLbl, at: 1)
            }
            return stack(rows, .vertical, spacing: 3, align: .centerX)
        }

        let badge = makeWidgetLeadingBadge(symbol: "music.note", tint: .systemPink, diameter: badgeDiameter)
        let textCol = stack([titleLbl, subLbl], .vertical, spacing: compactVertical ? 0 : 2, align: .leading)
        var controls: [NSView] = [playBtn]
        if size == .wide {
            let prevBtn = makeSymbolIconButton(symbol: "backward.fill", pointSize: 10.5, action: #selector(musicPrevClicked(_:)), identifier: activeBundle, accessibility: "이전 곡")
            let nextBtn = makeSymbolIconButton(symbol: "forward.fill", pointSize: 10.5, action: #selector(musicNextClicked(_:)), identifier: activeBundle, accessibility: "다음 곡")
            prevBtn.isEnabled = playBtn.isEnabled
            nextBtn.isEnabled = playBtn.isEnabled
            controls = [prevBtn, playBtn, nextBtn]
        }
        let controlRow = stack(controls, .horizontal, spacing: 2, align: .centerY)
        let row = stack([badge, textCol, controlRow], .horizontal, spacing: 8, align: .centerY)
        row.distribution = .fill
        textCol.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }

    private func buildBatteryWidgetContent(size: WidgetDisplaySize, isVertical: Bool, innerCrossLen: CGFloat) -> NSView {
        let b = currentBatteryDisplay
        let ringDiameter: CGFloat = isVertical ? 22 : min(34, max(24, innerCrossLen - 4))
        let ring = CircularGaugeView(
            percent: b.percent,
            isCharging: b.isCharging,
            symbolName: "laptopcomputer",
            diameter: ringDiameter
        )
        let compactCross = !isVertical && innerCrossLen < 38
        let pctStr = b.percent.map { "\($0)%" } ?? "AC"
        let pctLbl = barLabel(pctStr, size: isVertical ? 10.5 : (compactCross ? 12.5 : 14), weight: .bold)
        let statusLbl = barLabel(b.statusText, size: isVertical ? 8.5 : (compactCross ? 9.5 : 10.5), weight: .regular)
        statusLbl.lineBreakMode = .byTruncatingTail
        statusLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if isVertical {
            pctLbl.alignment = .center
            statusLbl.alignment = .center
            var rows: [NSView] = [ring, pctLbl]
            if size == .wide {
                if let firstAcc = b.accessories.first {
                    statusLbl.stringValue = "\(firstAcc.percent)% · \(b.statusText)"
                }
                rows.append(statusLbl)
            }
            return stack(rows, .vertical, spacing: 2, align: .centerX)
        }

        let textCol = stack([pctLbl, statusLbl], .vertical, spacing: compactCross ? 0 : 1, align: .leading)
        var cols: [NSView] = [ring, textCol]
        if size == .wide && !b.accessories.isEmpty {
            let accDiameter = min(22, max(18, innerCrossLen - 16))
            for acc in b.accessories.prefix(2) {
                let miniRing = CircularGaugeView(percent: acc.percent, isCharging: false, symbolName: "dot.radiowaves.left.and.right", diameter: accDiameter)
                let accPct = barLabel("\(acc.percent)%", size: 9, weight: .medium)
                let accCol = stack([miniRing, accPct], .vertical, spacing: 0, align: .centerX)
                accCol.toolTip = "\(acc.name): \(acc.percent)%"
                cols.append(accCol)
            }
        }
        let row = stack(cols, .horizontal, spacing: 8, align: .centerY)
        textCol.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }

    private func buildCalendarWidgetContent(size: WidgetDisplaySize, isVertical: Bool, innerCrossLen: CGFloat, box: WidgetScrollBoxView) -> NSView {
        box.onPrimaryClick = { [weak self] in
            self?.openCalendarAppFromWidget()
        }

        let dayStr: String
        let weekStr: String
        let titleStr: String
        let timeStr: String

        switch currentCalendarDisplay {
        case .event(let d, let w, let t, let tm):
            dayStr = d; weekStr = w; titleStr = t; timeStr = tm
        case .empty(let d, let w):
            dayStr = d; weekStr = w; titleStr = "예정된 일정 없음"; timeStr = "오늘 · 내일"
        case .permissionNeeded:
            let now = Date()
            let df = DateFormatter(); df.locale = Locale(identifier: "ko_KR"); df.dateFormat = "d"
            let wf = DateFormatter(); wf.locale = Locale(identifier: "ko_KR"); wf.dateFormat = "E"
            dayStr = df.string(from: now); weekStr = wf.string(from: now)
            titleStr = "캘린더 권한 필요"
            timeStr = "시스템 설정에서 허용"
        }

        let badgeSize: CGFloat = isVertical ? 24 : min(34, max(24, innerCrossLen - 4))
        let compactCross = !isVertical && innerCrossLen < 38
        let badge = NSBox()  // 레이어 cgColor 와 달리 fillColor 는 외형 전환을 따른다
        badge.boxType = .custom
        badge.borderWidth = 0
        badge.contentViewMargins = .zero
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.cornerRadius = (badgeSize * 0.28).rounded()
        badge.fillColor = ResourceVisualStyle.trackColor.withAlphaComponent(0.12)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: badgeSize),
            badge.heightAnchor.constraint(equalToConstant: badgeSize),
        ])
        let wLbl = barLabel(weekStr, size: (isVertical || compactCross) ? 7.5 : 9, weight: .bold, color: ResourceVisualStyle.criticalColor)
        let dLbl = barLabel(dayStr, size: (isVertical || compactCross) ? 10.5 : 13, weight: .bold)
        let badgeStack = stack([wLbl, dLbl], .vertical, spacing: -1, align: .centerX)
        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(badgeStack)
        NSLayoutConstraint.activate([
            badgeStack.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            badgeStack.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let titleLbl = barLabel(titleStr, size: isVertical ? 9.5 : (compactCross ? 11 : 12), weight: .semibold)
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subLbl = barLabel(timeStr, size: isVertical ? 8.5 : (compactCross ? 9.5 : 10.5), weight: .regular)
        subLbl.lineBreakMode = .byTruncatingTail
        subLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if isVertical {
            titleLbl.alignment = .center
            subLbl.alignment = .center
            var rows: [NSView] = [badge, titleLbl]
            if size == .wide { rows.append(subLbl) }
            return stack(rows, .vertical, spacing: 2, align: .centerX)
        }

        let textCol = stack([titleLbl, subLbl], .vertical, spacing: compactCross ? 0 : 2, align: .leading)
        textCol.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack([badge, textCol], .horizontal, spacing: 8, align: .centerY)
    }

    private func buildClockWidgetContent(size: WidgetDisplaySize, isVertical: Bool, innerCrossLen: CGFloat) -> NSView {
        let display = formatClockWidget(now: Date(), size: size, isVertical: isVertical)
        let compactCross = !isVertical && innerCrossLen < 38
        let timeFontSize: CGFloat = isVertical ? 11.0 : (compactCross ? 14.5 : (size == .wide ? 16.5 : 17.5))
        let timeLbl = barLabel(display.timeText, size: timeFontSize, weight: .semibold)
        let dateLbl = barLabel(display.dateText, size: isVertical ? 8.5 : (compactCross ? 9.5 : 10.5), weight: .regular)
        dateLbl.lineBreakMode = .byTruncatingTail

        liveClockTimeLabel = timeLbl
        liveClockSecondsLabel = nil
        liveClockDateLabel = dateLbl
        liveClockSize = size
        liveClockIsVertical = isVertical

        if isVertical {
            timeLbl.alignment = .center
            dateLbl.alignment = .center
            if let sec = display.secondsText {
                let secLbl = barLabel(sec, size: 9.0, weight: .medium)
                secLbl.alignment = .center
                liveClockSecondsLabel = secLbl
                return stack([timeLbl, secLbl, dateLbl], .vertical, spacing: 1, align: .centerX)
            }
            return stack([timeLbl, dateLbl], .vertical, spacing: 2, align: .centerX)
        }
        return stack([timeLbl, dateLbl], .vertical, spacing: compactCross ? 0 : 1, align: .centerX)
    }

    // MARK: 위젯 설정 변경 액션 (메뉴·설정 창 공용)

    func commitWidgets(_ transform: @escaping ([WidgetItem]) -> [WidgetItem]) {
        guard configError == nil else { return }
        let snapshot = config
        do {
            let updated = try Config.update(at: configURL, fallback: snapshot, .widgets(transform))
            config.widgets = updated.widgets
            lastError = nil
            syncWidgetControllers()
        } catch {
            config.widgets = snapshot.widgets
            reportError("위젯 설정 저장 실패", error)
        }
        refreshSettingsWindowIfOpen()
    }

    func commitWidgetsPerSet(_ next: WidgetsPerSet) {
        guard configError == nil, next != config.widgetsPerSet else {
            refreshSettingsWindowIfOpen()
            return
        }
        let snapshot = config
        do {
            let updated = try Config.update(at: configURL, fallback: snapshot, .widgetsPerSet(next))
            config.widgetsPerSet = updated.widgetsPerSet
            lastError = nil
            invalidateWidgetsAndRelayout()
        } catch {
            config.widgetsPerSet = snapshot.widgetsPerSet
            reportError("위젯 설정 저장 실패", error)
        }
        refreshSettingsWindowIfOpen()
    }

    @objc func setWidgetsPerSetFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let next = WidgetsPerSet(rawValue: raw) else { return }
        commitWidgetsPerSet(next)
    }

    @objc func toggleWidgetFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let kind = WidgetKind(rawValue: raw) else { return }
        commitWidgets { togglingWidgetEnabled(kind, in: $0) }
    }

    @objc func moveWidgetEarlierFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let kind = WidgetKind(rawValue: raw) else { return }
        commitWidgets { movingWidget(kind, by: -1, in: $0) }
    }

    @objc func moveWidgetLaterFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let kind = WidgetKind(rawValue: raw) else { return }
        commitWidgets { movingWidget(kind, by: 1, in: $0) }
    }

    // MARK: 설정 창 연동 (우클릭 메뉴와 동일 저장소·적용 경로)

    func makeSettingsSnapshot() -> SettingsWindowSnapshot {
        let envOverride = ResourceStyle.parse(ProcessInfo.processInfo.environment["SNIKT_RESOURCE_STYLE"]) != nil
        return buildSettingsWindowSnapshot(
            config: config,
            configError: configError,
            resourceStyle: resourceStyle,
            resourceStyleOverriddenByEnv: envOverride,
            canManageStartAtLogin: canManageCurrentStartAtLogin,
            startAtLoginStatus: currentStartAtLoginStatus(),
            startAtLoginLastError: startAtLoginLastError,
            discoveredProviders: providers,
            accessibilityTrusted: isAccessibilityTrusted()
        )
    }

    @objc func openSettingsWindow() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(delegate: self)
        }
        settingsWindowController?.show()
    }

    func refreshSettingsWindowIfOpen() {
        guard let ctrl = settingsWindowController, ctrl.window.isVisible else { return }
        ctrl.refreshControls()
    }

    func applyPositionFromSettings(_ nextPos: DockPosition) {
        guard configError == nil, nextPos != config.appearance.position else { return }
        let snapshot = config
        commitAppearance({ var a = $0; a.position = nextPos; return a }, fallback: snapshot)
    }

    func applyHideModeFromSettings(_ nextMode: DockHideMode) {
        guard configError == nil, nextMode != config.appearance.hideMode else { return }
        let snapshot = config
        config.appearance.hideMode = nextMode
        commitAppearance({ var a = $0; a.hideMode = nextMode; return a }, fallback: snapshot)
        syncSmartHideTimer()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.evaluateAutoHide(at: self.currentPointerLocation())
        }
    }

    func applyResourceStyleFromSettings(_ nextStyle: ResourceStyle) {
        let envOverride = ResourceStyle.parse(ProcessInfo.processInfo.environment["SNIKT_RESOURCE_STYLE"]) != nil
        guard !envOverride, nextStyle != resourceStyle else {
            refreshSettingsWindowIfOpen()
            return
        }
        let isolatedSupport = !(ProcessInfo.processInfo.environment["SNIKT_SUPPORT_DIR"] ?? "").isEmpty
        if !isolatedSupport {
            savePersistedResourceStyle(nextStyle, defaults: .standard)
            let domain = sniktDefaultsDomain as CFString
            CFPreferencesSetAppValue(resourceStyleDefaultsKey as CFString, nextStyle.rawValue as CFString, domain)
            CFPreferencesAppSynchronize(domain)
        }
        resourceStyle = nextStyle
        bar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        recentPlate = nil
        recentSignature = []
        minimizedPlate = nil
        minimizedSignature = []
        stacksPlate = nil
        renderedStacks = []
        widgetPlates = []
        widgetPagerView = nil
        renderedWidgetPlanSignature = ""
        shown = []
        refreshApps()
        showUsage()
        applyOpacity()
        syncWidgetControllers()
        layoutBar()
        refreshSettingsWindowIfOpen()
    }
}

// MARK: 설정 창 (0.9)

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    weak var delegate: AppDelegate?
    let window: NSWindow

    private let scrollView = NSScrollView()
    private let docView = FlippedDocumentView()
    private let errorBannerBox = NSBox()
    private let errorBannerLabel = NSTextField(wrappingLabelWithString: "")

    private let sizeSlider: MenuSlider
    private let sizeValueLabel = label("44pt", size: 12, color: .secondaryLabelColor)
    private var sizeDragSnapshot: Config?
    private var isAdjustingSliders = false

    private let opacitySlider: MenuSlider
    private let opacityValueLabel = label("0%", size: 12, color: .secondaryLabelColor)
    private var opacityDragSnapshot: Config?

    private let positionSegment: NSSegmentedControl
    private let hideModeSegment: NSSegmentedControl
    private let hideModeDescriptionLabel = NSTextField(labelWithString: "")
    private let magnificationCheck: NSButton
    private let resourceStyleSegment: NSSegmentedControl
    private let widgetsPerSetSegment: NSSegmentedControl

    private let widgetsRowsStack = stack([], .vertical, spacing: 6, align: .leading)
    private let stacksRowsStack = stack([], .vertical, spacing: 8, align: .leading)
    private let addStackButton: NSButton
    private let providersRowsStack = stack([], .vertical, spacing: 6, align: .leading)
    private let refreshUsageButton: NSButton

    private let accessibilityStatusLabel = NSTextField(labelWithString: "")
    private let accessibilityAllowButton: NSButton
    private let accessibilityDetailLabel = NSTextField(labelWithString: "")
    private var accessibilityHintRow: NSView?
    private let startAtLoginCheck: NSButton
    private let replaceDockCheck: NSButton

    init(delegate: AppDelegate) {
        self.delegate = delegate
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Snikt 설정"
        win.minSize = NSSize(width: 500, height: 460)
        win.isReleasedWhenClosed = false
        win.center()
        self.window = win

        self.sizeSlider = MenuSlider(value: 44, minValue: Double(Appearance.minIconSize), maxValue: Double(Appearance.maxIconSize), target: nil, action: nil)
        self.opacitySlider = MenuSlider(value: 0, minValue: 0, maxValue: Appearance.transparencyPercent(fromOpacity: Appearance.minOpacity), target: nil, action: nil)
        self.positionSegment = NSSegmentedControl(labels: DockPosition.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        self.hideModeSegment = NSSegmentedControl(labels: DockHideMode.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        self.magnificationCheck = NSButton(checkboxWithTitle: "마우스 올릴 때 아이콘 확대", target: nil, action: nil)
        self.resourceStyleSegment = NSSegmentedControl(labels: ResourceStyle.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        self.widgetsPerSetSegment = NSSegmentedControl(labels: WidgetsPerSet.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
        self.addStackButton = NSButton(title: "폴더 스택 추가…", target: nil, action: nil)
        self.refreshUsageButton = NSButton(title: "사용량 지금 갱신", target: nil, action: nil)
        self.accessibilityAllowButton = NSButton(title: AccessibilityPermissionUI.allowButtonTitle, target: nil, action: nil)
        self.startAtLoginCheck = NSButton(checkboxWithTitle: "로그인 시 자동 시작", target: nil, action: nil)
        self.replaceDockCheck = NSButton(checkboxWithTitle: "원래 Dock 숨기기", target: nil, action: nil)

        super.init()
        win.delegate = self
        setupUI()
        refreshControls()
    }

    func show() {
        refreshControls()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        delegate?.refreshMinimizedWindows()
        refreshControls()
    }

    func captureFullContentPNG(to url: URL) throws {
        refreshControls()
        let targetWidth: CGFloat = 540
        docView.layoutSubtreeIfNeeded()
        let fittingHeight = max(640, ceil(docView.fittingSize.height) + 8)
        window.setContentSize(NSSize(width: targetWidth, height: fittingHeight))
        guard let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let bounds = contentView.bounds
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        contentView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: url, options: .atomic)
        }
    }

    private func makeSectionCard(title: String, rows: [NSView]) -> NSView {
        let header = NSTextField(labelWithString: title)
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        header.textColor = .labelColor

        let cardBody = stack(rows, .vertical, spacing: 10, align: .leading)
        cardBody.translatesAutoresizingMaskIntoConstraints = false

        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = 14
        glass.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(glass)
        container.addSubview(cardBody)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            glass.topAnchor.constraint(equalTo: container.topAnchor),
            glass.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            cardBody.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            cardBody.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            cardBody.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            cardBody.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])

        let section = stack([header, container], .vertical, spacing: 6, align: .leading)
        container.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    private func makeLabeledRow(_ title: String, control: NSView, trailing: NSView? = nil) -> NSView {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 12.5)
        lbl.widthAnchor.constraint(equalToConstant: 108).isActive = true
        var items: [NSView] = [lbl, control]
        if let trailing { items.append(trailing) }
        return stack(items, .horizontal, spacing: 10, align: .centerY)
    }

    private func makeIndentedDetailRow(_ detailView: NSView) -> NSView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 108).isActive = true
        spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return stack([spacer, detailView], .horizontal, spacing: 10, align: .centerY)
    }

    private func setupUI() {
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeSliderAction(_:))
        sizeSlider.isContinuous = true
        sizeSlider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        sizeValueLabel.alignment = .right
        sizeValueLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true

        sizeSlider.onPressJump = { [weak self] val in
            guard let self, let d = self.delegate else { return }
            self.isAdjustingSliders = true
            if self.sizeDragSnapshot == nil { self.sizeDragSnapshot = d.config }
            let next = Appearance.clampIconSize(CGFloat(val.rounded()))
            self.sizeValueLabel.stringValue = "\(Int(next))pt"
            let prev = d.config.appearance.iconSize
            d.config.appearance.iconSize = next
            let dur = abs(next - prev) >= 4 ? d.currentMotion.sizeTransitionDuration : 0
            d.performLayoutBar(animatedDuration: dur)
        }
        sizeSlider.onDrag = { [weak self] val in
            guard let self, let d = self.delegate else { return }
            self.isAdjustingSliders = true
            if self.sizeDragSnapshot == nil { self.sizeDragSnapshot = d.config }
            let next = Appearance.clampIconSize(CGFloat(val.rounded()))
            self.sizeValueLabel.stringValue = "\(Int(next))pt"
            d.config.appearance.iconSize = next
            d.layoutBar()
        }
        sizeSlider.onCommit = { [weak self] val in
            guard let self, let d = self.delegate else { return }
            let snap = self.sizeDragSnapshot ?? d.config
            self.sizeDragSnapshot = nil
            self.isAdjustingSliders = false
            let finalSize = Appearance.clampIconSize(CGFloat(val.rounded()))
            self.sizeValueLabel.stringValue = "\(Int(finalSize))pt"
            d.config.appearance.iconSize = finalSize
            d.layoutBar()
            d.commitAppearance({ var a = $0; a.iconSize = finalSize; return a }, fallback: snap)
        }

        opacitySlider.target = self
        opacitySlider.action = #selector(opacitySliderAction(_:))
        opacitySlider.isContinuous = true
        opacitySlider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        opacityValueLabel.alignment = .right
        opacityValueLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true

        opacitySlider.onDrag = { [weak self] val in
            guard let self, let d = self.delegate else { return }
            self.isAdjustingSliders = true
            if self.opacityDragSnapshot == nil { self.opacityDragSnapshot = d.config }
            self.opacityValueLabel.stringValue = "\(Int(val.rounded()))%"
            d.config.appearance.opacity = Appearance.opacity(fromTransparencyPercent: val)
            d.applyOpacity()
        }
        opacitySlider.onCommit = { [weak self] val in
            guard let self, let d = self.delegate else { return }
            let snap = self.opacityDragSnapshot ?? d.config
            self.opacityDragSnapshot = nil
            self.isAdjustingSliders = false
            let finalOpacity = Appearance.opacity(fromTransparencyPercent: val)
            self.opacityValueLabel.stringValue = "\(Int(Appearance.transparencyPercent(fromOpacity: finalOpacity)))%"
            d.config.appearance.opacity = finalOpacity
            d.applyOpacity()
            d.commitAppearance({ var a = $0; a.opacity = finalOpacity; return a }, fallback: snap)
        }

        positionSegment.target = self
        positionSegment.action = #selector(positionChanged(_:))
        hideModeSegment.target = self
        hideModeSegment.action = #selector(hideModeChanged(_:))
        magnificationCheck.target = self
        magnificationCheck.action = #selector(magnificationToggled(_:))
        resourceStyleSegment.target = self
        resourceStyleSegment.action = #selector(resourceStyleChanged(_:))
        widgetsPerSetSegment.target = self
        widgetsPerSetSegment.action = #selector(widgetsPerSetChanged(_:))

        addStackButton.target = self
        addStackButton.action = #selector(addStackClicked)
        refreshUsageButton.target = self
        refreshUsageButton.action = #selector(refreshUsageClicked)
        accessibilityAllowButton.target = self
        accessibilityAllowButton.action = #selector(allowAccessibilityClicked)
        accessibilityAllowButton.controlSize = .small
        startAtLoginCheck.target = self
        startAtLoginCheck.action = #selector(startAtLoginClicked)
        replaceDockCheck.target = self
        replaceDockCheck.action = #selector(replaceDockClicked)

        hideModeDescriptionLabel.font = .systemFont(ofSize: 11.5)
        hideModeDescriptionLabel.textColor = .secondaryLabelColor
        accessibilityStatusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        accessibilityDetailLabel.font = .systemFont(ofSize: 11.5)
        accessibilityDetailLabel.textColor = .secondaryLabelColor

        errorBannerBox.boxType = .custom
        errorBannerBox.cornerRadius = 10
        errorBannerBox.borderWidth = 1
        errorBannerBox.borderColor = NSColor.systemRed.withAlphaComponent(0.5)
        errorBannerBox.fillColor = NSColor.systemRed.withAlphaComponent(0.12)
        errorBannerBox.contentViewMargins = NSSize(width: 12, height: 10)
        errorBannerLabel.font = .systemFont(ofSize: 12, weight: .medium)
        errorBannerLabel.textColor = .systemRed
        errorBannerLabel.preferredMaxLayoutWidth = 450
        errorBannerBox.contentView = errorBannerLabel
        errorBannerBox.isHidden = true

        let hideModeBlock = stack([
            makeLabeledRow(DockHideMode.settingTitle, control: hideModeSegment),
            makeIndentedDetailRow(hideModeDescriptionLabel),
        ], .vertical, spacing: 4, align: .leading)

        let appearanceSection = makeSectionCard(title: "모양 · 배치", rows: [
            makeLabeledRow("아이콘 크기", control: sizeSlider, trailing: sizeValueLabel),
            makeLabeledRow("유리 판 투명도", control: opacitySlider, trailing: opacityValueLabel),
            makeLabeledRow("화면 위치", control: positionSegment),
            hideModeBlock,
            makeLabeledRow("CPU·메모리 표시", control: resourceStyleSegment),
            magnificationCheck,
        ])

        let widgetsHint = NSTextField(labelWithString: "켜진 위젯은 막대 옆 별도 판에 놓이며, 세트당 위젯 수를 넘기거나 자리가 모자라면 세트별로 나뉘어 끝의 점이나 스크롤로 넘깁니다.")
        widgetsHint.font = .systemFont(ofSize: 11)
        widgetsHint.textColor = .secondaryLabelColor
        let widgetsSection = makeSectionCard(title: "위젯 (켜기/끄기 · 순서)", rows: [
            widgetsHint,
            makeLabeledRow("세트당 위젯", control: widgetsPerSetSegment),
            widgetsRowsStack,
        ])

        let stacksSection = makeSectionCard(title: "폴더 스택", rows: [
            stacksRowsStack,
            addStackButton,
        ])

        let providersSection = makeSectionCard(title: "AI 사용량 에이전트 표시", rows: [
            providersRowsStack,
            refreshUsageButton,
        ])

        let openCfgBtn = NSButton(title: "설정 파일 열기", target: self, action: #selector(openConfigClicked))
        let reloadCfgBtn = NSButton(title: "설정 다시 읽기", target: self, action: #selector(reloadConfigClicked))
        let cfgButtonsRow = stack([openCfgBtn, reloadCfgBtn], .horizontal, spacing: 8, align: .centerY)

        let axHintRow = makeIndentedDetailRow(accessibilityDetailLabel)
        accessibilityHintRow = axHintRow
        let accessibilityBlock = stack([
            makeLabeledRow(
                AccessibilityPermissionUI.settingsRowTitle,
                control: accessibilityStatusLabel,
                trailing: accessibilityAllowButton
            ),
            axHintRow,
        ], .vertical, spacing: 4, align: .leading)

        let systemSection = makeSectionCard(title: "시스템 · 설정 파일", rows: [
            accessibilityBlock,
            startAtLoginCheck,
            replaceDockCheck,
            cfgButtonsRow,
        ])

        let allSections = [errorBannerBox, appearanceSection, widgetsSection, stacksSection, providersSection, systemSection]
        let mainStack = stack(allSections, .vertical, spacing: 16, align: .leading)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        for sec in allSections {
            sec.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(mainStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = docView
        window.contentView = scrollView

        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            docView.topAnchor.constraint(equalTo: clip.topAnchor),
            docView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            mainStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 18),
            mainStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20),
            mainStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -20),
        ])
    }

    func refreshControls() {
        guard let d = delegate else { return }
        let snap = d.makeSettingsSnapshot()

        if let err = snap.configError {
            errorBannerLabel.stringValue = "설정 파일 오류로 덮어쓰기가 잠겨 있습니다. 파일을 고친 뒤 ‘설정 다시 읽기’를 누르세요.\n\(err)"
            errorBannerBox.isHidden = false
        } else {
            errorBannerBox.isHidden = true
        }

        if !isAdjustingSliders {
            sizeSlider.doubleValue = Double(snap.iconSize)
            sizeValueLabel.stringValue = "\(snap.iconSize)pt"
            opacitySlider.doubleValue = Double(snap.transparencyPercent)
            opacityValueLabel.stringValue = "\(snap.transparencyPercent)%"
        }
        sizeSlider.isEnabled = snap.isConfigEditable
        opacitySlider.isEnabled = snap.isConfigEditable

        if let posIdx = DockPosition.allCases.firstIndex(of: snap.position) {
            positionSegment.selectedSegment = posIdx
        }
        positionSegment.isEnabled = snap.isConfigEditable

        if let hideIdx = DockHideMode.allCases.firstIndex(of: snap.hideMode) {
            hideModeSegment.selectedSegment = hideIdx
        }
        hideModeSegment.isEnabled = snap.isConfigEditable
        hideModeDescriptionLabel.stringValue = snap.hideModeDescription

        accessibilityStatusLabel.stringValue = snap.accessibilityStatusText
        accessibilityStatusLabel.textColor = snap.isAccessibilityTrusted ? .secondaryLabelColor : .systemOrange
        accessibilityAllowButton.title = snap.accessibilityAllowButtonTitle
        accessibilityAllowButton.isEnabled = snap.isAccessibilityAllowButtonEnabled
        if let detail = snap.accessibilityDetailText {
            accessibilityDetailLabel.stringValue = detail
            accessibilityHintRow?.isHidden = false
        } else {
            accessibilityDetailLabel.stringValue = ""
            accessibilityHintRow?.isHidden = true
        }

        magnificationCheck.state = snap.magnification ? .on : .off
        magnificationCheck.isEnabled = snap.isConfigEditable

        if let resIdx = ResourceStyle.allCases.firstIndex(of: snap.resourceStyle) {
            resourceStyleSegment.selectedSegment = resIdx
        }
        resourceStyleSegment.isEnabled = snap.isResourceStyleEditable

        startAtLoginCheck.title = snap.startAtLoginTitle
        startAtLoginCheck.state = snap.startAtLoginChecked ? .on : .off
        startAtLoginCheck.isEnabled = snap.startAtLoginEnabled

        replaceDockCheck.state = snap.replaceSystemDockChecked ? .on : .off
        replaceDockCheck.isEnabled = snap.replaceSystemDockEnabled

        if let wpsIdx = WidgetsPerSet.allCases.firstIndex(of: snap.widgetsPerSet) {
            widgetsPerSetSegment.selectedSegment = wpsIdx
        }
        widgetsPerSetSegment.isEnabled = snap.isConfigEditable

        rebuildWidgetsRows(snap: snap)
        rebuildStacksRows(snap: snap)
        rebuildProvidersRows(snap: snap)
        addStackButton.isEnabled = snap.isConfigEditable
    }

    private func rebuildWidgetsRows(snap: SettingsWindowSnapshot) {
        widgetsRowsStack.arrangedSubviews.forEach {
            widgetsRowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for (idx, item) in snap.widgets.enumerated() {
            let check = NSButton(checkboxWithTitle: item.type.label, target: self, action: #selector(widgetCheckToggled(_:)))
            check.identifier = NSUserInterfaceItemIdentifier(item.type.rawValue)
            check.state = item.enabled ? .on : .off
            check.isEnabled = snap.isConfigEditable
            check.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

            let upBtn = NSButton(title: "▲", target: self, action: #selector(widgetMoveUpClicked(_:)))
            upBtn.identifier = NSUserInterfaceItemIdentifier(item.type.rawValue)
            upBtn.controlSize = .small
            upBtn.isEnabled = snap.isConfigEditable && idx > 0

            let downBtn = NSButton(title: "▼", target: self, action: #selector(widgetMoveDownClicked(_:)))
            downBtn.identifier = NSUserInterfaceItemIdentifier(item.type.rawValue)
            downBtn.controlSize = .small
            downBtn.isEnabled = snap.isConfigEditable && idx < snap.widgets.count - 1

            let row = stack([check, upBtn, downBtn], .horizontal, spacing: 6, align: .centerY)
            widgetsRowsStack.addArrangedSubview(row)
        }
    }

    private func rebuildStacksRows(snap: SettingsWindowSnapshot) {
        stacksRowsStack.arrangedSubviews.forEach {
            stacksRowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if snap.stacks.isEmpty {
            let empty = NSTextField(labelWithString: "추가된 폴더 스택이 없습니다.")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            stacksRowsStack.addArrangedSubview(empty)
            return
        }
        for (idx, folderStack) in snap.stacks.enumerated() {
            let nameLbl = NSTextField(labelWithString: "\(folderStack.displayName) (\(folderStack.path))")
            nameLbl.font = .systemFont(ofSize: 12)
            nameLbl.lineBreakMode = .byTruncatingMiddle
            nameLbl.widthAnchor.constraint(equalToConstant: 200).isActive = true

            let sortPopup = NSPopUpButton()
            sortPopup.controlSize = .small
            sortPopup.tag = idx
            for s in StackSortBy.allCases { sortPopup.addItem(withTitle: s.label) }
            if let sIdx = StackSortBy.allCases.firstIndex(of: folderStack.sortBy) {
                sortPopup.selectItem(at: sIdx)
            }
            sortPopup.target = self
            sortPopup.action = #selector(stackSortPopupChanged(_:))
            sortPopup.isEnabled = snap.isConfigEditable

            let viewPopup = NSPopUpButton()
            viewPopup.controlSize = .small
            viewPopup.tag = idx
            for m in StackViewMode.allCases { viewPopup.addItem(withTitle: m.label) }
            if let mIdx = StackViewMode.allCases.firstIndex(of: folderStack.viewMode) {
                viewPopup.selectItem(at: mIdx)
            }
            viewPopup.target = self
            viewPopup.action = #selector(stackViewPopupChanged(_:))
            viewPopup.isEnabled = snap.isConfigEditable

            let removeBtn = NSButton(title: "제거", target: self, action: #selector(stackRemoveClicked(_:)))
            removeBtn.controlSize = .small
            removeBtn.tag = idx
            removeBtn.isEnabled = snap.isConfigEditable

            let row = stack([nameLbl, sortPopup, viewPopup, removeBtn], .horizontal, spacing: 6, align: .centerY)
            stacksRowsStack.addArrangedSubview(row)
        }
    }

    private func rebuildProvidersRows(snap: SettingsWindowSnapshot) {
        providersRowsStack.arrangedSubviews.forEach {
            providersRowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for rowInfo in snap.providerRows {
            let check = NSButton(checkboxWithTitle: rowInfo.label, target: self, action: #selector(providerCheckToggled(_:)))
            check.identifier = NSUserInterfaceItemIdentifier(rowInfo.id)
            check.state = rowInfo.isVisible ? .on : .off
            check.isEnabled = snap.isConfigEditable
            providersRowsStack.addArrangedSubview(check)
        }
    }

    // MARK: 컨트롤 액션

    @objc private func sizeSliderAction(_ sender: MenuSlider) {
        sender.notifyTrackStep(sender.doubleValue)
    }

    @objc private func opacitySliderAction(_ sender: MenuSlider) {
        sender.notifyTrackStep(sender.doubleValue)
    }

    @objc private func positionChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard DockPosition.allCases.indices.contains(idx) else { return }
        delegate?.applyPositionFromSettings(DockPosition.allCases[idx])
    }

    @objc private func hideModeChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard DockHideMode.allCases.indices.contains(idx) else { return }
        delegate?.applyHideModeFromSettings(DockHideMode.allCases[idx])
    }

    @objc private func allowAccessibilityClicked() {
        delegate?.openAccessibilitySettings()
    }

    @objc private func magnificationToggled(_ sender: NSButton) {
        delegate?.toggleMagnification()
    }

    @objc private func resourceStyleChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard ResourceStyle.allCases.indices.contains(idx) else { return }
        delegate?.applyResourceStyleFromSettings(ResourceStyle.allCases[idx])
    }

    @objc private func widgetsPerSetChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard WidgetsPerSet.allCases.indices.contains(idx) else { return }
        delegate?.commitWidgetsPerSet(WidgetsPerSet.allCases[idx])
    }

    @objc private func widgetCheckToggled(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let kind = WidgetKind(rawValue: raw) else { return }
        let enable = (sender.state == .on)
        delegate?.commitWidgets { settingWidgetEnabled(kind, enabled: enable, in: $0) }
    }

    @objc private func widgetMoveUpClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let kind = WidgetKind(rawValue: raw) else { return }
        delegate?.commitWidgets { movingWidget(kind, by: -1, in: $0) }
    }

    @objc private func widgetMoveDownClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let kind = WidgetKind(rawValue: raw) else { return }
        delegate?.commitWidgets { movingWidget(kind, by: 1, in: $0) }
    }

    @objc private func stackSortPopupChanged(_ sender: NSPopUpButton) {
        let idx = sender.tag
        let sIdx = sender.indexOfSelectedItem
        guard StackSortBy.allCases.indices.contains(sIdx) else { return }
        let chosen = StackSortBy.allCases[sIdx]
        delegate?.editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next[idx].sortBy = chosen
            return next
        }
    }

    @objc private func stackViewPopupChanged(_ sender: NSPopUpButton) {
        let idx = sender.tag
        let mIdx = sender.indexOfSelectedItem
        guard StackViewMode.allCases.indices.contains(mIdx) else { return }
        let chosen = StackViewMode.allCases[mIdx]
        delegate?.editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next[idx].viewMode = chosen
            return next
        }
    }

    @objc private func stackRemoveClicked(_ sender: NSButton) {
        let idx = sender.tag
        delegate?.editStacks { current in
            guard current.indices.contains(idx) else { return current }
            var next = current
            next.remove(at: idx)
            return next
        }
    }

    @objc private func addStackClicked() {
        delegate?.addFolderStack()
    }

    @objc private func providerCheckToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let isChecked = (sender.state == .on)
        let action = resolveSettingsProviderToggle(
            id: id,
            isChecked: isChecked,
            usageCommand: delegate?.config.usageCommand ?? [],
            discoveredProviders: delegate?.providers ?? []
        )
        switch action {
        case .setProviderHidden(let targetID, let shouldHide):
            delegate?.setProviderHidden(id: targetID, shouldHide: shouldHide)
        case .confirmEnableClaudeDirectUsage:
            sender.state = .off
            presentClaudeDirectUsageConfirmation()
        case .setClaudeDirectUsage(let enabled):
            delegate?.setClaudeDirectUsage(enabled)
        }
    }

    private func presentClaudeDirectUsageConfirmation() {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ClaudeDirectUsageUI.alertTitle
        alert.informativeText = ClaudeDirectUsageUI.warningMessage
        alert.addButton(withTitle: ClaudeDirectUsageUI.confirmButtonTitle)
        alert.addButton(withTitle: ClaudeDirectUsageUI.cancelButtonTitle)
        alert.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let enabled = applyClaudeDirectUsageConfirmation(confirmed: response == .alertFirstButtonReturn) {
                    self.delegate?.setClaudeDirectUsage(true)
                }
                if !enabled {
                    self.refreshControls()
                }
            }
        }
    }

    @objc private func refreshUsageClicked() {
        delegate?.refreshUsageNow()
    }

    @objc private func startAtLoginClicked() {
        delegate?.toggleStartAtLogin()
    }

    @objc private func replaceDockClicked() {
        delegate?.toggleReplaceSystemDock()
    }

    @objc private func openConfigClicked() {
        delegate?.openConfig()
    }

    @objc private func reloadConfigClicked() {
        delegate?.reloadConfig()
    }
}

// MARK: 전체 화면 격자형 앱 서랍

final class DrawerPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onArrowPage: ((Int) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            onEscape?()
        case 123:
            onArrowPage?(-1)
        case 124:
            onArrowPage?(1)
        default:
            super.keyDown(with: event)
        }
    }
}

final class DrawerSurfaceView: NSView {
    var onBackgroundMouseDown: ((NSEvent, NSPoint) -> Void)?
    var onHorizontalScroll: ((NSEvent) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        onBackgroundMouseDown?(event, local)
    }

    override func scrollWheel(with event: NSEvent) {
        onHorizontalScroll?(event)
    }
}

final class DrawerItemMenu: NSMenu {
    let appID: String
    let inFolderIndex: Int?
    init(appID: String, inFolderIndex: Int? = nil) {
        self.appID = appID
        self.inFolderIndex = inFolderIndex
        super.init(title: "")
        autoenablesItems = false
    }
    required init(coder: NSCoder) { fatalError() }
}

final class DrawerSearchIconView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let color = NSColor.secondaryLabelColor
        color.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 5, width: 10, height: 10))
        ring.lineWidth = 1.6
        ring.stroke()
        let handle = NSBezierPath()
        handle.move(to: NSPoint(x: 11.5, y: 6.5))
        handle.line(to: NSPoint(x: 15.5, y: 2.5))
        handle.lineWidth = 1.6
        handle.lineCapStyle = .round
        handle.stroke()
    }
}

@MainActor final class AppDrawerController: NSObject, NSTextFieldDelegate, NSMenuDelegate {
    unowned let delegate: AppDelegate

    var window: DrawerPanel?
    var rootView: DrawerSurfaceView?
    var viewportView: FlippedDocumentView?
    var pagesStripView: FlippedDocumentView?
    var searchPillView: NSView?
    var searchField: NSTextField?
    var dotsContainer: NSStackView?

    var catalog: [String: DrawerAppInfo] = [:]
    var items: [PinnedItem] = []
    var drawerFileBroken = false
    var currentPage = 0
    var pageCount = 1
    var searchQuery = ""
    var searchResults: [DrawerAppInfo] = []
    var gridMetrics = drawerGridMetrics(screenSize: CGSize(width: 1440, height: 900))

    var pageTileButtons: [[BarButton]] = []
    weak var highlightedTileButton: BarButton?
    var swipeAccumulatedX: CGFloat = 0
    var swipeAccumulatedY: CGFloat = 0
    var lockedSwipeAxis: DrawerScrollAxis?
    var isTrackpadSwiping = false
    var lastDiscreteWheelTime: TimeInterval = 0

    var openFolderGlobalIndex: Int?
    var folderOverlayCard: NSView?
    var folderTitleButton: NSButton?
    var folderTitleEditor: NSTextField?
    var isEditingFolderTitle = false
    var cancelledFolderRename = false

    var globalClickMonitor: Any?

    var isOpen: Bool { window != nil }

    init(delegate: AppDelegate) {
        self.delegate = delegate
        super.init()
    }

    func toggle() {
        if isOpen {
            close(animate: true)
        } else {
            open(animate: true)
        }
    }

    func reloadAppsAndLayout() {
        let discovered = discoverDrawerApps()
        catalog = Dictionary(uniqueKeysWithValues: discovered.map { ($0.bundleID, $0) })
        let discoveredIDs = discovered.map(\.bundleID)

        do {
            if let saved = try DrawerConfig.load(from: delegate.drawerURL) {
                let reconciled = reconciledDrawerItems(saved: saved.items, discoveredIDs: discoveredIDs)
                items = reconciled
                drawerFileBroken = false
                if reconciled != saved.items {
                    try? DrawerConfig.save(items: reconciled, to: delegate.drawerURL)
                }
            } else {
                items = reconciledDrawerItems(saved: [], discoveredIDs: discoveredIDs)
                drawerFileBroken = false
                try? DrawerConfig.save(items: items, to: delegate.drawerURL)
            }
        } catch {
            drawerFileBroken = true
            if items.isEmpty {
                items = reconciledDrawerItems(saved: [], discoveredIDs: discoveredIDs)
            } else {
                items = reconciledDrawerItems(saved: items, discoveredIDs: discoveredIDs)
            }
            NSLog("drawer.json 읽기 오류(덮어쓰지 않음): %@", error.localizedDescription)
        }
    }

    func saveLayoutIfPossible(_ nextItems: [PinnedItem]) {
        items = nextItems
        guard !drawerFileBroken else { return }
        do {
            try DrawerConfig.save(items: nextItems, to: delegate.drawerURL)
        } catch {
            drawerFileBroken = true
            delegate.reportError("앱 서랍 배치 저장 실패", error)
        }
    }

    func open(animate: Bool) {
        guard let screen = NSScreen.screens.first else { return }
        close(animate: false)
        reloadAppsAndLayout()
        searchQuery = ""
        searchResults = []
        currentPage = 0

        let screenRect = screen.frame
        let menuBarInset = max(28, screenRect.maxY - screen.visibleFrame.maxY)
        let dockPos = delegate.config.appearance.position
        let barSize = delegate.panel.frame.size
        let topInset = menuBarInset + 84
        let bottomInset: CGFloat = dockPos == .bottom ? max(112, barSize.height + 64) : 96
        let sideInset: CGFloat = dockPos.isVertical ? max(96, barSize.width + 52) : 72
        gridMetrics = drawerGridMetrics(screenSize: screenRect.size,
                                        topInset: topInset,
                                        bottomInset: bottomInset,
                                        sideInset: sideInset)

        let panel = DrawerPanel(contentRect: screenRect,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered,
                                defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.title = "앱 서랍"
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onArrowPage = { [weak self] delta in self?.stepPage(by: delta) }

        let surface = DrawerSurfaceView(frame: NSRect(origin: .zero, size: screenRect.size))
        surface.wantsLayer = true

        let blur = NSVisualEffectView(frame: surface.bounds)
        blur.autoresizingMask = [.width, .height]
        blur.blendingMode = .behindWindow
        blur.material = .fullScreenUI
        blur.state = .active
        surface.addSubview(blur)

        let scrim = NSView(frame: surface.bounds)
        scrim.autoresizingMask = [.width, .height]
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        surface.addSubview(scrim)

        let viewport = FlippedDocumentView(frame: surface.bounds)
        viewport.wantsLayer = true
        viewport.clipsToBounds = true
        surface.addSubview(viewport)

        let strip = FlippedDocumentView(frame: surface.bounds)
        strip.wantsLayer = true
        viewport.addSubview(strip)

        // 위 가운데 검색 칸
        let pillW: CGFloat = 280
        let pillH: CGFloat = 38
        let pillFrame = NSRect(x: ((screenRect.width - pillW) / 2).rounded(),
                               y: menuBarInset + 24,
                               width: pillW,
                               height: pillH)
        let pillHolder = NSView(frame: pillFrame)
        pillHolder.wantsLayer = true
        let pillGlass = NSGlassEffectView(frame: NSRect(origin: .zero, size: pillFrame.size))
        pillGlass.style = .regular
        pillGlass.cornerRadius = pillH / 2
        pillHolder.addSubview(pillGlass)

        let magIcon = DrawerSearchIconView(frame: NSRect(x: 14, y: 10, width: 18, height: 18))
        pillHolder.addSubview(magIcon)

        let field = NSTextField(frame: NSRect(x: 36, y: 7, width: pillW - 50, height: 24))
        field.placeholderString = "앱 서랍 검색"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14, weight: .regular)
        field.textColor = .labelColor
        field.delegate = self
        field.setAccessibilityLabel("앱 서랍 검색")
        pillHolder.addSubview(field)
        surface.addSubview(pillHolder)

        // 아래 가운데 쪽 점
        let dots = stack([], .horizontal, spacing: 10, align: .centerY)
        dots.wantsLayer = true
        surface.addSubview(dots)

        surface.onBackgroundMouseDown = { [weak self] event, pt in
            self?.handleBackgroundMouseDown(event, at: pt)
        }
        surface.onHorizontalScroll = { [weak self] event in
            self?.handleScrollWheel(event)
        }

        panel.contentView = surface
        self.window = panel
        self.rootView = surface
        self.viewportView = viewport
        self.pagesStripView = strip
        self.searchPillView = pillHolder
        self.searchField = field
        self.dotsContainer = dots

        rebuildPages(keepCurrentPage: false)
        installMonitors()

        let duration = animate ? delegate.currentMotion.drawerOpenCloseDuration : 0
        panel.setFrame(screenRect, display: false)
        if duration > 0 {
            panel.alphaValue = 0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
            if let layer = viewport.layer {
                let scaleAnim = CABasicAnimation(keyPath: "transform")
                scaleAnim.fromValue = Self.centeredScale(in: viewport.bounds, factor: 0.94)
                scaleAnim.toValue = CATransform3DIdentity
                scaleAnim.duration = duration
                scaleAnim.timingFunction = delegate.uiEaseOut
                layer.add(scaleAnim, forKey: "drawerZoomIn")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = delegate.uiEaseOut
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        }
    }

    static func centeredScale(in bounds: CGRect, factor: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
        t = CATransform3DScale(t, factor, factor, 1)
        t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
        return t
    }

    func close(animate: Bool) {
        commitDrawerFolderTitleIfEditing()
        closeDrawerFolderOverlay(animate: false)
        removeMonitors()
        guard let closing = window else { return }
        let closingViewport = viewportView
        window = nil
        rootView = nil
        viewportView = nil
        pagesStripView = nil
        searchPillView = nil
        searchField = nil
        dotsContainer = nil
        pageTileButtons = []
        highlightedTileButton = nil

        let duration = animate ? delegate.currentMotion.drawerOpenCloseDuration : 0
        guard duration > 0, closing.isVisible else {
            closing.orderOut(nil)
            return
        }
        closing.ignoresMouseEvents = true
        if let vp = closingViewport, let layer = vp.layer {
            let targetTransform = Self.centeredScale(in: vp.bounds, factor: 0.95)
            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = CATransform3DIdentity
            scaleAnim.toValue = targetTransform
            scaleAnim.duration = duration
            scaleAnim.timingFunction = delegate.uiEaseOut
            layer.transform = targetTransform
            layer.add(scaleAnim, forKey: "drawerZoomOut")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = delegate.uiEaseOut
            closing.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                closing.orderOut(nil)
            }
        })
    }

    func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close(animate: true)
            }
        }
    }

    func removeMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        globalClickMonitor = nil
    }

    func handleEscape() {
        if folderOverlayCard != nil {
            cancelledFolderRename = true
            closeDrawerFolderOverlay(animate: true)
            if let field = searchField { window?.makeFirstResponder(field) }
            return
        }
        close(animate: true)
    }

    func handleBackgroundMouseDown(_ event: NSEvent, at flippedPoint: NSPoint) {
        if folderOverlayCard != nil {
            handleBackgroundClick(at: flippedPoint)
            return
        }
        if let pill = searchPillView, pill.frame.contains(flippedPoint) { return }
        if let dots = dotsContainer, dots.frame.insetBy(dx: -12, dy: -12).contains(flippedPoint) { return }
        trackPageDrag(startingAt: event) { [weak self] _ in
            self?.handleBackgroundClick(at: flippedPoint)
        }
    }

    func trackPageDrag(startingAt event: NSEvent, onShortClick: @escaping (NSEvent) -> Void) {
        guard let win = window, let viewport = viewportView, let strip = pagesStripView else { return }
        let vw = viewport.bounds.width
        let startScreen = NSEvent.mouseLocation
        let startX = event.locationInWindow.x
        var lastX = startX
        var lastTime = event.timestamp
        var velocityX: CGFloat = 0
        var didDrag = false

        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { ev, stop in
            guard let ev else { return }
            switch ev.type {
            case .leftMouseDragged:
                let curX = ev.locationInWindow.x
                if !didDrag {
                    guard isDragStart(from: startScreen, to: NSEvent.mouseLocation) else { return }
                    didDrag = true
                }
                let dt = ev.timestamp - lastTime
                if dt > 0.001 {
                    let instantV = (curX - lastX) / CGFloat(dt)
                    velocityX = velocityX * 0.35 + instantV * 0.65
                    lastX = curX
                    lastTime = ev.timestamp
                }
                let dx = curX - startX
                strip.frame.origin.x = drawerPageStripOriginX(
                    currentPage: self.currentPage,
                    pageCount: self.pageCount,
                    pageWidth: vw,
                    dragOffset: dx
                )
            case .leftMouseUp:
                stop.pointee = true
                if didDrag {
                    if ev.timestamp - lastTime > 0.12 { velocityX = 0 }
                    let dx = ev.locationInWindow.x - startX
                    let target = drawerPageTurnTarget(
                        currentPage: self.currentPage,
                        pageCount: self.pageCount,
                        translationX: dx,
                        velocityX: velocityX,
                        pageWidth: vw
                    )
                    self.setPage(target, animated: true)
                } else {
                    onShortClick(ev)
                }
            default:
                break
            }
        }
    }

    func handleBackgroundClick(at flippedPoint: NSPoint) {
        if let card = folderOverlayCard {
            if !card.frame.contains(flippedPoint) {
                commitDrawerFolderTitleIfEditing()
                closeDrawerFolderOverlay(animate: true)
            }
            return
        }
        if let pill = searchPillView, pill.frame.contains(flippedPoint) { return }
        if let dots = dotsContainer, dots.frame.insetBy(dx: -12, dy: -12).contains(flippedPoint) { return }
        close(animate: true)
    }

    // MARK: 쪽 구성·검색·이동

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func rebuildPages(keepCurrentPage: Bool, previewItems: [PinnedItem]? = nil) {
        guard let viewport = viewportView, let strip = pagesStripView, let surface = rootView else { return }
        let vw = viewport.bounds.width
        let vh = viewport.bounds.height

        let displayItems: [PinnedItem]
        if isSearching {
            searchResults = filterDrawerApps(items: items, catalog: catalog, query: searchQuery)
            displayItems = searchResults.map { .app($0.bundleID) }
        } else {
            searchResults = []
            displayItems = previewItems ?? items
        }

        let pages = paginateDrawerItems(displayItems, pageCapacity: gridMetrics.pageCapacity)
        pageCount = max(1, pages.count)
        if keepCurrentPage {
            currentPage = min(max(0, currentPage), pageCount - 1)
        } else {
            currentPage = 0
        }

        strip.subviews.forEach { $0.removeFromSuperview() }
        strip.frame = NSRect(x: -CGFloat(currentPage) * vw, y: 0, width: vw * CGFloat(pageCount), height: vh)
        pageTileButtons = []

        for (pIdx, pageItems) in pages.enumerated() {
            let pageView = FlippedDocumentView(frame: NSRect(x: CGFloat(pIdx) * vw, y: 0, width: vw, height: vh))
            var buttonsOnPage: [BarButton] = []
            for (slotIdx, item) in pageItems.enumerated() {
                let globalIdx = pIdx * gridMetrics.pageCapacity + slotIdx
                let cellFrame = drawerCellFrame(slotIndex: slotIdx, metrics: gridMetrics)
                if let (cellView, btn) = makeDrawerCell(item: item, globalIndex: globalIdx, frame: cellFrame) {
                    pageView.addSubview(cellView)
                    buttonsOnPage.append(btn)
                }
            }
            strip.addSubview(pageView)
            pageTileButtons.append(buttonsOnPage)
        }

        rebuildPageDots(surfaceSize: surface.bounds.size)
    }

    func rebuildPageDots(surfaceSize: CGSize) {
        guard let dots = dotsContainer else { return }
        dots.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if pageCount <= 1 {
            dots.isHidden = true
            return
        }
        dots.isHidden = false
        for idx in 0..<pageCount {
            let btn = BarButton(title: "", target: self, action: #selector(pageDotClicked(_:)))
            btn.tag = idx
            btn.isBordered = false
            btn.wantsLayer = true
            let active = idx == currentPage
            let diameter: CGFloat = 8
            btn.frame = NSRect(x: 0, y: 0, width: 16, height: 16)
            btn.widthAnchor.constraint(equalToConstant: 16).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 16).isActive = true
            btn.image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                let dotRect = NSRect(x: (rect.width - diameter) / 2, y: (rect.height - diameter) / 2, width: diameter, height: diameter)
                NSColor.white.withAlphaComponent(active ? 0.95 : 0.32).setFill()
                NSBezierPath(ovalIn: dotRect).fill()
                return true
            }
            btn.setAccessibilityLabel("\(idx + 1)쪽")
            dots.addArrangedSubview(btn)
        }
        let fitting = dots.fittingSize
        let dockBottomReserve = delegate.config.appearance.position == .bottom ? delegate.panel.frame.height + 24 : 28
        let y = surfaceSize.height - max(52, dockBottomReserve + 22)
        dots.frame = NSRect(x: ((surfaceSize.width - fitting.width) / 2).rounded(),
                            y: y.rounded(),
                            width: fitting.width,
                            height: max(20, fitting.height))
    }

    @objc func pageDotClicked(_ sender: NSButton) {
        setPage(sender.tag, animated: true)
    }

    func stepPage(by delta: Int) {
        guard folderOverlayCard == nil else { return }
        setPage(currentPage + delta, animated: true)
    }

    func setPage(_ next: Int, animated: Bool = true) {
        guard let viewport = viewportView, let strip = pagesStripView, let surface = rootView else { return }
        let clamped = min(max(0, next), max(0, pageCount - 1))
        currentPage = clamped
        let targetX = -CGFloat(clamped) * viewport.bounds.width
        let duration = animated ? delegate.currentMotion.drawerPageSlideDuration : 0
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = delegate.uiEaseOut
                strip.animator().setFrameOrigin(NSPoint(x: targetX, y: 0))
            }
        } else {
            strip.frame.origin.x = targetX
        }
        rebuildPageDots(surfaceSize: surface.bounds.size)
    }

    func handleScrollWheel(_ event: NSEvent) {
        guard folderOverlayCard == nil,
              let viewport = viewportView, let strip = pagesStripView else { return }
        let vw = viewport.bounds.width
        if event.momentumPhase != [] { return }

        if event.phase == .began || event.phase == .changed {
            if event.phase == .began {
                swipeAccumulatedX = 0
                swipeAccumulatedY = 0
                lockedSwipeAxis = nil
                isTrackpadSwiping = true
            }
            guard isTrackpadSwiping else { return }
            swipeAccumulatedX += event.scrollingDeltaX
            swipeAccumulatedY += event.scrollingDeltaY
            lockedSwipeAxis = lockedDrawerScrollAxis(current: lockedSwipeAxis,
                                                     deltaX: swipeAccumulatedX,
                                                     deltaY: swipeAccumulatedY)
            let primary = drawerScrollDelta(for: lockedSwipeAxis,
                                            deltaX: swipeAccumulatedX,
                                            deltaY: swipeAccumulatedY)
            strip.frame.origin.x = drawerPageStripOriginX(
                currentPage: currentPage,
                pageCount: pageCount,
                pageWidth: vw,
                dragOffset: primary
            )
        } else if event.phase == .ended || event.phase == .cancelled {
            guard isTrackpadSwiping else { return }
            isTrackpadSwiping = false
            let nextPage = event.phase == .ended
                ? drawerScrollTurnTarget(
                    currentPage: currentPage,
                    pageCount: pageCount,
                    totalDeltaX: swipeAccumulatedX,
                    totalDeltaY: swipeAccumulatedY,
                    pageWidth: vw,
                    isMomentum: false,
                    lockedAxis: lockedSwipeAxis
                )
                : currentPage
            swipeAccumulatedX = 0
            swipeAccumulatedY = 0
            lockedSwipeAxis = nil
            setPage(nextPage, animated: true)
        } else if event.phase == [] {
            let now = ProcessInfo.processInfo.systemUptime
            let step = drawerDiscreteWheelStep(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                isMomentum: false,
                elapsedSinceLastTurn: now - lastDiscreteWheelTime
            )
            guard step != 0 else { return }
            lastDiscreteWheelTime = now
            let target = min(max(0, currentPage + step), max(0, pageCount - 1))
            if target != currentPage {
                setPage(target, animated: true)
            } else if delegate.currentMotion.isEnabled {
                strip.frame.origin.x = drawerPageStripOriginX(
                    currentPage: currentPage,
                    pageCount: pageCount,
                    pageWidth: vw,
                    dragOffset: step > 0 ? -56 : 56
                )
                setPage(currentPage, animated: true)
            }
        }
    }

    // MARK: 셀 생성·클릭·끌기·폴더

    func makeCaptionLabel(_ text: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.textColor = .white
        field.alignment = .center
        field.lineBreakMode = .byTruncatingTail
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        field.shadow = shadow
        field.widthAnchor.constraint(equalToConstant: max(60, width - 12)).isActive = true
        return field
    }

    func makeDrawerFolderPreviewImage(appIDs: [String]) -> NSImage {
        let icons: [NSImage] = appIDs.prefix(4).compactMap { catalog[$0]?.url }.map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
        return NSImage(size: NSSize(width: 96, height: 96), flipped: true) { rect in
            let box = rect.insetBy(dx: 4, dy: 4)
            let bgPath = NSBezierPath(roundedRect: box, xRadius: 21, yRadius: 21)
            NSColor.white.withAlphaComponent(0.18).setFill()
            bgPath.fill()
            NSColor.white.withAlphaComponent(0.32).setStroke()
            bgPath.lineWidth = 1.5
            bgPath.stroke()

            let pad: CGFloat = 13
            let gap: CGFloat = 6
            let cell = (rect.width - pad * 2 - gap) / 2
            for (idx, icon) in icons.enumerated() {
                let col = CGFloat(idx % 2)
                let row = CGFloat(idx / 2)
                let target = NSRect(x: pad + col * (cell + gap),
                                    y: pad + row * (cell + gap),
                                    width: cell, height: cell)
                icon.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
            return true
        }
    }

    func makeDrawerCell(item: PinnedItem, globalIndex: Int, frame: CGRect) -> (NSView, BarButton)? {
        let iconSize: CGFloat = 64
        let container = FlippedDocumentView(frame: frame)
        container.wantsLayer = true

        let button = BarButton(title: "", target: nil, action: nil)
        button.tag = globalIndex
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.wantsLayer = true
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: iconSize),
            button.heightAnchor.constraint(equalToConstant: iconSize),
        ])

        let titleText: String
        switch item {
        case .app(let id):
            guard let info = catalog[id] else { return nil }
            titleText = info.name
            button.appID = info.bundleID
            button.url = info.url
            button.image = NSWorkspace.shared.icon(forFile: info.url.path)
            button.toolTip = info.name
            button.setAccessibilityLabel(info.name)
            let itemMenu = DrawerItemMenu(appID: info.bundleID)
            itemMenu.delegate = self
            button.menu = itemMenu
            button.onLeftMouseDown = { [weak self] btn, ev in
                self?.handleDrawerTileMouseDown(btn, globalIndex: globalIndex, isFolder: false, event: ev)
            }
        case .folder(let folder):
            titleText = folder.name
            button.image = makeDrawerFolderPreviewImage(appIDs: folder.apps)
            button.toolTip = folder.name
            button.setAccessibilityLabel("\(folder.name) 폴더")
            button.onLeftMouseDown = { [weak self] btn, ev in
                self?.handleDrawerTileMouseDown(btn, globalIndex: globalIndex, isFolder: true, event: ev)
            }
        }

        let caption = makeCaptionLabel(titleText, width: frame.width)
        let vStack = stack([button, caption], .vertical, spacing: 6, align: .centerX)
        vStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(vStack)
        NSLayoutConstraint.activate([
            vStack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            vStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
        ])
        button.tileView = container
        return (container, button)
    }

    func setHighlightedTile(globalIndex: Int?) {
        let nextBtn: BarButton? = globalIndex.flatMap { gIdx in
            for page in pageTileButtons {
                if let found = page.first(where: { $0.tag == gIdx }) { return found }
            }
            return nil
        }
        if highlightedTileButton === nextBtn { return }
        highlightedTileButton?.setDropHighlighted(false)
        nextBtn?.setDropHighlighted(true)
        highlightedTileButton = nextBtn
    }

    func handleDrawerTileMouseDown(_ button: BarButton, globalIndex: Int, isFolder: Bool, event: NSEvent) {
        guard let win = window, let surface = rootView else { return }
        let canDrag = !isSearching && !drawerFileBroken && items.indices.contains(globalIndex)
        if !canDrag {
            trackPageDrag(startingAt: event) { [weak self] upEvent in
                guard let self else { return }
                let localBtn = button.convert(upEvent.locationInWindow, from: nil)
                guard button.bounds.contains(localBtn) else { return }
                if isFolder {
                    self.openDrawerFolderOverlay(at: globalIndex)
                } else if let url = button.url {
                    self.delegate.launchAppFromDrawer(bundleID: button.appID, url: url)
                }
            }
            return
        }
        let startScreen = NSEvent.mouseLocation
        var started = false
        var ghost: NSPanel?
        var currentAction: DrawerDropAction = .reorder(toGlobalIndex: globalIndex)
        var currentPreviewDest = globalIndex
        var edgeHoverStart: TimeInterval?
        var pendingEdgeTarget: Int?

        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { ev, stop in
            guard let ev else { return }
            let screenPos = NSEvent.mouseLocation
            let localInWindow = win.convertPoint(fromScreen: screenPos)
            let flippedPt = surface.convert(localInWindow, from: nil)

            switch ev.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    button.tileView?.alphaValue = 0.25
                    let g = self.delegate.makeDragGhost(image: button.image, size: 64)
                    ghost = g.panel
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - 52))
                    g.panel.orderFrontRegardless()
                }
                if let g = ghost {
                    g.setFrameOrigin(NSPoint(x: screenPos.x - g.frame.width / 2, y: screenPos.y - 52))
                }

                // 쪽 끝에 대면 다음/이전 쪽으로 넘김
                if let targetPage = drawerEdgePageTurn(x: flippedPt.x, screenWidth: surface.bounds.width,
                                                       currentPage: self.currentPage, pageCount: self.pageCount) {
                    let now = ProcessInfo.processInfo.systemUptime
                    if pendingEdgeTarget == targetPage, let hoverStart = edgeHoverStart {
                        if now - hoverStart >= 0.42 {
                            self.setPage(targetPage)
                            edgeHoverStart = now
                        }
                    } else {
                        pendingEdgeTarget = targetPage
                        edgeHoverStart = now
                    }
                } else {
                    pendingEdgeTarget = nil
                    edgeHoverStart = nil
                }

                let pageStart = self.currentPage * self.gridMetrics.pageCapacity
                let pageItemCount = max(0, min(self.gridMetrics.pageCapacity, self.items.count - pageStart))
                let visualOrder = drawerPreviewOrder(totalCount: self.items.count, from: globalIndex, to: currentPreviewDest)
                let action = classifyDrawerDrop(
                    flippedPoint: flippedPt,
                    pageIndex: self.currentPage,
                    pageItemCount: pageItemCount,
                    totalItemCount: self.items.count,
                    metrics: self.gridMetrics,
                    draggedGlobalIndex: globalIndex,
                    visualOrder: visualOrder,
                    iconLength: 64,
                    canAcceptFolderDrop: { _ in !isFolder }
                )
                if action != currentAction {
                    currentAction = action
                    switch action {
                    case .intoFolder(let targetIdx):
                        self.setHighlightedTile(globalIndex: targetIdx)
                    case .reorder(let destIdx):
                        currentPreviewDest = destIdx
                        self.setHighlightedTile(globalIndex: nil)
                        self.applyLiveReorderPreview(from: globalIndex, to: destIdx)
                    }
                }

            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let localBtn = button.convert(ev.locationInWindow, from: nil)
                    guard button.bounds.contains(localBtn) else { return }
                    if isFolder {
                        self.openDrawerFolderOverlay(at: globalIndex)
                    } else if let url = button.url {
                        self.delegate.launchAppFromDrawer(bundleID: button.appID, url: url)
                    }
                }
            default:
                break
            }
        }

        guard started else { return }
        ghost?.orderOut(nil)
        setHighlightedTile(globalIndex: nil)
        button.tileView?.alphaValue = 1

        let nextItems: [PinnedItem]
        switch currentAction {
        case .intoFolder(let targetIdx):
            nextItems = applyDrawerFolderDrop(items: items, draggedIndex: globalIndex, onto: targetIdx)
        case .reorder(let destIdx):
            nextItems = applyDrawerReorder(items: items, from: globalIndex, to: destIdx)
        }
        saveLayoutIfPossible(nextItems)
        rebuildPages(keepCurrentPage: true)
    }

    func applyLiveReorderPreview(from sourceIndex: Int, to destIndex: Int) {
        guard currentPage < pageTileButtons.count else { return }
        let pageStart = currentPage * gridMetrics.pageCapacity
        let pageEnd = min(items.count, pageStart + gridMetrics.pageCapacity)
        guard pageStart < pageEnd else { return }

        let mapping = drawerPreviewOrder(totalCount: items.count, from: sourceIndex, to: destIndex)

        let buttons = pageTileButtons[currentPage]
        let duration = delegate.currentMotion.drawerDragShiftDuration
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = delegate.uiEaseOut
                for (newSlot, origGlobalIdx) in mapping[pageStart..<pageEnd].enumerated() {
                    if let btn = buttons.first(where: { $0.tag == origGlobalIdx }),
                       let tile = btn.tileView {
                        tile.animator().frame = drawerCellFrame(slotIndex: newSlot, metrics: gridMetrics)
                    }
                }
            }
        } else {
            for (newSlot, origGlobalIdx) in mapping[pageStart..<pageEnd].enumerated() {
                if let btn = buttons.first(where: { $0.tag == origGlobalIdx }),
                   let tile = btn.tileView {
                    tile.frame = drawerCellFrame(slotIndex: newSlot, metrics: gridMetrics)
                }
            }
        }
    }

    // MARK: 서랍 안 폴더 펼침·이름 편집·빼기

    func openDrawerFolderOverlay(at globalIndex: Int, animate: Bool = true) {
        guard let surface = rootView,
              items.indices.contains(globalIndex),
              case .folder(let folder) = items[globalIndex] else { return }
        closeDrawerFolderOverlay(animate: false)
        openFolderGlobalIndex = globalIndex

        let cols = min(5, max(2, folder.apps.count))
        let rows = (max(1, folder.apps.count) + cols - 1) / cols
        let cellW: CGFloat = 96
        let cellH: CGFloat = 96
        let padX: CGFloat = 24
        let padY: CGFloat = 20
        let headerH: CGFloat = 42
        let gridW = CGFloat(cols) * cellW
        let rawGridH = CGFloat(rows) * cellH
        let maxCardH = (surface.bounds.height * 0.62).rounded(.down)
        let idealCardH = headerH + rawGridH + padY * 2 + 10
        let scrollable = idealCardH > maxCardH
        let cardH = scrollable ? maxCardH : idealCardH
        let cardW = max(260, gridW + padX * 2 + (scrollable ? 12 : 0))
        let cardFrame = NSRect(x: ((surface.bounds.width - cardW) / 2).rounded(),
                               y: ((surface.bounds.height - cardH) / 2).rounded(),
                               width: cardW,
                               height: cardH)

        let card = FlippedDocumentView(frame: cardFrame)
        card.wantsLayer = true
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: cardFrame.size))
        glass.style = .regular
        glass.cornerRadius = 26
        card.addSubview(glass)

        let titleBtn = NSButton(title: folder.name, target: self, action: #selector(beginEditingDrawerFolderTitle))
        titleBtn.isBordered = false
        titleBtn.font = .systemFont(ofSize: 16, weight: .semibold)
        titleBtn.contentTintColor = .labelColor
        titleBtn.frame = NSRect(x: 24, y: padY, width: cardW - 48, height: 30)
        card.addSubview(titleBtn)

        let editor = NSTextField(frame: NSRect(x: (cardW - min(240, cardW - 48)) / 2, y: padY + 2, width: min(240, cardW - 48), height: 28))
        editor.stringValue = folder.name
        editor.font = .systemFont(ofSize: 15, weight: .semibold)
        editor.alignment = .center
        editor.bezelStyle = .roundedBezel
        editor.delegate = self
        editor.isHidden = true
        card.addSubview(editor)

        let contentDoc = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: gridW, height: rawGridH))
        for (idx, appID) in folder.apps.enumerated() {
            guard let info = catalog[appID] else { continue }
            let col = idx % cols
            let row = idx / cols
            let cellRect = NSRect(x: CGFloat(col) * cellW, y: CGFloat(row) * cellH, width: cellW, height: cellH)
            let cellView = FlippedDocumentView(frame: cellRect)

            let btn = BarButton(title: "", target: nil, action: nil)
            btn.appID = info.bundleID
            btn.url = info.url
            btn.isBordered = false
            btn.image = NSWorkspace.shared.icon(forFile: info.url.path)
            btn.imagePosition = .imageOnly
            btn.imageScaling = .scaleProportionallyUpOrDown
            btn.toolTip = info.name
            let menu = DrawerItemMenu(appID: info.bundleID, inFolderIndex: globalIndex)
            menu.delegate = self
            btn.menu = menu
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 56),
                btn.heightAnchor.constraint(equalToConstant: 56),
            ])
            btn.onLeftMouseDown = { [weak self] b, ev in
                self?.handleDrawerFolderAppMouseDown(b, folderIndex: globalIndex, event: ev)
            }
            let cap = makeCaptionLabel(info.name, width: cellW)
            let st = stack([btn, cap], .vertical, spacing: 4, align: .centerX)
            st.translatesAutoresizingMaskIntoConstraints = false
            cellView.addSubview(st)
            NSLayoutConstraint.activate([
                st.centerXAnchor.constraint(equalTo: cellView.centerXAnchor),
                st.topAnchor.constraint(equalTo: cellView.topAnchor, constant: 6),
            ])
            btn.tileView = cellView
            contentDoc.addSubview(cellView)
        }

        let bodyY = padY + headerH + 6
        let viewportH = cardH - bodyY - padY
        if scrollable {
            let scroll = NSScrollView(frame: NSRect(x: padX, y: bodyY, width: cardW - padX * 2, height: viewportH))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = contentDoc
            card.addSubview(scroll)
        } else {
            contentDoc.frame.origin = NSPoint(x: ((cardW - gridW) / 2).rounded(), y: bodyY)
            card.addSubview(contentDoc)
        }

        surface.addSubview(card)
        folderOverlayCard = card
        folderTitleButton = titleBtn
        folderTitleEditor = editor

        let duration = animate ? delegate.currentMotion.popupOpenDuration : 0
        if duration > 0 {
            card.alphaValue = 0
            if let layer = card.layer {
                let anim = CABasicAnimation(keyPath: "transform")
                anim.fromValue = Self.centeredScale(in: card.bounds, factor: 0.94)
                anim.toValue = CATransform3DIdentity
                anim.duration = duration
                anim.timingFunction = delegate.uiEaseOut
                layer.add(anim, forKey: "folderCardIn")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = delegate.uiEaseOut
                card.animator().alphaValue = 1
            }
        }
    }

    func closeDrawerFolderOverlay(animate: Bool = false) {
        let closingCard = folderOverlayCard
        folderOverlayCard = nil
        folderTitleButton = nil
        folderTitleEditor = nil
        openFolderGlobalIndex = nil
        isEditingFolderTitle = false
        cancelledFolderRename = false

        guard let closingCard else { return }
        let duration = animate ? delegate.currentMotion.popupCloseDuration : 0
        guard duration > 0 else {
            closingCard.removeFromSuperview()
            return
        }
        if let layer = closingCard.layer {
            let target = Self.centeredScale(in: closingCard.bounds, factor: 0.95)
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = CATransform3DIdentity
            anim.toValue = target
            anim.duration = duration
            anim.timingFunction = delegate.uiEaseOut
            layer.transform = target
            layer.add(anim, forKey: "folderCardOut")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = delegate.uiEaseOut
            closingCard.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                closingCard.removeFromSuperview()
            }
        })
    }

    @objc func beginEditingDrawerFolderTitle() {
        guard !drawerFileBroken,
              let win = window,
              let btn = folderTitleButton,
              let editor = folderTitleEditor else { return }
        isEditingFolderTitle = true
        cancelledFolderRename = false
        btn.isHidden = true
        editor.isHidden = false
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(editor)
        editor.selectText(nil)
    }

    func commitDrawerFolderTitleIfEditing() {
        guard isEditingFolderTitle, !cancelledFolderRename,
              let folderIdx = openFolderGlobalIndex,
              items.indices.contains(folderIdx),
              case .folder(var folder) = items[folderIdx],
              let editor = folderTitleEditor else { return }
        isEditingFolderTitle = false
        let trimmed = editor.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        folder.name = trimmed.isEmpty ? AppFolder.defaultName : trimmed
        editor.isHidden = true
        folderTitleButton?.title = folder.name
        folderTitleButton?.isHidden = false
        var next = items
        next[folderIdx] = .folder(folder)
        saveLayoutIfPossible(next)
        rebuildPages(keepCurrentPage: true)
    }

    func handleDrawerFolderAppMouseDown(_ button: BarButton, folderIndex: Int, event: NSEvent) {
        guard let win = window, let surface = rootView, let card = folderOverlayCard else { return }
        let startScreen = NSEvent.mouseLocation
        let canDrag = !drawerFileBroken
        var started = false
        var ghost: NSPanel?
        var dragOutsideCard = false

        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { ev, stop in
            guard let ev else { return }
            let screenPos = NSEvent.mouseLocation
            let flippedPt = surface.convert(win.convertPoint(fromScreen: screenPos), from: nil)
            switch ev.type {
            case .leftMouseDragged:
                if !started {
                    guard canDrag && isDragStart(from: startScreen, to: screenPos) else { return }
                    started = true
                    self.commitDrawerFolderTitleIfEditing()
                    button.tileView?.alphaValue = 0.25
                    let g = self.delegate.makeDragGhost(image: button.image, size: 56, badgeTitle: "폴더에서 빼기")
                    g.removeBadge.isHidden = false
                    ghost = g.panel
                    g.panel.setFrameOrigin(NSPoint(x: screenPos.x - g.panel.frame.width / 2, y: screenPos.y - 46))
                    g.panel.orderFrontRegardless()
                }
                if let g = ghost {
                    g.setFrameOrigin(NSPoint(x: screenPos.x - g.frame.width / 2, y: screenPos.y - 46))
                }
                dragOutsideCard = !card.frame.insetBy(dx: -12, dy: -12).contains(flippedPt)
            case .leftMouseUp:
                stop.pointee = true
                if !started {
                    let localBtn = button.convert(ev.locationInWindow, from: nil)
                    if button.bounds.contains(localBtn), let url = button.url {
                        self.delegate.launchAppFromDrawer(bundleID: button.appID, url: url)
                    }
                }
            default:
                break
            }
        }

        guard started else { return }
        ghost?.orderOut(nil)
        button.tileView?.alphaValue = 1
        if dragOutsideCard {
            let next = extractAppFromDrawerFolder(appID: button.appID, folderIndex: folderIndex, in: items)
            saveLayoutIfPossible(next)
            closeDrawerFolderOverlay(animate: true)
            rebuildPages(keepCurrentPage: true)
        }
    }

    // MARK: 검색·메뉴 델리게이트

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === searchField else { return }
        closeDrawerFolderOverlay(animate: false)
        searchQuery = searchField?.stringValue ?? ""
        rebuildPages(keepCurrentPage: false)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === folderTitleEditor {
            commitDrawerFolderTitleIfEditing()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === folderTitleEditor {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelledFolderRename = true
                isEditingFolderTitle = false
                folderTitleEditor?.isHidden = true
                folderTitleButton?.isHidden = false
                if let field = searchField { window?.makeFirstResponder(field) }
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                commitDrawerFolderTitleIfEditing()
                if let field = searchField { window?.makeFirstResponder(field) }
                return true
            }
            return false
        }

        if control === searchField {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                handleEscape()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if isSearching, let first = searchResults.first {
                    delegate.launchAppFromDrawer(bundleID: first.bundleID, url: first.url)
                }
                return true
            }
            if !isSearching {
                if commandSelector == #selector(NSResponder.moveLeft(_:)) {
                    stepPage(by: -1)
                    return true
                }
                if commandSelector == #selector(NSResponder.moveRight(_:)) {
                    stepPage(by: 1)
                    return true
                }
            } else if pageCount > 1 {
                let sel = textView.selectedRange()
                let textLen = (textView.string as NSString).length
                if commandSelector == #selector(NSResponder.moveLeft(_:)), sel.location == 0 && sel.length == 0 {
                    stepPage(by: -1)
                    return true
                }
                if commandSelector == #selector(NSResponder.moveRight(_:)), sel.location == textLen && sel.length == 0 {
                    stepPage(by: 1)
                    return true
                }
            }
        }
        return false
    }

    func menuNeedsUpdate(_ targetMenu: NSMenu) {
        targetMenu.removeAllItems()
        guard let drawerMenu = targetMenu as? DrawerItemMenu else { return }
        let alreadyPinned = allPinnedAppIDs(in: delegate.config.blocks).contains(drawerMenu.appID)
        let pinItem = NSMenuItem(title: "Dock 에 추가", action: #selector(pinDrawerMenuApp(_:)), keyEquivalent: "")
        pinItem.target = self
        pinItem.representedObject = drawerMenu.appID
        pinItem.isEnabled = delegate.configError == nil && !alreadyPinned && canPinApp(drawerMenu.appID)
        drawerMenu.addItem(pinItem)

        if let folderIdx = drawerMenu.inFolderIndex {
            let extractItem = NSMenuItem(title: "폴더에서 빼기", action: #selector(extractDrawerMenuApp(_:)), keyEquivalent: "")
            extractItem.target = self
            extractItem.representedObject = ["appID": drawerMenu.appID, "folderIndex": folderIdx] as [String: Any]
            extractItem.isEnabled = !drawerFileBroken
            drawerMenu.addItem(extractItem)
        }
    }

    @objc func pinDrawerMenuApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        delegate.pinAppFromDrawer(id)
    }

    @objc func extractDrawerMenuApp(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let id = dict["appID"] as? String,
              let folderIdx = dict["folderIndex"] as? Int else { return }
        let next = extractAppFromDrawerFolder(appID: id, folderIndex: folderIdx, in: items)
        saveLayoutIfPossible(next)
        if items.indices.contains(folderIdx), case .folder = items[folderIdx] {
            openDrawerFolderOverlay(at: folderIdx, animate: false)
        } else {
            closeDrawerFolderOverlay(animate: true)
        }
        rebuildPages(keepCurrentPage: true)
    }
}

if CommandLine.arguments.contains("--usage-dump") {
    // 앱과 같은 설정을 읽기만 한다(파일이 없거나 깨졌으면 Claude 직접 조회는 꺼짐).
    let claudeDirect = (try? Data(contentsOf: appSupportDirectory().appending(path: "config.json")))
        .flatMap { try? JSONDecoder().decode(Config.self, from: $0) }?.claudeDirectUsageEnabled ?? false
    func formatWindow(_ w: Provider.Window?) -> String {
        let left = w?.leftPct.map { String($0) } ?? "-"
        let reset = w?.resetsAt.map { String(Int64($0)) } ?? "-"
        return "\(left)/\(reset)"
    }
    let collected = collectBuiltinUsage(.live(), state: UsageState(), claudeDirect: claudeDirect)
    for provider in collected.providers {
        let billing = provider.billing?.totalPercentUsed.map { String($0) } ?? "-"
        let note = provider.note ?? "-"
        print("\(provider.provider) session=\(formatWindow(provider.session)) weekly=\(formatWindow(provider.weekly)) billing=\(billing) note=\(note)")
    }
    exit(0)
}

if (ProcessInfo.processInfo.environment["SNIKT_SUPPORT_DIR"] ?? "").isEmpty {
    do {
        try migrateLegacySettings(
            defaults: .standard, domain: sniktDefaultsDomain, legacyDomain: legacyDefaultsDomain,
            supportDir: appSupportDirectory(),
            legacySupportDir: URL.applicationSupportDirectory.appending(path: legacySupportFolderName)
        )
    } catch {
        NSLog("옛 설정을 옮기지 못했습니다: %@", error.localizedDescription)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
