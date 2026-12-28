// 화면과 무관한 로직. test.sh 가 검사한다.
import CoreGraphics
import Foundation

// MARK: 설정

/// 막대의 한 조각. title 과 apps 는 apps 블록에서만 쓴다.
struct Block: Codable, Equatable {
    enum Kind: String, Codable { case apps, running, usage, trash }
    var type: Kind
    var title: String?
    var apps: [String]?
}

enum DockPosition: String, Codable, CaseIterable, Equatable, Sendable {
    case bottom, top, left, right

    var isVertical: Bool { self == .left || self == .right }
}

struct Appearance: Codable, Equatable, Sendable {
    static let defaultIconSize: CGFloat = 44
    static let minIconSize: CGFloat = 32
    static let maxIconSize: CGFloat = 96
    static let minDisplayIconSize: CGFloat = 24
    static let defaultOpacity: Double = 1.0
    static let minOpacity: Double = 0.2
    static let maxOpacity: Double = 1.0

    var iconSize: CGFloat
    var opacity: Double
    var position: DockPosition

    static func clampIconSize(_ value: CGFloat) -> CGFloat {
        min(maxIconSize, max(minIconSize, value))
    }

    static func clampOpacity(_ value: Double) -> Double {
        min(maxOpacity, max(minOpacity, value))
    }

    init(iconSize: CGFloat = Self.defaultIconSize,
         opacity: Double = Self.defaultOpacity,
         position: DockPosition = .bottom) {
        self.iconSize = Self.clampIconSize(iconSize)
        self.opacity = Self.clampOpacity(opacity)
        self.position = position
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let rawSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) {
            guard rawSize.isFinite else {
                throw DecodingError.dataCorruptedError(forKey: .iconSize, in: c, debugDescription: "유한한 수가 아닙니다.")
            }
            iconSize = Self.clampIconSize(CGFloat(rawSize))
        } else {
            iconSize = Self.defaultIconSize
        }
        if let rawOpacity = try c.decodeIfPresent(Double.self, forKey: .opacity) {
            guard rawOpacity.isFinite else {
                throw DecodingError.dataCorruptedError(forKey: .opacity, in: c, debugDescription: "유한한 수가 아닙니다.")
            }
            opacity = Self.clampOpacity(rawOpacity)
        } else {
            opacity = Self.defaultOpacity
        }
        position = try c.decodeIfPresent(DockPosition.self, forKey: .position) ?? .bottom
    }
}

struct Config: Codable, Equatable {
    var blocks = [
        Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari", "com.apple.systempreferences"]),
        Block(type: .running),
        Block(type: .usage),
        Block(type: .trash),
    ]
    var usageCommand: [String] = []
    var icons: [String: String] = [:]  // provider → 아이콘 파일 경로
    var replaceSystemDock = false
    var hiddenProviders: [String] = []
    var appearance = Appearance()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try c.decodeIfPresent([Block].self, forKey: .blocks) ?? blocks
        usageCommand = try c.decodeIfPresent([String].self, forKey: .usageCommand) ?? usageCommand
        icons = try c.decodeIfPresent([String: String].self, forKey: .icons) ?? icons
        replaceSystemDock = try c.decodeIfPresent(Bool.self, forKey: .replaceSystemDock) ?? replaceSystemDock
        hiddenProviders = try c.decodeIfPresent([String].self, forKey: .hiddenProviders) ?? hiddenProviders
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? appearance
    }

    enum Patch {
        case replaceSystemDock(Bool)
        case hiddenProviders(([String]) -> [String])
        case blocks(([Block]) -> [Block])
        case appearance((Appearance) -> Appearance)
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func mergeBlocks(_ next: [Block], with rawBlocks: [[String: Any]], previousCount: Int) throws -> [[String: Any]] {
        let offset = (next.count == previousCount + 1 && rawBlocks.count == previousCount) ? 1 : 0
        return try next.enumerated().map { idx, block in
            let encoded = try JSONEncoder().encode(block)
            var dict = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
            let rawIndex = idx - offset
            if rawIndex >= 0, rawBlocks.indices.contains(rawIndex) {
                var existing = rawBlocks[rawIndex]
                for key in ["type", "title", "apps"] { existing.removeValue(forKey: key) }
                for (key, value) in dict { existing[key] = value }
                dict = existing
            }
            return dict
        }
    }

    /// 파일이 없으면 기본값으로 만든다. 읽을 수 없는 파일은 덮어쓰지 않고 오류를 낸다.
    static func load(from url: URL) throws -> Config {
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        }
        let defaults = Config()
        let encoded = try JSONEncoder().encode(defaults)
        let raw = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        try writeJSON(raw, to: url)
        return defaults
    }

    /// 저장 직전에 디스크의 설정을 다시 읽어 해석하고, 실패하면 중단한다.
    /// 파일이 중간에 사라졌으면 메모리의 설정(fallback)을 바탕으로 이번에 바꾼 키만 고쳐 쓴다.
    @discardableResult
    static func update(at url: URL, fallback: Config = Config(), _ patch: Patch) throws -> Config {
        var disk: Config
        var raw: [String: Any]
        let existed = FileManager.default.fileExists(atPath: url.path)
        if existed {
            let data = try Data(contentsOf: url)
            disk = try JSONDecoder().decode(Config.self, from: data)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure("설정 파일 최상위가 JSON 객체가 아닙니다.")
            }
            raw = object
        } else {
            disk = fallback
            let encoded = try JSONEncoder().encode(disk)
            raw = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        }
        switch patch {
        case .replaceSystemDock(let value):
            disk.replaceSystemDock = value
            raw["replaceSystemDock"] = value
        case .hiddenProviders(let transform):
            let next = transform(disk.hiddenProviders)
            disk.hiddenProviders = next
            raw["hiddenProviders"] = next
        case .blocks(let transform):
            let previousCount = disk.blocks.count
            let next = transform(disk.blocks)
            if existed && next == disk.blocks { return disk }
            let existingRawBlocks = raw["blocks"] as? [[String: Any]] ?? []
            raw["blocks"] = try mergeBlocks(next, with: existingRawBlocks, previousCount: previousCount)
            disk.blocks = next
        case .appearance(let transform):
            let rawNext = transform(disk.appearance)
            let next = Appearance(iconSize: rawNext.iconSize, opacity: rawNext.opacity, position: rawNext.position)
            disk.appearance = next
            var rawAppearance = (raw["appearance"] as? [String: Any]) ?? [:]
            rawAppearance["iconSize"] = Double(next.iconSize)
            rawAppearance["opacity"] = (next.opacity * 1000).rounded() / 1000
            rawAppearance["position"] = next.position.rawValue
            raw["appearance"] = rawAppearance
        }
        try writeJSON(raw, to: url)
        return disk
    }
}

// MARK: 블록 선택

struct AppEntry: Equatable {
    let id: String
    let running: Bool
}

struct ShownBlock: Equatable {
    let type: Block.Kind
    var title: String?
    var apps: [AppEntry] = []
    var blockIndex: Int?
}

/// 설정 순서대로 그릴 블록. 빈 블록은 뺀다(끌기 중에는 빈 apps 블록을 유지할 수 있다).
/// running 은 어느 apps 블록에도 없는 앱만 담고, running·usage·trash 는 처음 것만 쓴다.
/// 그릴 것이 없거나 needsUsage 면 안내를 보일 usage 를 붙이고, trash 는 설정에 없어도 항상 맨 오른쪽에 붙인다.
func blocksToShow(_ blocks: [Block], running: [String], installed: (String) -> Bool,
                  needsUsage: Bool = false, includeEmptyApps: Bool = false) -> [ShownBlock] {
    let live = Set(running)
    let pinned = Set(blocks.filter { $0.type == .apps }.flatMap { $0.apps ?? [] })
    func entries(_ ids: [String]) -> [AppEntry] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.map { AppEntry(id: $0, running: live.contains($0)) }
    }
    var shown: [ShownBlock] = []
    for (index, block) in blocks.enumerated() {
        switch block.type {
        case .apps:
            let apps = entries((block.apps ?? []).filter { live.contains($0) || installed($0) })
            let title = block.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !apps.isEmpty || includeEmptyApps {
                shown.append(ShownBlock(type: .apps, title: title.isEmpty ? nil : title, apps: apps, blockIndex: index))
            }
        case .running:
            let apps = entries(running.filter { !pinned.contains($0) })
            if !apps.isEmpty && !shown.contains(where: { $0.type == .running }) { shown.append(ShownBlock(type: .running, apps: apps)) }
        case .usage:
            if !shown.contains(where: { $0.type == .usage }) { shown.append(ShownBlock(type: .usage)) }
        case .trash:
            if !shown.contains(where: { $0.type == .trash }) { shown.append(ShownBlock(type: .trash)) }
        }
    }
    if (needsUsage || shown.isEmpty) && !shown.contains(where: { $0.type == .usage }) {
        if let trashIndex = shown.firstIndex(where: { $0.type == .trash }) {
            shown.insert(ShownBlock(type: .usage), at: trashIndex)
        } else {
            shown.append(ShownBlock(type: .usage))
        }
    }
    if !shown.contains(where: { $0.type == .trash }) { shown.append(ShownBlock(type: .trash)) }
    return shown
}

// MARK: 아이콘 편집·끌기 판정

let unremovableApps: Set<String> = ["com.apple.finder"]

func canPinApp(_ id: String) -> Bool { !id.isEmpty && !id.hasPrefix("pid:") }
func canRemovePinnedApp(_ id: String) -> Bool { !unremovableApps.contains(id) }

/// 고정 앱을 지정한 apps 블록의 특정 앱 앞(nil 이면 끝)으로 옮기거나 새로 고정한다. 중복은 만들지 않는다.
func movePinnedApp(_ id: String, in blocks: [Block], toBlock targetBlock: Int, before beforeAppID: String? = nil) -> [Block] {
    guard canPinApp(id), blocks.indices.contains(targetBlock), blocks[targetBlock].type == .apps else { return blocks }
    if beforeAppID == id, (blocks[targetBlock].apps ?? []).contains(id) { return blocks }
    var next = blocks
    for i in next.indices where next[i].type == .apps {
        next[i].apps?.removeAll { $0 == id }
    }
    var apps = next[targetBlock].apps ?? []
    let insertAt = beforeAppID.flatMap { apps.firstIndex(of: $0) } ?? apps.count
    apps.insert(id, at: insertAt)
    next[targetBlock].apps = apps
    return next
}

/// 앱을 고정한다. 이미 어느 apps 블록에 있으면 중복 추가하지 않고, 위치가 지정된 경우에만 옮긴다.
func pinApp(_ id: String, into blocks: [Block], blockIndex: Int? = nil, before beforeAppID: String? = nil) -> [Block] {
    guard canPinApp(id) else { return blocks }
    let alreadyPinned = blocks.contains { $0.type == .apps && ($0.apps ?? []).contains(id) }
    if alreadyPinned {
        guard let target = blockIndex else { return blocks }
        return movePinnedApp(id, in: blocks, toBlock: target, before: beforeAppID)
    }
    if let target = blockIndex, blocks.indices.contains(target), blocks[target].type == .apps {
        return movePinnedApp(id, in: blocks, toBlock: target, before: beforeAppID)
    }
    if let firstApps = blocks.firstIndex(where: { $0.type == .apps }) {
        return movePinnedApp(id, in: blocks, toBlock: firstApps, before: beforeAppID)
    }
    return [Block(type: .apps, apps: [id])] + blocks
}

/// 고정 앱을 해제한다. Finder 는 삭제하지 않는다.
func removePinnedApp(_ id: String, from blocks: [Block]) -> [Block] {
    guard canRemovePinnedApp(id) else { return blocks }
    var next = blocks
    for i in next.indices where next[i].type == .apps {
        next[i].apps?.removeAll { $0 == id }
    }
    return next
}

enum DockDropResult: Equatable {
    case move(blockIndex: Int, beforeAppID: String?)
    case remove
    case cancel
}

struct AppsBlockDropArea: Equatable {
    struct IconSlot: Equatable {
        let appID: String
        let midX: CGFloat
        var midY: CGFloat

        init(appID: String, midX: CGFloat, midY: CGFloat = 0) {
            self.appID = appID
            self.midX = midX
            self.midY = midY
        }
    }
    let blockIndex: Int
    let frame: CGRect
    let icons: [IconSlot]
}

/// 클릭과 끌기를 구분하는 이동 거리 문턱.
func isDragStart(from start: CGPoint, to current: CGPoint, threshold: CGFloat = 6) -> Bool {
    hypot(current.x - start.x, current.y - start.y) >= threshold
}

/// 막대가 붙은 가장자리의 반대쪽(화면 안쪽)으로 문턱 이상 끌어냈는지 판정한다.
func isPastRemoveThreshold(point: CGPoint, barFrame: CGRect, position: DockPosition, threshold: CGFloat = 60) -> Bool {
    switch position {
    case .bottom: point.y > barFrame.maxY + threshold
    case .top: point.y < barFrame.minY - threshold
    case .left: point.x > barFrame.maxX + threshold
    case .right: point.x < barFrame.minX - threshold
    }
}

/// 끌기 끝 지점(화면 좌표)으로 이동·삭제·취소를 판정한다.
/// 가로 배치는 왼쪽→오른쪽(midX 증가), 세로 배치는 위→아래(화면 좌표 midY 감소) 순서로 슬롯을 고른다.
func classifyDrop(point: CGPoint, barFrame: CGRect, appsBlocks: [AppsBlockDropArea],
                  removable: Bool, position: DockPosition = .bottom,
                  removeThreshold: CGFloat = 60) -> DockDropResult {
    let dx: CGFloat = position.isVertical ? -18 : -10
    let dy: CGFloat = position.isVertical ? -10 : -18
    for block in appsBlocks where block.frame.insetBy(dx: dx, dy: dy).contains(point) {
        let beforeAppID: String? = if position.isVertical {
            block.icons.first(where: { $0.midY <= point.y })?.appID
        } else {
            block.icons.first(where: { $0.midX >= point.x })?.appID
        }
        return .move(blockIndex: block.blockIndex, beforeAppID: beforeAppID)
    }
    if removable && isPastRemoveThreshold(point: point, barFrame: barFrame, position: position, threshold: removeThreshold) {
        return .remove
    }
    return .cancel
}

// MARK: 배치

struct SystemDock: Equatable {
    enum Orientation: String, Equatable { case bottom, left, right }
    var orientation: Orientation = .bottom
    var autohide = false
    var tileSize: CGFloat = 64

    var atBottom: Bool {
        get { orientation == .bottom }
        set { orientation = newValue ? .bottom : .right }
    }

    init(orientation: Orientation, autohide: Bool = false, tileSize: CGFloat = 64) {
        self.orientation = orientation
        self.autohide = autohide
        self.tileSize = tileSize
    }

    init(atBottom: Bool = true, autohide: Bool = false, tileSize: CGFloat = 64) {
        self.orientation = atBottom ? .bottom : .right
        self.autohide = autohide
        self.tileSize = tileSize
    }
}

/// 양 끝 여백 8pt 를 뺀 막대의 최대 허용 길이.
/// 세로 배치에서도 위쪽 메뉴 막대(visible.maxY 위)는 침범하지 않는다.
func maxBarLength(screen: CGRect, visible: CGRect, position: DockPosition, replaceSystemDock: Bool) -> CGFloat {
    let span: CGFloat = if position.isVertical {
        replaceSystemDock ? (visible.maxY - screen.minY) : visible.height
    } else {
        replaceSystemDock ? screen.width : visible.width
    }
    return max(0, span - 16)
}

/// 선택한 방향(하·상·좌·우)에 맞춰 막대 원점을 계산한다.
/// 상단은 메뉴 막대 바로 아래(visible.maxY)에 아래쪽과 같은 8pt 여백을 둔다.
func barOrigin(size: CGSize, screen: CGRect, visible: CGRect, dock: SystemDock,
               replaceSystemDock: Bool = false, position: DockPosition = .bottom) -> CGPoint {
    let margin: CGFloat = 8
    switch position {
    case .bottom:
        if replaceSystemDock {
            return CGPoint(x: screen.midX - size.width / 2, y: screen.minY + margin)
        }
        var reserved = visible.minY - screen.minY
        if dock.orientation == .bottom && dock.autohide { reserved = max(reserved, dock.tileSize + 24) }
        return CGPoint(x: visible.midX - size.width / 2, y: screen.minY + reserved + margin)
    case .top:
        let centerX = replaceSystemDock ? screen.midX : visible.midX
        return CGPoint(x: centerX - size.width / 2, y: visible.maxY - size.height - margin)
    case .left:
        let minY = replaceSystemDock ? screen.minY : visible.minY
        let centerY = (minY + visible.maxY - size.height) / 2
        if replaceSystemDock {
            return CGPoint(x: screen.minX + margin, y: centerY)
        }
        var reserved = visible.minX - screen.minX
        if dock.orientation == .left && dock.autohide { reserved = max(reserved, dock.tileSize + 24) }
        return CGPoint(x: screen.minX + reserved + margin, y: centerY)
    case .right:
        let minY = replaceSystemDock ? screen.minY : visible.minY
        let centerY = (minY + visible.maxY - size.height) / 2
        if replaceSystemDock {
            return CGPoint(x: screen.maxX - size.width - margin, y: centerY)
        }
        var reserved = screen.maxX - visible.maxX
        if dock.orientation == .right && dock.autohide { reserved = max(reserved, dock.tileSize + 24) }
        return CGPoint(x: screen.maxX - reserved - size.width - margin, y: centerY)
    }
}

/// 팝오버 등이 화면 안쪽으로 열리도록 기준 뷰의 안쪽 모서리를 돌려준다(뷰의 isFlipped 반영).
func inwardRectEdge(for position: DockPosition, isFlipped: Bool = false) -> CGRectEdge {
    switch position {
    case .bottom: isFlipped ? .minYEdge : .maxYEdge
    case .top: isFlipped ? .maxYEdge : .minYEdge
    case .left: .maxXEdge
    case .right: .minXEdge
    }
}

// MARK: 원래 Dock 숨기기·복구

/// com.apple.dock 에서 숨김에 쓰는 두 키. nil 은 키 자체가 없음을 뜻한다.
struct DockDefaults: Codable, Equatable, Sendable {
    var autohide: Bool?
    var autohideDelay: Double?

    enum CodingKeys: String, CodingKey {
        case autohide
        case autohideDelay = "autohide-delay"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(autohide, forKey: .autohide)
        try c.encode(autohideDelay, forKey: .autohideDelay)
    }
}

struct DockHidePlan: Equatable, Sendable {
    let snapshotToSave: DockDefaults?  // nil 이면 기존 저장 파일을 덮어쓰지 않는다
    let commands: [[String]]
}

enum DockSyncAction: Equatable, Sendable {
    case none
    case hide
    case restore
}

enum DockRestoreOutcome {
    case noFile
    case restored
    case failed(Error)
}

struct ReloadOutcome: Equatable {
    var config: Config
    var configError: String?
    var syncAction: DockSyncAction
    var alertMessage: String?
}

/// 설정과 복구 파일 유무로 지금 원래 Dock 에 할 일을 정한다.
/// 설정 파일이 깨져 있을 때의 자동 복구는 앱 시작 때만 한다.
func dockSyncAction(replaceSystemDock: Bool, hasRestoreFile: Bool,
                    configBroken: Bool = false, isStartup: Bool = true) -> DockSyncAction {
    if configBroken { return (isStartup && hasRestoreFile) ? .restore : .none }
    if replaceSystemDock { return .hide }
    return hasRestoreFile ? .restore : .none
}

/// 시작 또는 "설정 다시 읽기" 결과를 판정한다.
/// 다시 읽기에서 설정이 깨졌을 때 직전의 올바른 설정이 있으면 설정과 대체 상태를 그대로 두고 오류만 알린다.
func evaluateConfigLoad(_ result: Result<Config, Error>, configURL: URL,
                        previous: Config, previousError: String?,
                        hasRestoreFile: Bool, isStartup: Bool) -> ReloadOutcome {
    switch result {
    case .success(let loaded):
        let action = dockSyncAction(replaceSystemDock: loaded.replaceSystemDock,
                                    hasRestoreFile: hasRestoreFile,
                                    configBroken: false, isStartup: isStartup)
        return ReloadOutcome(config: loaded, configError: nil, syncAction: action, alertMessage: nil)
    case .failure(let error):
        let formatted = "\(configURL.path)\n\(error)"
        if isStartup {
            let action = dockSyncAction(replaceSystemDock: previous.replaceSystemDock,
                                        hasRestoreFile: hasRestoreFile,
                                        configBroken: true, isStartup: true)
            return ReloadOutcome(config: previous, configError: formatted, syncAction: action, alertMessage: nil)
        }
        let nextError = previousError == nil ? nil : formatted
        return ReloadOutcome(config: previous, configError: nextError,
                             syncAction: .none, alertMessage: error.localizedDescription)
    }
}

/// 숨기기 직전 기존 복구 파일이 읽히는지 검사하고 실행 계획을 세운다.
/// 깨진 복구 파일은 지우지 않고 그대로 둔 채 오류를 던져 숨기기를 막는다.
func prepareDockHide(current: DockDefaults, restoreURL: URL) throws -> DockHidePlan {
    let hasFile = FileManager.default.fileExists(atPath: restoreURL.path)
    if hasFile {
        do {
            _ = try loadDockRestore(from: restoreURL)
        } catch {
            throw Failure("기존 복구 파일이 손상되어 원래 Dock 을 숨기지 않았습니다: \(restoreURL.path)")
        }
    }
    return dockHidePlan(current: current, hasRestoreFile: hasFile)
}

/// 숨길 때 저장할 값과 실행할 명령. 복구 파일이 이미 있으면 덮어쓰지 않고, 이미 숨김 상태면 다시 띄우지 않는다.
/// 이미 숨겨진 상태(true, 1000)인데 복구 파일이 없으면 autohide-delay 를 "없음"(nil)으로 저장한다.
func dockHidePlan(current: DockDefaults, hasRestoreFile: Bool) -> DockHidePlan {
    let alreadyHidden = current.autohide == true && current.autohideDelay == 1000
    let commands: [[String]] = hasRestoreFile && alreadyHidden ? [] : [
        ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
        ["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "1000"],
        ["/usr/bin/killall", "Dock"],
    ]
    let snapshot: DockDefaults? = if hasRestoreFile {
        nil
    } else if alreadyHidden {
        DockDefaults(autohide: current.autohide, autohideDelay: nil)
    } else {
        current
    }
    return DockHidePlan(snapshotToSave: snapshot, commands: commands)
}

/// 저장해 둔 값으로 되돌리는 명령. 원래 없던 키는 지운다.
func dockRestoreCommands(for saved: DockDefaults) -> [[String]] {
    var commands: [[String]] = []
    if let autohide = saved.autohide {
        commands.append(["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", autohide ? "true" : "false"])
    } else {
        commands.append(["/usr/bin/defaults", "delete", "com.apple.dock", "autohide"])
    }
    if let delay = saved.autohideDelay {
        commands.append(["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", String(delay)])
    } else {
        commands.append(["/usr/bin/defaults", "delete", "com.apple.dock", "autohide-delay"])
    }
    commands.append(["/usr/bin/killall", "Dock"])
    return commands
}

/// 복구 파일을 임시 이름으로 다 쓴 뒤 원자적으로 옮긴다. 이미 있으면 덮어쓰지 않는다(원래 값을 잃지 않게).
@discardableResult
func saveDockRestore(_ snapshot: DockDefaults, to url: URL) throws -> Bool {
    if FileManager.default.fileExists(atPath: url.path) { return false }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(snapshot)
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let temp = dir.appendingPathComponent(".dock-restore-\(UUID().uuidString).tmp")
    try data.write(to: temp, options: .atomic)
    defer { try? FileManager.default.removeItem(at: temp) }
    if link(temp.path, url.path) == 0 { return true }
    let err = errno
    if err == EEXIST { return false }
    throw Failure("복구 파일을 저장하지 못했습니다: \(String(cString: strerror(err)))")
}

func loadDockRestore(from url: URL) throws -> DockDefaults {
    try JSONDecoder().decode(DockDefaults.self, from: Data(contentsOf: url))
}

/// 복구 파일이 없으면 .noFile, 복구 성공 시 파일을 지우고 .restored, 실패 시 파일을 남기고 .failed 를 돌려준다.
func performDockRestore(restoreURL: URL,
                        hasPreferenceKey: (String) -> Bool,
                        execute: ([String]) throws -> Void) -> DockRestoreOutcome {
    guard FileManager.default.fileExists(atPath: restoreURL.path) else { return .noFile }
    do {
        let saved = try loadDockRestore(from: restoreURL)
        for argv in dockRestoreCommands(for: saved) {
            if argv.count == 4, argv[1] == "delete", !hasPreferenceKey(argv[3]) {
                continue
            }
            try execute(argv)
        }
        try FileManager.default.removeItem(at: restoreURL)
        return .restored
    } catch {
        return .failed(error)
    }
}

/// 설정 크기로 놓았을 때 화면을 넘는 길이(overflow)를 아이콘 수로 나눠 줄인다. 하한 24pt.
// ponytail: 24pt 까지만 줄인다. 그래도 넘칠 만큼 앱이 많으면 양끝이 잘린다 — 필요해지면 스크롤.
func iconSize(base: CGFloat = Appearance.defaultIconSize, count: Int, overflow: CGFloat) -> CGFloat {
    let clampedBase = Appearance.clampIconSize(base)
    guard count > 0, overflow > 0 else { return clampedBase }
    return max(Appearance.minDisplayIconSize, clampedBase - (overflow / CGFloat(count)).rounded(.up))
}

/// 네 방향 모두에서 화면 허용 길이(양 끝 8pt 여백 제외)에 들어갈 때까지 줄인 표시용 아이콘 크기를 돌려준다.
func fittedIconSize(base: CGFloat, count: Int, measuredLength: CGFloat,
                    screen: CGRect, visible: CGRect, position: DockPosition,
                    replaceSystemDock: Bool) -> CGFloat {
    let maxLen = maxBarLength(screen: screen, visible: visible, position: position, replaceSystemDock: replaceSystemDock)
    return iconSize(base: base, count: count, overflow: measuredLength - maxLen)
}

// MARK: 사용량

struct Provider: Decodable, Equatable {
    struct Window: Decodable, Equatable {
        let leftPct: Double?
        let resetsAt: Double?  // epoch 밀리초
    }
    struct Tokens: Decodable, Equatable {
        let today: Double?
        let last30d: Double?
    }
    let provider: String
    let label: String
    let available: Bool
    let session: Window?
    let weekly: Window?
    let tokens: Tokens?

    /// 막대에 그릴 값. 없는 창은 뺀다 — 0 으로 채우지 않는다.
    var meters: [(name: String, leftPct: Double)] {
        [("세션", session?.leftPct), ("주간", weekly?.leftPct)].compactMap { name, pct in
            pct.map { (name, min(100, max(0, $0))) }
        }
    }
}

// MARK: 공급자 아이콘

enum IconSource: Equatable {
    case file(String)
    case app(String)
    case badge(letter: String, color: Int)
}

/// 실제 설치된 앱에서 확인한 번들 ID 만 넣는다. 그림 파일은 저장소에 두지 않는다.
let providerApps = [
    "claude": "com.anthropic.claudefordesktop",
    "codex": "com.openai.codex",
    "gemini": "com.google.GeminiMacOS",
]

/// 설정한 파일 → 설치된 앱 → 글자 배지. 배지 색은 provider 마다 늘 같다.
func iconSource(for provider: Provider, icons: [String: String], badgeColors: Int,
                readable: (String) -> Bool, installed: (String) -> Bool) -> IconSource {
    if let path = icons[provider.provider].map({ ($0 as NSString).expandingTildeInPath }), readable(path) { return .file(path) }
    if let id = providerApps[provider.provider], installed(id) { return .app(id) }
    let letter = provider.label.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    return .badge(letter: letter, color: provider.provider.utf8.reduce(0) { $0 + Int($1) } % badgeColors)
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// 사용량 명령을 지금 띄울지. 겹쳐 띄우지 않고, 결과를 보일 자리가 없으면 띄우지 않는다.
func shouldRunUsage(command: [String], running: Bool, configBroken: Bool, shown: [ShownBlock]) -> Bool {
    !command.isEmpty && !running && !configBroken && shown.contains { $0.type == .usage }
}

/// hiddenProviders 에 없는 공급자만 남긴다. 새로 생긴 공급자는 기본으로 보인다.
func visibleProviders(_ providers: [Provider], hidden: [String]) -> [Provider] {
    let hiddenSet = Set(hidden)
    return providers.filter { !hiddenSet.contains($0.provider) }
}

/// 공급자 숨김 여부를 지정한 값으로 맞춘 hiddenProviders 를 돌려준다. 목록에 없는 기존 id 는 지우지 않는다.
func settingHiddenProvider(_ id: String, hidden shouldHide: Bool, in hidden: [String]) -> [String] {
    if shouldHide {
        return hidden.contains(id) ? hidden : hidden + [id]
    }
    return hidden.filter { $0 != id }
}

/// 공급자 표시 여부를 뒤집은 hiddenProviders 를 돌려준다. 목록에 없는 기존 id 는 지우지 않는다.
func togglingHiddenProvider(_ id: String, in hidden: [String]) -> [String] {
    settingHiddenProvider(id, hidden: !hidden.contains(id), in: hidden)
}

/// 사용량 블록에서 공급자 대신 보일 안내. nil 이면 공급자를 그린다.
func usageNotice(configBroken: Bool, commandEmpty: Bool, totalProviders: Int, visibleProviders: Int,
                 updated: Bool, failed: Bool) -> String? {
    if configBroken { return "설정 파일 오류" }
    if commandEmpty { return "usageCommand 를 설정하세요" }
    if visibleProviders > 0 { return nil }
    if totalProviders > 0 { return "표시할 에이전트 없음" }
    if failed { return "— 읽지 못함" }
    return updated ? "— 표시할 공급자 없음" : "— 읽는 중"
}

/// 계약에 안 맞는 항목은 빼고 수를 세며(broken), 쓸 항목이 하나도 없으면 실패로 본다. available 이 false 면 숨긴다.
func parseUsage(_ data: Data) throws -> (providers: [Provider], broken: Int) {
    struct Lossy: Decodable {
        let value: Provider?
        init(from decoder: Decoder) { value = try? Provider(from: decoder) }
    }
    guard let items = try? JSONDecoder().decode([Lossy].self, from: data) else {
        throw Failure("출력이 JSON 배열이 아닙니다.")
    }
    let providers = items.compactMap(\.value)
    if providers.isEmpty && !items.isEmpty { throw Failure("출력이 약속한 JSON 형식과 다릅니다.") }
    return (providers.filter(\.available), items.count - providers.count)
}

/// 셸 없이 실행하고 표준 출력을 돌려준다. 끝날 때까지 스레드를 막으므로 메인에서 부르지 않는다.
func runCommand(_ argv: [String], timeout: TimeInterval = 30) throws -> Data {
    guard let path = argv.first, path.hasPrefix("/") else { throw Failure("usageCommand 의 첫 값은 절대경로여야 합니다.") }

    // 파이프 대신 이름을 지운 임시 파일: 출력이 커도 막히지 않고 디스크에 남지 않는다.
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        throw Failure("임시 파일을 만들지 못했습니다.")
    }
    let opened = Result { try FileHandle(forUpdating: temp) }
    try FileManager.default.removeItem(at: temp)  // 열기에 실패했어도 지운다
    let output = try opened.get()

    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = Array(argv.dropFirst())
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { throw Failure("명령을 실행하지 못했습니다: \(path)") }

    if done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        throw Failure("명령이 \(Int(timeout))초 안에 끝나지 않았습니다.")
    }
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw Failure("명령이 실패했습니다(코드 \(process.terminationStatus)).")
    }
    try output.seek(toOffset: 0)
    return try output.readToEnd() ?? Data()
}

// MARK: 표기

func percentText(_ pct: Double?) -> String {
    guard let pct else { return "—" }
    return pct > 0 && pct < 1 ? "1% 미만" : "\(Int(pct))%"
}

func tokenText(_ count: Double?) -> String {
    guard let count, count >= 0 else { return "—" }
    if count >= 1e8 { return String(format: "%.1f억", count / 1e8) }
    if count >= 1e4 { return String(format: "%.0f만", (count / 1e4).rounded(.down)) }
    return String(format: "%.0f", count)
}

func timeText(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
    guard let date else { return "—" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ko_KR")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "M월 d일 (E) HH:mm"
    return formatter.string(from: date)
}

func resetText(_ window: Provider.Window?) -> String {
    timeText(window?.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) })
}
