// 화면과 무관한 로직. test.sh 가 검사한다.
import CoreGraphics
import AppKit
import Darwin
import Foundation
import QuartzCore

// MARK: 설정

enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int64.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([JSONValue].self) { self = .array(v); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// apps 블록 안의 앱 폴더. 폴더 안 폴더는 허용하지 않으며([String] 디코딩 실패), 모르는 키는 보존한다.
struct AppFolder: Codable, Equatable, Sendable {
    static let defaultName = "폴더"

    var name: String
    var apps: [String]
    var extraFields: [String: JSONValue]

    init(name: String = Self.defaultName, apps: [String], extraFields: [String: JSONValue] = [:]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed.isEmpty ? Self.defaultName : trimmed
        self.apps = apps
        self.extraFields = extraFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicCodingKey.self)
        guard let folderKey = DynamicCodingKey(stringValue: "folder"),
              let appsKey = DynamicCodingKey(stringValue: "apps") else {
            throw Failure("폴더 키 초기화 실패")
        }
        let rawName = try c.decode(String.self, forKey: folderKey)
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmed.isEmpty ? Self.defaultName : trimmed
        apps = try c.decode([String].self, forKey: appsKey)
        var extras: [String: JSONValue] = [:]
        for key in c.allKeys where key.stringValue != "folder" && key.stringValue != "apps" {
            extras[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        extraFields = extras
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicCodingKey.self)
        for (k, v) in extraFields {
            if let key = DynamicCodingKey(stringValue: k) {
                try c.encode(v, forKey: key)
            }
        }
        if let folderKey = DynamicCodingKey(stringValue: "folder"),
           let appsKey = DynamicCodingKey(stringValue: "apps") {
            try c.encode(name, forKey: folderKey)
            try c.encode(apps, forKey: appsKey)
        }
    }
}

/// blocks[].apps 원소: 앱 번들 ID 문자열 또는 {"folder": 이름, "apps": [...]}.
enum PinnedItem: Codable, Equatable, ExpressibleByStringLiteral, Sendable {
    case app(String)
    case folder(AppFolder)

    init(stringLiteral value: String) {
        self = .app(value)
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let appID = try? single.decode(String.self) {
            self = .app(appID)
            return
        }
        self = .folder(try AppFolder(from: decoder))
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .app(let id):
            var single = encoder.singleValueContainer()
            try single.encode(id)
        case .folder(let folder):
            try folder.encode(to: encoder)
        }
    }
}

/// 막대의 한 조각. title 과 apps 는 apps 블록에서만 쓴다.
struct Block: Codable, Equatable {
    enum Kind: String, Codable { case apps, running, usage, trash }
    var type: Kind
    var title: String?
    var apps: [PinnedItem]?
}

enum DockPosition: String, Codable, CaseIterable, Equatable, Sendable {
    case bottom, top, left, right

    var isVertical: Bool { self == .left || self == .right }

    var label: String {
        switch self {
        case .bottom: "아래쪽"
        case .top: "위쪽"
        case .left: "왼쪽"
        case .right: "오른쪽"
        }
    }
}

enum DockHideMode: String, Codable, CaseIterable, Equatable, Sendable {
    static let settingTitle = "막대 자동 숨김"

    case never, smart, always

    var label: String {
        switch self {
        case .never: "항상 보임"
        case .smart: "스마트"
        case .always: "항상 가림"
        }
    }

    var modeDescription: String {
        switch self {
        case .never: "막대를 숨기지 않습니다."
        case .smart: "앱 창이 막대 자리와 겹칠 때만 숨깁니다."
        case .always: "마우스가 벗어나면 숨기고, 화면 끝에 대면 나타납니다."
        }
    }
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
    var hideMode: DockHideMode
    var autoHide: Bool {
        get { hideMode == .always }
        set { hideMode = newValue ? .always : .never }
    }
    var magnification: Bool

    enum CodingKeys: String, CodingKey {
        case iconSize, opacity, position, autoHide, hideMode, magnification
    }

    static func clampIconSize(_ value: CGFloat) -> CGFloat {
        min(maxIconSize, max(minIconSize, value))
    }

    static func clampOpacity(_ value: Double) -> Double {
        min(maxOpacity, max(minOpacity, value))
    }

    /// 저장값 opacity(0.2~1.0, 클수록 불투명) ↔ 메뉴 표시용 투명도(0%~80%, 클수록 투명) 변환.
    static func transparencyPercent(fromOpacity opacity: Double) -> Double {
        ((1.0 - clampOpacity(opacity)) * 100.0).rounded()
    }

    static func opacity(fromTransparencyPercent percent: Double) -> Double {
        let maxTransparent = (1.0 - minOpacity) * 100.0
        let clamped = min(max(0.0, percent), maxTransparent)
        return clampOpacity((100.0 - clamped).rounded() / 100.0)
    }

    init(iconSize: CGFloat = Self.defaultIconSize,
         opacity: Double = Self.defaultOpacity,
         position: DockPosition = .bottom,
         autoHide: Bool = false,
         hideMode: DockHideMode? = nil,
         magnification: Bool = false) {
        self.iconSize = Self.clampIconSize(iconSize)
        self.opacity = Self.clampOpacity(opacity)
        self.position = position
        self.hideMode = hideMode ?? (autoHide ? .always : .never)
        self.magnification = magnification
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
        let legacyAutoHide = try c.decodeIfPresent(Bool.self, forKey: .autoHide) ?? false
        hideMode = try c.decodeIfPresent(DockHideMode.self, forKey: .hideMode) ?? (legacyAutoHide ? .always : .never)
        magnification = try c.decodeIfPresent(Bool.self, forKey: .magnification) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(iconSize, forKey: .iconSize)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(position, forKey: .position)
        try c.encode(autoHide, forKey: .autoHide)
        try c.encode(hideMode, forKey: .hideMode)
        try c.encode(magnification, forKey: .magnification)
    }
}

enum StackSortBy: String, Codable, CaseIterable, Equatable, Sendable {
    case name, dateModified, dateAdded, kind

    var label: String {
        switch self {
        case .name: "이름"
        case .dateModified: "수정일"
        case .dateAdded: "추가일"
        case .kind: "종류"
        }
    }
}

enum StackViewMode: String, Codable, CaseIterable, Equatable, Sendable {
    case grid, list

    var label: String {
        switch self {
        case .grid: "격자"
        case .list: "목록"
        }
    }
}

struct FolderStack: Codable, Equatable, Sendable {
    var path: String
    var sortBy: StackSortBy
    var viewMode: StackViewMode

    init(path: String, sortBy: StackSortBy = .name, viewMode: StackViewMode = .grid) {
        self.path = path
        self.sortBy = sortBy
        self.viewMode = viewMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        sortBy = try c.decodeIfPresent(StackSortBy.self, forKey: .sortBy) ?? .name
        viewMode = try c.decodeIfPresent(StackViewMode.self, forKey: .viewMode) ?? .grid
    }

    var expandedURL: URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    var displayName: String {
        let url = expandedURL
        return FileManager.default.displayName(atPath: url.path)
    }
}

enum WidgetKind: String, Codable, CaseIterable, Equatable, Sendable {
    case music
    case battery
    case calendar
    case clock

    var label: String {
        switch self {
        case .music: "음악"
        case .battery: "배터리"
        case .calendar: "다음 일정"
        case .clock: "시계"
        }
    }
}

struct WidgetItem: Codable, Equatable, Sendable {
    var type: WidgetKind
    var enabled: Bool

    static let defaultItems: [WidgetItem] = WidgetKind.allCases.map {
        WidgetItem(type: $0, enabled: false)
    }

    init(type: WidgetKind, enabled: Bool = false) {
        self.type = type
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case type, enabled
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            guard let kind = WidgetKind(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(in: single, debugDescription: "알 수 없는 위젯 종류: \(raw)")
            }
            self.type = kind
            self.enabled = true
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(WidgetKind.self, forKey: .type)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(enabled, forKey: .enabled)
    }
}

/// 위젯 목록에서 중복을 제거하고 빠진 위젯은 끝에 꺼진 상태로 채워 항상 4개가 순서대로 있게 한다.
func normalizeWidgetItems(_ items: [WidgetItem]) -> [WidgetItem] {
    var seen: Set<WidgetKind> = []
    var result: [WidgetItem] = []
    for item in items where seen.insert(item.type).inserted {
        result.append(item)
    }
    for kind in WidgetKind.allCases where seen.insert(kind).inserted {
        result.append(WidgetItem(type: kind, enabled: false))
    }
    return result
}

func settingWidgetEnabled(_ kind: WidgetKind, enabled: Bool, in items: [WidgetItem]) -> [WidgetItem] {
    normalizeWidgetItems(items).map { item in
        item.type == kind ? WidgetItem(type: kind, enabled: enabled) : item
    }
}

func togglingWidgetEnabled(_ kind: WidgetKind, in items: [WidgetItem]) -> [WidgetItem] {
    let norm = normalizeWidgetItems(items)
    let current = norm.first(where: { $0.type == kind })?.enabled ?? false
    return settingWidgetEnabled(kind, enabled: !current, in: norm)
}

func movingWidget(_ kind: WidgetKind, by offset: Int, in items: [WidgetItem]) -> [WidgetItem] {
    var norm = normalizeWidgetItems(items)
    guard offset != 0, let idx = norm.firstIndex(where: { $0.type == kind }) else { return norm }
    let dst = min(max(0, idx + offset), norm.count - 1)
    guard dst != idx else { return norm }
    let moved = norm.remove(at: idx)
    norm.insert(moved, at: dst)
    return norm
}

enum WidgetsPerSet: String, CaseIterable, Equatable, Hashable, Sendable, Codable {
    case auto = "auto"
    case one = "1"
    case two = "2"
    case three = "3"

    static let defaultValue: WidgetsPerSet = .two

    var label: String {
        switch self {
        case .auto: "자동"
        case .one: "1"
        case .two: "2"
        case .three: "3"
        }
    }

    var limit: Int? {
        switch self {
        case .auto: nil
        case .one: 1
        case .two: 2
        case .three: 3
        }
    }
}

/// 설정·서랍 배치·Dock 복구 파일을 두는 폴더. 시험은 환경 변수로 다른 폴더를 쓴다.
func appSupportDirectory(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
    env["SNIKT_SUPPORT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "Snikt")
}

struct Config: Codable, Equatable {
    var blocks = [
        Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari", "com.apple.systempreferences"]),
        Block(type: .running),
        Block(type: .usage),
    ]
    var usageCommand: [String] = []
    var claudeDirectUsageEnabled = false
    var icons: [String: String] = [:]  // provider → 아이콘 파일 경로
    var replaceSystemDock = false
    var startAtLogin = true
    var hiddenProviders: [String] = []
    var appearance = Appearance()
    var stacks: [FolderStack] = []
    var widgets: [WidgetItem] = WidgetItem.defaultItems
    var widgetsPerSet: WidgetsPerSet = .defaultValue

    var enabledWidgets: [WidgetKind] {
        normalizeWidgetItems(widgets).filter(\.enabled).map(\.type)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try c.decodeIfPresent([Block].self, forKey: .blocks) ?? blocks
        usageCommand = try c.decodeIfPresent([String].self, forKey: .usageCommand) ?? usageCommand
        claudeDirectUsageEnabled = try c.decodeIfPresent(Bool.self, forKey: .claudeDirectUsageEnabled) ?? claudeDirectUsageEnabled
        icons = try c.decodeIfPresent([String: String].self, forKey: .icons) ?? icons
        replaceSystemDock = try c.decodeIfPresent(Bool.self, forKey: .replaceSystemDock) ?? replaceSystemDock
        startAtLogin = try c.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? startAtLogin
        hiddenProviders = try c.decodeIfPresent([String].self, forKey: .hiddenProviders) ?? hiddenProviders
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? appearance
        stacks = try c.decodeIfPresent([FolderStack].self, forKey: .stacks) ?? stacks
        if let rawWidgets = try c.decodeIfPresent([WidgetItem].self, forKey: .widgets) {
            widgets = normalizeWidgetItems(rawWidgets)
        } else {
            widgets = WidgetItem.defaultItems
        }
        widgetsPerSet = try c.decodeIfPresent(WidgetsPerSet.self, forKey: .widgetsPerSet) ?? .defaultValue
    }

    enum Patch {
        case replaceSystemDock(Bool)
        case startAtLogin(Bool)
        case claudeDirectUsageEnabled(Bool)
        case hiddenProviders(([String]) -> [String])
        case blocks(([Block]) -> [Block])
        case appearance((Appearance) -> Appearance)
        case stacks(([FolderStack]) -> [FolderStack])
        case widgets(([WidgetItem]) -> [WidgetItem])
        case widgetsPerSet(WidgetsPerSet)
    }

    static func resolvedBackupDirectory(
        explicit: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let explicit { return explicit }
        if let envDir = env["SNIKT_BACKUP_DIR"], !envDir.isEmpty {
            return URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath)
        }
        if let supportDir = env["SNIKT_SUPPORT_DIR"], !supportDir.isEmpty {
            return URL(fileURLWithPath: (supportDir as NSString).expandingTildeInPath).appending(path: "backup")
        }
        return URL.applicationSupportDirectory.appending(path: "Snikt/backup")
    }

    static var defaultBackupDirectory: URL {
        resolvedBackupDirectory()
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    static func backupConfigOnce(_ originalData: Data, in backupDir: URL, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        if let existing = try? FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil) {
            if let match = existing.first(where: {
                $0.lastPathComponent.hasPrefix("snikt-config-")
                    && $0.pathExtension == "json"
                    && (try? Data(contentsOf: $0)) == originalData
            }) {
                return match
            }
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = fmt.string(from: now)
        var candidate = backupDir.appendingPathComponent("snikt-config-\(stamp).json")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = backupDir.appendingPathComponent("snikt-config-\(stamp)-\(suffix).json")
            suffix += 1
        }
        try originalData.write(to: candidate, options: .atomic)
        return candidate
    }

    private static func mergeBlocks(_ next: [Block], with rawBlocks: [[String: Any]]) throws -> [[String: Any]] {
        let knownAppsKeys: Set<String> = ["type", "title", "apps"]
        var extraAppsFields: [String: Any] = [:]
        for dict in rawBlocks where (dict["type"] as? String) == "apps" {
            for (key, value) in dict where !knownAppsKeys.contains(key) && extraAppsFields[key] == nil {
                extraAppsFields[key] = value
            }
        }
        var seenRawApps = false
        let filteredRaw: [[String: Any]] = rawBlocks.compactMap { dict in
            let type = dict["type"] as? String
            if type == "trash" { return nil }
            if type == "apps" {
                if seenRawApps { return nil }
                seenRawApps = true
                var mergedFirstApps = dict
                for (key, value) in extraAppsFields where mergedFirstApps[key] == nil {
                    mergedFirstApps[key] = value
                }
                return mergedFirstApps
            }
            return dict
        }
        let offset = (next.count == filteredRaw.count + 1) ? 1 : 0
        return try next.enumerated().map { idx, block in
            let encoded = try JSONEncoder().encode(block)
            var dict = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
            let rawIndex = idx - offset
            if rawIndex >= 0, filteredRaw.indices.contains(rawIndex) {
                var existing = filteredRaw[rawIndex]
                for key in ["type", "title", "apps"] { existing.removeValue(forKey: key) }
                for (key, value) in dict { existing[key] = value }
                dict = existing
            }
            return dict
        }
    }

    /// 파일이 없으면 기본값으로 만든다. 읽을 수 없는 파일은 덮어쓰지 않고 오류를 낸다.
    /// 다중 apps·옛 trash 병합이 필요할 때 백업이나 저장에 실패하면 원본은 건드리지 않고 병합된 설정만 메모리로 돌려주며 migrationError 를 함께 알린다.
    static func loadWithMigrationWarning(
        from url: URL,
        backupDirectory: URL? = nil,
        now: Date = Date()
    ) throws -> (config: Config, migrationError: Error?) {
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            var decoded = try JSONDecoder().decode(Config.self, from: data)
            let coalesced = coalesceAppsBlocks(decoded.blocks)
            if coalesced.didMerge {
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw Failure("설정 파일 최상위가 JSON 객체가 아닙니다.")
                }
                decoded.blocks = coalesced.blocks
                do {
                    _ = try backupConfigOnce(data, in: resolvedBackupDirectory(explicit: backupDirectory), now: now)
                    var raw = object
                    let existingRawBlocks = raw["blocks"] as? [[String: Any]] ?? []
                    raw["blocks"] = try mergeBlocks(coalesced.blocks, with: existingRawBlocks)
                    try writeJSON(raw, to: url)
                } catch {
                    return (decoded, error)
                }
            }
            return (decoded, nil)
        }
        let defaults = Config()
        let encoded = try JSONEncoder().encode(defaults)
        let raw = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        try writeJSON(raw, to: url)
        return (defaults, nil)
    }

    static func load(from url: URL, backupDirectory: URL? = nil, now: Date = Date()) throws -> Config {
        try loadWithMigrationWarning(from: url, backupDirectory: backupDirectory, now: now).config
    }

    /// 저장 직전에 디스크의 설정을 다시 읽어 해석하고, 실패하면 중단한다.
    /// 파일이 중간에 사라졌으면 메모리의 설정(fallback)을 바탕으로 이번에 바꾼 키만 고쳐 쓴다.
    @discardableResult
    static func update(at url: URL, fallback: Config = Config(), backupDirectory: URL? = nil, now: Date = Date(), _ patch: Patch) throws -> Config {
        var disk: Config
        var raw: [String: Any]
        var originalDiskData: Data?
        let existed = FileManager.default.fileExists(atPath: url.path)
        if existed {
            let data = try Data(contentsOf: url)
            originalDiskData = data
            disk = try JSONDecoder().decode(Config.self, from: data)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure("설정 파일 최상위가 JSON 객체가 아닙니다.")
            }
            raw = object
        } else {
            disk = fallback
            disk.blocks = coalesceAppsBlocks(disk.blocks).blocks
            let encoded = try JSONEncoder().encode(disk)
            raw = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        }
        switch patch {
        case .replaceSystemDock(let value):
            disk.replaceSystemDock = value
            raw["replaceSystemDock"] = value
        case .startAtLogin(let value):
            disk.startAtLogin = value
            raw["startAtLogin"] = value
        case .claudeDirectUsageEnabled(let value):
            disk.claudeDirectUsageEnabled = value
            raw["claudeDirectUsageEnabled"] = value
        case .hiddenProviders(let transform):
            let next = transform(disk.hiddenProviders)
            disk.hiddenProviders = next
            raw["hiddenProviders"] = next
        case .blocks(let transform):
            let diskNeedsMigration = coalesceAppsBlocks(disk.blocks).didMerge
            let next = coalesceAppsBlocks(transform(disk.blocks)).blocks
            if existed && next == disk.blocks { return disk }
            if diskNeedsMigration, let originalDiskData {
                _ = try backupConfigOnce(originalDiskData, in: resolvedBackupDirectory(explicit: backupDirectory), now: now)
            }
            let existingRawBlocks = raw["blocks"] as? [[String: Any]] ?? []
            raw["blocks"] = try mergeBlocks(next, with: existingRawBlocks)
            disk.blocks = next
        case .appearance(let transform):
            let rawNext = transform(disk.appearance)
            let next = Appearance(iconSize: rawNext.iconSize, opacity: rawNext.opacity, position: rawNext.position,
                                  hideMode: rawNext.hideMode, magnification: rawNext.magnification)
            disk.appearance = next
            var rawAppearance = (raw["appearance"] as? [String: Any]) ?? [:]
            rawAppearance["iconSize"] = Double(next.iconSize)
            rawAppearance["opacity"] = (next.opacity * 1000).rounded() / 1000
            rawAppearance["position"] = next.position.rawValue
            rawAppearance["autoHide"] = next.autoHide
            rawAppearance["hideMode"] = next.hideMode.rawValue
            rawAppearance["magnification"] = next.magnification
            raw["appearance"] = rawAppearance
        case .stacks(let transform):
            let next = transform(disk.stacks)
            if existed && next == disk.stacks { return disk }
            disk.stacks = next
            let encoded = try JSONEncoder().encode(next)
            raw["stacks"] = (try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]) ?? []
        case .widgets(let transform):
            let next = normalizeWidgetItems(transform(disk.widgets))
            if existed && next == disk.widgets { return disk }
            disk.widgets = next
            let encoded = try JSONEncoder().encode(next)
            raw["widgets"] = (try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]) ?? []
        case .widgetsPerSet(let next):
            if existed && next == disk.widgetsPerSet { return disk }
            disk.widgetsPerSet = next
            raw["widgetsPerSet"] = next.rawValue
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

struct ShownFolder: Equatable {
    let name: String
    let previewApps: [String]
    let apps: [AppEntry]
    let running: Bool
    let itemIndex: Int
    let firstConfigAppID: String?
}

enum ShownItem: Equatable {
    case app(AppEntry)
    case folder(ShownFolder)
}

struct ShownBlock: Equatable {
    let type: Block.Kind
    var title: String?
    var items: [ShownItem]
    var blockIndex: Int?

    var apps: [AppEntry] {
        items.compactMap {
            if case .app(let entry) = $0 { return entry }
            return nil
        }
    }

    init(type: Block.Kind, title: String? = nil, items: [ShownItem], blockIndex: Int? = nil) {
        self.type = type
        self.title = title
        self.items = items
        self.blockIndex = blockIndex
    }

    init(type: Block.Kind, title: String? = nil, apps: [AppEntry] = [], blockIndex: Int? = nil) {
        self.type = type
        self.title = title
        self.items = apps.map(ShownItem.app)
        self.blockIndex = blockIndex
    }
}

/// 고정 목록 전체(블록 바깥 앱 + 모든 폴더 안 앱)에 들어 있는 번들 ID 집합.
func allPinnedAppIDs(in blocks: [Block]) -> Set<String> {
    var result = Set<String>()
    for block in blocks where block.type == .apps {
        for item in block.apps ?? [] {
            switch item {
            case .app(let id):
                result.insert(id)
            case .folder(let folder):
                result.formUnion(folder.apps)
            }
        }
    }
    return result
}

/// 폴더 타일 2×2 미리보기에 쓸 설치된 앱 최대 4개(앞에서부터 순서대로).
func previewFolderApps(in folder: AppFolder, installed: (String) -> Bool) -> [String] {
    Array(folder.apps.filter(installed).prefix(4))
}

/// apps 블록이 2개 이상이면 첫 apps 블록 자리에 순서를 보존해 하나로 합치고(중복 앱 제거, 앱 폴더 유지),
/// 별도 trash 블록이 있으면 고정 앱 영역([앱 서랍] → 고정 앱들 → [휴지통])으로 통합하기 위해 제거한다.
func coalesceAppsBlocks(_ blocks: [Block]) -> (blocks: [Block], didMerge: Bool) {
    let appsIndices = blocks.indices.filter { blocks[$0].type == .apps }
    let hasTrash = blocks.contains { $0.type == .trash }
    guard appsIndices.count >= 2 || hasTrash else {
        return (blocks, false)
    }
    if appsIndices.isEmpty {
        return ([Block(type: .apps, apps: [])] + blocks.filter { $0.type != .trash }, true)
    }
    if appsIndices.count == 1 {
        return (blocks.filter { $0.type != .trash }, true)
    }
    let firstIdx = appsIndices[0]
    var seenApps = Set<String>()
    var mergedItems: [PinnedItem] = []
    for idx in appsIndices {
        for item in blocks[idx].apps ?? [] {
            switch item {
            case .app(let id):
                guard !id.isEmpty, seenApps.insert(id).inserted else { continue }
                mergedItems.append(.app(id))
            case .folder(var folder):
                if folder.apps.isEmpty {
                    mergedItems.append(.folder(folder))
                    continue
                }
                var uniqueInFolder: [String] = []
                for id in folder.apps where !id.isEmpty && seenApps.insert(id).inserted {
                    uniqueInFolder.append(id)
                }
                if uniqueInFolder.isEmpty { continue }
                folder.apps = uniqueInFolder
                mergedItems.append(.folder(folder))
            }
        }
    }
    let mergedTitle = appsIndices.compactMap { blocks[$0].title }
        .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        ?? blocks[firstIdx].title
    var result: [Block] = []
    for (idx, block) in blocks.enumerated() {
        if idx == firstIdx {
            var mergedBlock = block
            mergedBlock.title = mergedTitle
            mergedBlock.apps = mergedItems
            result.append(mergedBlock)
        } else if block.type != .apps && block.type != .trash {
            result.append(block)
        }
    }
    return (result, true)
}

enum AppsPlateEntry: Equatable, Sendable {
    case drawer
    case pinned(ShownItem)
    case trash
}

/// 단일 고정 앱 판 안의 표시 순서: 항상 [앱 서랍] → 고정 항목들 → [휴지통].
/// 가로(상·하) 배치는 왼쪽→오른쪽, 세로(좌·우) 배치는 위→아래 순서다.
func appsPlateEntries(for items: [ShownItem]) -> [AppsPlateEntry] {
    [.drawer] + items.map(AppsPlateEntry.pinned) + [.trash]
}

enum AppsPlateSlotKind: Equatable, Sendable {
    case title
    case drawer
    case pinned(PinnedTarget)
    case placeholder
    case trash
}

/// 고정 앱 판 안([선택 제목] → 앱 서랍 → 고정 항목들 → 휴지통)에서 끌기 빈칸(placeholder) 삽입 위치를 계산한다.
/// 어떤 경우에도 앱 서랍 앞이나 휴지통 뒤로 들어가지 않는다.
func appsPlatePlaceholderIndex(in slots: [AppsPlateSlotKind], before: PinnedTarget?) -> Int {
    let minIndex: Int = if let drawerIdx = slots.firstIndex(of: .drawer) {
        drawerIdx + 1
    } else if let titleIdx = slots.firstIndex(of: .title) {
        titleIdx + 1
    } else {
        0
    }
    let maxIndex = max(minIndex, slots.firstIndex(of: .trash) ?? slots.count)
    if let before,
       let targetIdx = slots.enumerated().first(where: { $0.offset >= minIndex && $0.element == .pinned(before) })?.offset {
        return min(max(targetIdx, minIndex), maxIndex)
    }
    return maxIndex
}

/// 설정 순서대로 그릴 블록.
/// 고정 앱(apps)은 안에 [앱 서랍]과 [휴지통]이 항상 들어가므로 단일 판으로 항상 표시하고,
/// running 은 폴더 안 앱을 포함해 고정되지 않은 실행 중 앱만 담으며 running·usage 는 처음 것만 쓴다.
/// 설정된 블록 중 그릴 것이 없거나 needsUsage 면 안내를 보일 usage 를 붙인다.
func blocksToShow(_ blocks: [Block], running: [String], installed: (String) -> Bool,
                  needsUsage: Bool = false) -> [ShownBlock] {
    let normalized = coalesceAppsBlocks(blocks).blocks
    let live = Set(running)
    let pinned = allPinnedAppIDs(in: normalized)
    func entries(_ ids: [String]) -> [AppEntry] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.map { AppEntry(id: $0, running: live.contains($0)) }
    }
    var shown: [ShownBlock] = []
    for (index, block) in normalized.enumerated() {
        switch block.type {
        case .apps:
            var seenInBlock = Set<String>()
            var items: [ShownItem] = []
            for (itemIndex, item) in (block.apps ?? []).enumerated() {
                switch item {
                case .app(let id):
                    guard (live.contains(id) || installed(id)), seenInBlock.insert(id).inserted else { continue }
                    items.append(.app(AppEntry(id: id, running: live.contains(id))))
                case .folder(let folder):
                    let visibleIDs = folder.apps.filter { (live.contains($0) || installed($0)) && seenInBlock.insert($0).inserted }
                    let folderEntries = visibleIDs.map { AppEntry(id: $0, running: live.contains($0)) }
                    let previews = previewFolderApps(in: folder, installed: installed)
                    guard !folderEntries.isEmpty || !previews.isEmpty else { continue }
                    items.append(.folder(ShownFolder(
                        name: folder.name,
                        previewApps: previews,
                        apps: folderEntries,
                        running: folderEntries.contains(where: \.running),
                        itemIndex: itemIndex,
                        firstConfigAppID: folder.apps.first
                    )))
                }
            }
            let title = block.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            shown.append(ShownBlock(type: .apps, title: title.isEmpty ? nil : title, items: items, blockIndex: index))
        case .running:
            let apps = entries(running.filter { !pinned.contains($0) })
            if !apps.isEmpty && !shown.contains(where: { $0.type == .running }) { shown.append(ShownBlock(type: .running, apps: apps)) }
        case .usage:
            if !shown.contains(where: { $0.type == .usage }) { shown.append(ShownBlock(type: .usage)) }
        case .trash:
            break
        }
    }
    let hadConfiguredBlock = !shown.isEmpty
    if !shown.contains(where: { $0.type == .apps }) {
        shown.insert(ShownBlock(type: .apps, items: [], blockIndex: 0), at: 0)
    }
    if (needsUsage || !hadConfiguredBlock) && !shown.contains(where: { $0.type == .usage }) {
        shown.append(ShownBlock(type: .usage))
    }
    return shown
}

// MARK: 아이콘·폴더 편집·끌기 판정

let finderBundleID = "com.apple.finder"
let unremovableApps: Set<String> = [finderBundleID]

struct RunningAppTarget: Equatable, Sendable {
    let pid: Int32
    let bundleID: String
    let isTerminated: Bool
}

enum LoginItemAction: Equatable, Sendable {
    case add
    case remove
    case keepExisting
}

/// 로그인 시 열기 클릭 시 현재 상태 파악 여부와 실제 등록 여부에 따라 수행할 동작을 정한다.
/// 상태를 모르던 상태에서 이미 켜져 있는 항목을 누르면 삭제하지 않고 상태만 맞춘다.
func planLoginItemAction(wasStateKnown: Bool, isCurrentlyEnabled: Bool) -> LoginItemAction {
    if !wasStateKnown && isCurrentlyEnabled { return .keepExisting }
    return isCurrentlyEnabled ? .remove : .add
}

/// 보관한 창 순번의 제목이 현재와 같으면 그 순번을 쓰고, 다르면 제목으로 유일하게 일치하는 창만 고른다.
/// 같은 제목이 여럿이거나 없으면 nil 을 돌려주어 엉뚱한 창을 올리지 않는다.
func resolveAXWindowIndex(savedIndex: Int, savedTitle: String, currentTitles: [String]) -> Int? {
    if currentTitles.indices.contains(savedIndex), currentTitles[savedIndex] == savedTitle {
        return savedIndex
    }
    let matches = currentTitles.indices.filter { currentTitles[$0] == savedTitle }
    return matches.count == 1 ? matches[0] : nil
}

/// 종료·강제 종료 직전에 대상 PID 가 여전히 같은 번들 ID 로 살아 있는지 확인한다(불일치 시 아무 앱에도 보내지 않음).
func validatedTerminationPID(targetPID: Int32, expectedBundleID: String, runningApps: [RunningAppTarget]) -> Int32? {
    guard expectedBundleID != finderBundleID else { return nil }
    guard let match = runningApps.first(where: { $0.pid == targetPID }),
          !match.isTerminated,
          match.bundleID == expectedBundleID else {
        return nil
    }
    return match.pid
}

enum AppContextMenuAction: Equatable {
    case open
    case showInFinder
    case toggleKeepInDock
    case toggleLoginItem
    case createFolder
    case extractFromFolder
    case showAllWindows
    case hide
    case unhide
    case hideOthers
    case quit
    case forceQuit
}

struct AppContextMenuEntry: Equatable {
    let title: String
    let action: AppContextMenuAction
    let isAlternate: Bool
    let isChecked: Bool
    let isEnabled: Bool

    init(_ title: String, action: AppContextMenuAction, isAlternate: Bool = false, isChecked: Bool = false, isEnabled: Bool = true) {
        self.title = title
        self.action = action
        self.isAlternate = isAlternate
        self.isChecked = isChecked
        self.isEnabled = isEnabled
    }
}

enum AppTileClickAction: Equatable, Sendable {
    case openOrActivate
    case revealInFinder
    case hideTarget
    case openAndHidePrevious
    case openAndHideOthers
}

/// 앱 타일 클릭(기본·⌘·⌥·⌥⌘) 시 기본 Dock 과 같은 동작을 판정한다.
func classifyAppTileClick(hasCommand: Bool, hasOption: Bool, isTargetActiveAndVisible: Bool) -> AppTileClickAction {
    if hasCommand && hasOption { return .openAndHideOthers }
    if hasCommand { return .revealInFinder }
    if hasOption { return isTargetActiveAndVisible ? .hideTarget : .openAndHidePrevious }
    return .openOrActivate
}

/// 앱 아이콘 우클릭 메뉴의 옵션 하위 메뉴와 실행 제어 항목을 구성한다.
func appContextMenuSpec(
    appID: String,
    isPinned: Bool,
    inFolder: Bool,
    isRunning: Bool,
    isHidden: Bool,
    hasURL: Bool,
    configEditable: Bool
) -> (options: [AppContextMenuEntry], actions: [AppContextMenuEntry]) {
    var options: [AppContextMenuEntry] = []
    if inFolder {
        options.append(AppContextMenuEntry("폴더에서 빼기", action: .extractFromFolder, isEnabled: configEditable))
    }
    if canPinApp(appID) {
        let canToggle = isPinned ? canRemovePinnedApp(appID) : true
        options.append(AppContextMenuEntry(
            "Dock 에 유지",
            action: .toggleKeepInDock,
            isChecked: isPinned,
            isEnabled: configEditable && canToggle
        ))
    }
    if hasURL {
        options.append(AppContextMenuEntry("로그인 시 열기", action: .toggleLoginItem))
        options.append(AppContextMenuEntry("Finder 에서 보기", action: .showInFinder))
    }
    if !inFolder && canPutAppInFolder(appID) {
        options.append(AppContextMenuEntry("새 폴더에 넣기", action: .createFolder, isEnabled: configEditable))
    }

    var actions: [AppContextMenuEntry] = []
    if isRunning {
        actions.append(AppContextMenuEntry("모든 윈도우 보기", action: .showAllWindows))
        actions.append(AppContextMenuEntry(isHidden ? "보기" : "가리기", action: isHidden ? .unhide : .hide))
        actions.append(AppContextMenuEntry("기타 가리기", action: .hideOthers, isAlternate: true))
        if appID != finderBundleID {
            actions.append(AppContextMenuEntry("종료", action: .quit))
            actions.append(AppContextMenuEntry("강제 종료", action: .forceQuit, isAlternate: true))
        }
    } else {
        actions.append(AppContextMenuEntry("열기", action: .open, isEnabled: hasURL))
    }
    return (options, actions)
}

func canPinApp(_ id: String) -> Bool { !id.isEmpty && !id.hasPrefix("pid:") }
func canRemovePinnedApp(_ id: String) -> Bool { !unremovableApps.contains(id) }
/// Finder·휴지통·사용량은 폴더에 넣지 못한다.
func canPutAppInFolder(_ id: String) -> Bool { canPinApp(id) && !unremovableApps.contains(id) }

enum PinnedTarget: Equatable, Sendable {
    case app(String)
    case folder(index: Int, firstAppID: String?)
}

/// 폴더에서 앱이 빠져 남은 개수를 검사한다(미설치 앱도 설정에 적힌 대로 센다).
/// 0개면 없애고(nil), 1개면 폴더를 풀어 그 앱(.app)을 돌려준다.
func dissolvedFolderItem(_ folder: AppFolder) -> PinnedItem? {
    switch folder.apps.count {
    case 0: nil
    case 1: .app(folder.apps[0])
    default: .folder(folder)
    }
}

/// 고정 목록 전체(블록 바깥·폴더 안)에서 지정한 앱을 빼고, 줄어든 폴더가 1개면 풀고 0개면 없앤다.
private func removeAppEverywhere(_ id: String, from blocks: [Block]) -> [Block] {
    var next = blocks
    for i in next.indices where next[i].type == .apps {
        guard let items = next[i].apps else { continue }
        var updated: [PinnedItem] = []
        for item in items {
            switch item {
            case .app(let appID):
                if appID != id { updated.append(item) }
            case .folder(var folder):
                if folder.apps.contains(id) {
                    folder.apps.removeAll { $0 == id }
                    if let replacement = dissolvedFolderItem(folder) {
                        updated.append(replacement)
                    }
                } else {
                    updated.append(item)
                }
            }
        }
        next[i].apps = updated
    }
    return next
}

func resolvePinnedTargetIndex(_ target: PinnedTarget, in items: [PinnedItem]) -> Int? {
    switch target {
    case .app(let id):
        return items.firstIndex {
            if case .app(let a) = $0 { return a == id }
            return false
        }
    case .folder(let index, let firstAppID):
        if items.indices.contains(index), case .folder(let f) = items[index] {
            if firstAppID == nil || f.apps.first == firstAppID || (firstAppID.map(f.apps.contains) ?? false) {
                return index
            }
        }
        if let firstAppID {
            if let found = items.firstIndex(where: {
                if case .folder(let f) = $0 { return f.apps.contains(firstAppID) }
                return false
            }) {
                return found
            }
            return nil
        }
        if items.indices.contains(index), case .folder = items[index] {
            return index
        }
        return nil
    }
}

/// 고정 항목(앱 또는 폴더)을 단일 apps 블록의 특정 항목 앞(nil 이면 끝)으로 옮긴다(두 번째 apps 블록을 만들지 않는다).
func movePinnedItem(_ source: PinnedTarget, in blocks: [Block], fromBlock sourceBlock: Int? = nil, toBlock targetBlock: Int, before beforeTarget: PinnedTarget? = nil) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard let appsIdx = base.firstIndex(where: { $0.type == .apps }) else {
        if case .app(let id) = source, canPinApp(id) {
            return [Block(type: .apps, apps: [.app(id)])] + base
        }
        return base
    }
    switch source {
    case .app(let id):
        guard canPinApp(id) else { return base }
        if beforeTarget == .app(id), (base[appsIdx].apps ?? []).contains(.app(id)) { return base }
        var effectiveBefore = beforeTarget
        if let beforeTarget, case .folder = beforeTarget,
           let targetItems = base[appsIdx].apps,
           let beforeIdx = resolvePinnedTargetIndex(beforeTarget, in: targetItems),
           case .folder(let targetFolder) = targetItems[beforeIdx],
           targetFolder.apps.contains(id) {
            let remaining = targetFolder.apps.filter { $0 != id }
            if remaining.count >= 2 {
                effectiveBefore = .folder(index: beforeIdx, firstAppID: remaining.first)
            } else if let sole = remaining.first {
                effectiveBefore = .app(sole)
            } else if beforeIdx + 1 < targetItems.count {
                switch targetItems[beforeIdx + 1] {
                case .app(let nextID): effectiveBefore = .app(nextID)
                case .folder(let nextF): effectiveBefore = .folder(index: beforeIdx + 1, firstAppID: nextF.apps.first)
                }
            } else {
                effectiveBefore = nil
            }
        }
        var next = removeAppEverywhere(id, from: base)
        var items = next[appsIdx].apps ?? []
        let insertAt = effectiveBefore.flatMap { resolvePinnedTargetIndex($0, in: items) } ?? items.count
        items.insert(.app(id), at: insertAt)
        next[appsIdx].apps = items
        return next
    case .folder(let srcIdx, let firstAppID):
        guard let resolvedSrc = resolvePinnedTargetIndex(.folder(index: srcIdx, firstAppID: firstAppID), in: base[appsIdx].apps ?? []),
              case .folder(let folder) = base[appsIdx].apps?[resolvedSrc] else {
            return base
        }
        if let beforeTarget,
           resolvePinnedTargetIndex(beforeTarget, in: base[appsIdx].apps ?? []) == resolvedSrc {
            return base
        }
        var next = base
        next[appsIdx].apps?.remove(at: resolvedSrc)
        var items = next[appsIdx].apps ?? []
        let insertAt = beforeTarget.flatMap { resolvePinnedTargetIndex($0, in: items) } ?? items.count
        items.insert(.folder(folder), at: insertAt)
        next[appsIdx].apps = items
        return next
    }
}

/// 고정 앱을 단일 apps 블록의 특정 앱 앞(nil 이면 끝)으로 옮기거나 새로 고정한다. 중복과 두 번째 apps 블록은 만들지 않는다.
func movePinnedApp(_ id: String, in blocks: [Block], toBlock targetBlock: Int, before beforeAppID: String? = nil) -> [Block] {
    movePinnedItem(.app(id), in: blocks, toBlock: targetBlock, before: beforeAppID.map(PinnedTarget.app))
}

/// 앱을 고정한다. 이미 고정돼 있으면 중복 추가하지 않고, 위치가 지정된 경우에만 단일 apps 블록 안에서 옮긴다.
func pinApp(_ id: String, into blocks: [Block], blockIndex: Int? = nil, before beforeAppID: String? = nil) -> [Block] {
    pinAppToTarget(id, into: blocks, blockIndex: blockIndex, before: beforeAppID.map(PinnedTarget.app))
}

func pinAppToTarget(_ id: String, into blocks: [Block], blockIndex: Int? = nil, before beforeTarget: PinnedTarget? = nil) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard canPinApp(id) else { return base }
    let alreadyPinned = allPinnedAppIDs(in: base).contains(id)
    if let firstApps = base.firstIndex(where: { $0.type == .apps }) {
        if alreadyPinned {
            guard blockIndex != nil || beforeTarget != nil else { return base }
        }
        return movePinnedItem(.app(id), in: base, toBlock: firstApps, before: beforeTarget)
    }
    return [Block(type: .apps, apps: [.app(id)])] + base
}

/// 고정 앱을 해제한다(폴더 안에 있으면 폴더에서 빼고 1개 남으면 폴더를 풀며 0개면 폴더를 없앤다). Finder 는 삭제하지 않는다.
func removePinnedApp(_ id: String, from blocks: [Block]) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard canRemovePinnedApp(id) else { return base }
    return removeAppEverywhere(id, from: base)
}

/// 앱을 다른 아이콘이나 폴더 "위"에 놓아 새 폴더를 만들거나 기존 폴더에 넣는다.
/// 바깥이나 다른 폴더에 있던 같은 앱은 빠져서 단일 고정 목록에 한 번만 남는다.
func putAppInFolder(_ id: String, into blocks: [Block], blockIndex: Int, target: PinnedTarget) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard canPutAppInFolder(id), let appsIdx = base.firstIndex(where: { $0.type == .apps }) else { return base }
    switch target {
    case .app(let targetAppID):
        guard targetAppID != id, canPutAppInFolder(targetAppID) else { return base }
        guard (base[appsIdx].apps ?? []).contains(.app(targetAppID)) else { return base }
        var next = removeAppEverywhere(id, from: base)
        guard var items = next[appsIdx].apps,
              let idx = items.firstIndex(of: .app(targetAppID)) else { return base }
        items[idx] = .folder(AppFolder(name: AppFolder.defaultName, apps: [targetAppID, id]))
        next[appsIdx].apps = items
        return next
    case .folder(let folderIdx, let firstAppID):
        guard let initialItems = base[appsIdx].apps,
              let origIdx = resolvePinnedTargetIndex(.folder(index: folderIdx, firstAppID: firstAppID), in: initialItems),
              case .folder(let origFolder) = initialItems[origIdx] else { return base }
        if origFolder.apps.contains(id) { return base }
        let anchorAppID = origFolder.apps.first
        var next = removeAppEverywhere(id, from: base)
        guard var items = next[appsIdx].apps,
              let newIdx = resolvePinnedTargetIndex(.folder(index: min(origIdx, max(0, items.count - 1)), firstAppID: anchorAppID), in: items),
              case .folder(var targetFolder) = items[newIdx] else { return base }
        targetFolder.apps.append(id)
        items[newIdx] = .folder(targetFolder)
        next[appsIdx].apps = items
        return next
    }
}

/// 오른쪽 클릭 "새 폴더에 넣기": 선택한 앱 자리(없으면 단일 apps 블록 끝)에 새 폴더를 만든다(두 번째 apps 블록을 만들지 않는다).
func createNewFolder(with appID: String, in blocks: [Block]) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard canPutAppInFolder(appID) else { return base }
    if let b = base.firstIndex(where: { $0.type == .apps }),
       let idx = (base[b].apps ?? []).firstIndex(of: .app(appID)) {
        var next = base
        next[b].apps?[idx] = .folder(AppFolder(name: AppFolder.defaultName, apps: [appID]))
        return next
    }
    var next = removeAppEverywhere(appID, from: base)
    let folderItem = PinnedItem.folder(AppFolder(name: AppFolder.defaultName, apps: [appID]))
    if let firstApps = next.firstIndex(where: { $0.type == .apps }) {
        var items = next[firstApps].apps ?? []
        items.append(folderItem)
        next[firstApps].apps = items
        return next
    }
    return [Block(type: .apps, apps: [folderItem])] + next
}

/// 폴더 안 앱을 바깥(폴더 바로 뒤)으로 빼고, 남은 앱이 1개면 폴더를 풀고 0개면 폴더를 없앤다.
func extractAppFromFolder(_ appID: String, in blocks: [Block]) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard canPinApp(appID) else { return base }
    var next = base
    if let b = next.firstIndex(where: { $0.type == .apps }), var items = next[b].apps {
        for idx in items.indices {
            guard case .folder(var folder) = items[idx], folder.apps.contains(appID) else { continue }
            folder.apps.removeAll { $0 == appID }
            if let kept = dissolvedFolderItem(folder) {
                items[idx] = kept
                items.insert(.app(appID), at: idx + 1)
            } else {
                items[idx] = .app(appID)
            }
            next[b].apps = items
            return next
        }
    }
    return base
}

/// 폴더 안 앱들의 순서를 바꾼다.
func reorderAppInFolder(_ appID: String, before beforeAppID: String?, in blocks: [Block], blockIndex: Int, target: PinnedTarget) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard let appsIdx = base.firstIndex(where: { $0.type == .apps }),
          var items = base[appsIdx].apps,
          let idx = resolvePinnedTargetIndex(target, in: items),
          case .folder(var folder) = items[idx],
          folder.apps.contains(appID) else { return base }
    if beforeAppID == appID { return base }
    folder.apps.removeAll { $0 == appID }
    let insertAt = beforeAppID.flatMap { folder.apps.firstIndex(of: $0) } ?? folder.apps.count
    folder.apps.insert(appID, at: insertAt)
    items[idx] = .folder(folder)
    var next = base
    next[appsIdx].apps = items
    return next
}

/// 폴더 이름을 바꾼다(빈 문자열이면 기본값 "폴더"). 모르는 키(extraFields)와 앱 목록은 그대로 지킨다.
func renameFolder(to newName: String, in blocks: [Block], blockIndex: Int, target: PinnedTarget) -> [Block] {
    let base = coalesceAppsBlocks(blocks).blocks
    guard let appsIdx = base.firstIndex(where: { $0.type == .apps }),
          var items = base[appsIdx].apps,
          let idx = resolvePinnedTargetIndex(target, in: items),
          case .folder(var folder) = items[idx] else { return base }
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    folder.name = trimmed.isEmpty ? AppFolder.defaultName : trimmed
    items[idx] = .folder(folder)
    var next = base
    next[appsIdx].apps = items
    return next
}

enum DockDropResult: Equatable {
    case move(blockIndex: Int, beforeAppID: String?)
    case moveBeforeTarget(blockIndex: Int, before: PinnedTarget)
    case onto(blockIndex: Int, target: PinnedTarget)
    case remove
    case cancel
}

struct AppsBlockDropArea: Equatable {
    struct IconSlot: Equatable {
        let target: PinnedTarget
        let midX: CGFloat
        var midY: CGFloat
        var length: CGFloat
        var acceptsFolderDrop: Bool

        var appID: String? {
            if case .app(let id) = target { return id }
            return nil
        }

        init(appID: String, midX: CGFloat, midY: CGFloat = 0, length: CGFloat = 0, acceptsFolderDrop: Bool? = nil) {
            self.target = .app(appID)
            self.midX = midX
            self.midY = midY
            self.length = length
            self.acceptsFolderDrop = acceptsFolderDrop ?? canPutAppInFolder(appID)
        }

        init(target: PinnedTarget, midX: CGFloat, midY: CGFloat, length: CGFloat, acceptsFolderDrop: Bool = true) {
            self.target = target
            self.midX = midX
            self.midY = midY
            self.length = length
            self.acceptsFolderDrop = acceptsFolderDrop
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

/// 포인터가 대상 아이콘의 가운데 50% 안인지 판정한다.
func isInsideIconCenterHalf(coord: CGFloat, mid: CGFloat, length: CGFloat) -> Bool {
    guard length > 0 else { return false }
    return abs(coord - mid) <= length * 0.25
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

/// 끌기 끝 지점(화면 좌표)으로 폴더 넣기("위": 가운데 50%)·순서 이동("사이")·삭제·취소를 판정한다.
/// 가로 배치는 왼쪽→오른쪽(midX 증가), 세로 배치는 위→아래(화면 좌표 midY 감소) 순서로 슬롯을 고른다.
func classifyDrop(point: CGPoint, barFrame: CGRect, appsBlocks: [AppsBlockDropArea],
                  removable: Bool, position: DockPosition = .bottom,
                  canFolderDrop: Bool = true,
                  removeThreshold: CGFloat = 60) -> DockDropResult {
    let dx: CGFloat = position.isVertical ? -18 : -10
    let dy: CGFloat = position.isVertical ? -10 : -18
    for block in appsBlocks where block.frame.insetBy(dx: dx, dy: dy).contains(point) {
        if canFolderDrop {
            for slot in block.icons where slot.acceptsFolderDrop {
                let inCenter = position.isVertical
                    ? isInsideIconCenterHalf(coord: point.y, mid: slot.midY, length: slot.length)
                    : isInsideIconCenterHalf(coord: point.x, mid: slot.midX, length: slot.length)
                if inCenter {
                    return .onto(blockIndex: block.blockIndex, target: slot.target)
                }
            }
        }
        let nextSlot: AppsBlockDropArea.IconSlot? = if position.isVertical {
            block.icons.first(where: { $0.midY <= point.y })
        } else {
            block.icons.first(where: { $0.midX >= point.x })
        }
        guard let nextSlot else {
            return .move(blockIndex: block.blockIndex, beforeAppID: nil)
        }
        if case .app(let appID) = nextSlot.target {
            return .move(blockIndex: block.blockIndex, beforeAppID: appID)
        }
        return .moveBeforeTarget(blockIndex: block.blockIndex, before: nextSlot.target)
    }
    if removable && isPastRemoveThreshold(point: point, barFrame: barFrame, position: position, threshold: removeThreshold) {
        return .remove
    }
    return .cancel
}

struct StickyOntoTarget: Equatable {
    let blockIndex: Int
    let target: PinnedTarget
    let coord: CGFloat
    let length: CGFloat
}

/// 빈칸(placeholder)이 열리며 아이콘이 밀려도 폴더 놓기("위") 판정이 튕기지 않도록
/// 기준 배치(빈칸 없는 자리)와 현재 보이는 배치를 함께 써서 판정한다.
func classifyDropWithBaseline(
    point: CGPoint,
    barFrame: CGRect,
    baselineBlocks: [AppsBlockDropArea],
    liveBlocks: [AppsBlockDropArea]? = nil,
    stickyOnto: StickyOntoTarget? = nil,
    removable: Bool,
    position: DockPosition = .bottom,
    canFolderDrop: Bool = true,
    removeThreshold: CGFloat = 60
) -> (result: DockDropResult, stickyOnto: StickyOntoTarget?) {
    let dx: CGFloat = position.isVertical ? -18 : -10
    let dy: CGFloat = position.isVertical ? -10 : -18
    let pointCoord = position.isVertical ? point.y : point.x

    if canFolderDrop, let sticky = stickyOnto,
       let block = baselineBlocks.first(where: { $0.blockIndex == sticky.blockIndex }),
       block.frame.insetBy(dx: dx, dy: dy).contains(point) {
        let inSticky = isInsideIconCenterHalf(coord: pointCoord, mid: sticky.coord, length: sticky.length)
        let inBaselineSlot = block.icons.first(where: { $0.target == sticky.target && $0.acceptsFolderDrop }).map { slot in
            isInsideIconCenterHalf(coord: pointCoord, mid: position.isVertical ? slot.midY : slot.midX, length: slot.length)
        } ?? false
        if inSticky || inBaselineSlot {
            return (.onto(blockIndex: sticky.blockIndex, target: sticky.target), sticky)
        }
    }

    let baselineResult = classifyDrop(point: point, barFrame: barFrame, appsBlocks: baselineBlocks,
                                      removable: removable, position: position,
                                      canFolderDrop: canFolderDrop, removeThreshold: removeThreshold)
    if case .onto(let blockIndex, let target) = baselineResult,
       let block = baselineBlocks.first(where: { $0.blockIndex == blockIndex }),
       let slot = block.icons.first(where: { $0.target == target }) {
        let mid = position.isVertical ? slot.midY : slot.midX
        return (baselineResult, StickyOntoTarget(blockIndex: blockIndex, target: target, coord: mid, length: slot.length))
    }

    if canFolderDrop, let liveBlocks {
        for block in liveBlocks where block.frame.insetBy(dx: dx, dy: dy).contains(point) {
            for slot in block.icons where slot.acceptsFolderDrop {
                let mid = position.isVertical ? slot.midY : slot.midX
                if isInsideIconCenterHalf(coord: pointCoord, mid: mid, length: slot.length) {
                    return (.onto(blockIndex: block.blockIndex, target: slot.target),
                            StickyOntoTarget(blockIndex: block.blockIndex, target: slot.target, coord: mid, length: slot.length))
                }
            }
        }
    }

    return (baselineResult, nil)
}

// MARK: 폴더 펼친 판 배치·모션

let folderGridColumns = 5

struct DockMotion: Equatable, Sendable {
    let reduceMotion: Bool

    var isEnabled: Bool { !reduceMotion }
    var dragShiftDuration: TimeInterval { reduceMotion ? 0 : 0.16 }
    var popupOpenDuration: TimeInterval { reduceMotion ? 0 : 0.18 }
    var popupCloseDuration: TimeInterval { reduceMotion ? 0 : 0.13 }
    var autoHideShowDuration: TimeInterval { reduceMotion ? 0 : autoHideSlideInDuration }
    var autoHideHideDuration: TimeInterval { reduceMotion ? 0 : autoHideSlideOutDuration }
    var coldLaunchBounceDuration: TimeInterval { reduceMotion ? 0 : 0.52 }
    var runningBounceDuration: TimeInterval { reduceMotion ? 0 : 0.24 }
    var bounceMagnificationResetDuration: TimeInterval { reduceMotion ? 0 : 0.10 }
    var positionExitDuration: TimeInterval { reduceMotion ? 0 : 0.09 }
    var positionEnterDuration: TimeInterval { reduceMotion ? 0 : 0.18 }
    var sizeTransitionDuration: TimeInterval { reduceMotion ? 0 : 0.16 }
    var drawerOpenCloseDuration: TimeInterval { reduceMotion ? 0 : 0.20 }
    var drawerPageSlideDuration: TimeInterval { reduceMotion ? 0 : 0.24 }
    var drawerDragShiftDuration: TimeInterval { reduceMotion ? 0 : 0.16 }
}

struct FolderPanelLayout: Equatable {
    let columns: Int
    let rows: Int
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let isScrollable: Bool
    let frame: CGRect
}

let launchBounceMaxDuration: TimeInterval = 8.0
let launchBounceHeightRatio: CGFloat = 0.50

enum LaunchBounceStep: Equatable, Sendable {
    case keepBouncing
    case stopAfterCurrentCycle
    case stopImmediately
}

/// 안 켜진 앱 실행 튐 반복 판정:
/// - 동작 줄이기이거나 대상 타일이 완전히 사라졌으면(고정 해제 등) 즉시 중단.
/// - 상한(8초) 또는 최소 1회 후 실행 완료면 중단.
/// - 블록 교체로 기존 버튼이 바뀌었더라도 대체 타일이 있으면(hasTargetTile == true) 이어서 튄다.
func nextLaunchBounceStep(completedCycles: Int,
                          elapsed: TimeInterval,
                          isFinishedLaunching: Bool,
                          hasTargetTile: Bool = true,
                          reduceMotion: Bool = false,
                          maxDuration: TimeInterval = launchBounceMaxDuration) -> LaunchBounceStep {
    if reduceMotion || !hasTargetTile { return .stopImmediately }
    if elapsed >= maxDuration { return .stopAfterCurrentCycle }
    if completedCycles >= 1 && isFinishedLaunching { return .stopAfterCurrentCycle }
    return .keepBouncing
}

/// 튀는 중인 타일은 패널 밖 잘림을 막기 위해 확대를 1.0배로 푼다.
func effectiveMagnificationScale(baseScale: CGFloat, isBouncing: Bool) -> CGFloat {
    isBouncing ? 1.0 : baseScale
}

/// Dock 위치별 패널 여유 공간(실행 튐·확대가 패널 밖으로 잘리지 않도록 확보).
/// 상단 배치에서 확대가 켜진 경우 위쪽 확대분(0.48배)도 유지한다.
func barHeadroomInsets(iconSize: CGFloat,
                       position: DockPosition,
                       magnification: Bool,
                       reduceMotion: Bool) -> NSEdgeInsets {
    guard !reduceMotion else { return NSEdgeInsetsZero }
    let inward = (iconSize * launchBounceHeightRatio).rounded(.up)
    let magTop: CGFloat = magnification ? (iconSize * 0.48).rounded(.up) : 0
    let side: CGFloat = magnification ? (iconSize * 0.25).rounded(.up) : 0
    return switch position {
    case .bottom: NSEdgeInsets(top: inward, left: side, bottom: 0, right: side)
    case .top: NSEdgeInsets(top: magTop, left: side, bottom: inward, right: side)
    case .left: NSEdgeInsets(top: side, left: 0, bottom: side, right: inward)
    case .right: NSEdgeInsets(top: side, left: inward, bottom: side, right: 0)
    }
}

func inwardBounceVector(for position: DockPosition, amplitude: CGFloat, isFlipped: Bool = false) -> CGVector {
    switch position {
    case .bottom: CGVector(dx: 0, dy: isFlipped ? -amplitude : amplitude)
    case .top: CGVector(dx: 0, dy: isFlipped ? amplitude : -amplitude)
    case .left: CGVector(dx: amplitude, dy: 0)
    case .right: CGVector(dx: -amplitude, dy: 0)
    }
}

func edgeOffsetRect(_ frame: CGRect, toward position: DockPosition, distance: CGFloat) -> CGRect {
    switch position {
    case .bottom: frame.offsetBy(dx: 0, dy: -distance)
    case .top: frame.offsetBy(dx: 0, dy: distance)
    case .left: frame.offsetBy(dx: -distance, dy: 0)
    case .right: frame.offsetBy(dx: distance, dy: 0)
    }
}

// MARK: 앱 서랍 (전체 화면 격자 · 검색 · 정리 · drawer.json)

struct DrawerAppInfo: Equatable, Sendable {
    let bundleID: String
    let name: String
    let searchTerms: [String]
    let url: URL

    init(bundleID: String, name: String, searchTerms: [String]? = nil, url: URL) {
        self.bundleID = bundleID
        self.name = name
        if let searchTerms {
            self.searchTerms = searchTerms
        } else {
            let stem = url.deletingPathExtension().lastPathComponent
            self.searchTerms = stem.caseInsensitiveCompare(name) == .orderedSame ? [name] : [name, stem]
        }
        self.url = url
    }
}

func defaultDrawerSearchRoots(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
    [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        homeDirectory.appendingPathComponent("Applications"),
    ]
}

/// 지정한 루트 폴더와 그 바로 아래(1단계) 하위 폴더에서 .app 을 수집한다. 같은 번들 ID 는 첫 항목만 남긴다.
func discoverDrawerApps(roots: [URL],
                        inspectBundle: (URL) -> (bundleID: String, name: String, rawName: String)?) -> [DrawerAppInfo] {
    let fm = FileManager.default
    var seen = Set<String>()
    var found: [DrawerAppInfo] = []

    func collectApp(at url: URL) {
        guard let info = inspectBundle(url), !info.bundleID.isEmpty, seen.insert(info.bundleID).inserted else { return }
        var terms = [info.name]
        if info.rawName.caseInsensitiveCompare(info.name) != .orderedSame {
            terms.append(info.rawName)
        }
        found.append(DrawerAppInfo(bundleID: info.bundleID, name: info.name, searchTerms: terms, url: url))
    }

    for root in roots {
        guard let entries = try? fm.contentsOfDirectory(at: root,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { continue }
        let sortedEntries = entries.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var subdirs: [URL] = []
        for entry in sortedEntries {
            if entry.pathExtension.lowercased() == "app" {
                collectApp(at: entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                subdirs.append(entry)
            }
        }
        for sub in subdirs {
            guard let children = try? fm.contentsOfDirectory(at: sub,
                                                             includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles]) else { continue }
            let sortedChildren = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for child in sortedChildren where child.pathExtension.lowercased() == "app" {
                collectApp(at: child)
            }
        }
    }

    return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

func discoverDrawerApps(roots: [URL] = defaultDrawerSearchRoots()) -> [DrawerAppInfo] {
    discoverDrawerApps(roots: roots) { url in
        guard let bundle = Bundle(url: url),
              let bid = bundle.bundleIdentifier, !bid.isEmpty else { return nil }
        let rawStem = url.deletingPathExtension().lastPathComponent
        var display = FileManager.default.displayName(atPath: url.path)
        if display.lowercased().hasSuffix(".app") {
            display = String(display.dropLast(4))
        }
        if display.isEmpty { display = rawStem }
        return (bid, display, rawStem)
    }
}

struct DrawerConfig: Codable, Equatable, Sendable {
    var items: [PinnedItem] = []

    /// 파일이 없으면 nil 을 돌려주고, 깨진 파일은 덮어쓰지 않고 오류를 던진다.
    static func load(from url: URL) throws -> DrawerConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(DrawerConfig.self, from: data)
    }

    /// 기존 파일이 있을 때 먼저 해석해 깨진 파일이면 덮어쓰지 않고 중단한다. 최상위 모르는 키는 보존한다.
    static func save(items: [PinnedItem], to url: URL) throws {
        var raw: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let existingData = try Data(contentsOf: url)
            _ = try JSONDecoder().decode(DrawerConfig.self, from: existingData)
            guard let existingObj = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
                throw Failure("서랍 설정 최상위가 JSON 객체가 아닙니다.")
            }
            raw = existingObj
        }
        let encodedItems = try JSONEncoder().encode(items)
        raw["items"] = try JSONSerialization.jsonObject(with: encodedItems)
        let out = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, options: .atomic)
    }
}

/// 저장된 서랍 순서와 현재 설치된 앱 목록을 맞춘다.
/// 빠진 앱은 걸러내고(폴더에 1개 남으면 폴더 해제, 0개면 제거), 새로 설치된 앱은 끝에 붙인다.
func reconciledDrawerItems(saved: [PinnedItem], discoveredIDs: [String]) -> [PinnedItem] {
    let available = Set(discoveredIDs)
    var placed = Set<String>()
    var result: [PinnedItem] = []

    for item in saved {
        switch item {
        case .app(let id):
            if available.contains(id), placed.insert(id).inserted {
                result.append(.app(id))
            }
        case .folder(var folder):
            folder.apps = folder.apps.filter { available.contains($0) && placed.insert($0).inserted }
            if let resolved = dissolvedFolderItem(folder) {
                result.append(resolved)
            }
        }
    }

    for id in discoveredIDs where placed.insert(id).inserted {
        result.append(.app(id))
    }
    return result
}

struct DrawerGridMetrics: Equatable, Sendable {
    static let maxColumns = 7
    static let maxRows = 5

    let columns: Int
    let rows: Int
    let cellSize: CGSize
    let gridOrigin: CGPoint
    let gridSize: CGSize

    var pageCapacity: Int { columns * rows }
}

/// 기본 7열 × 5행이며, 화면이 작으면 들어갈 수 있도록 열·행 수를 줄인다.
func drawerGridMetrics(screenSize: CGSize,
                       topInset: CGFloat = 108,
                       bottomInset: CGFloat = 112,
                       sideInset: CGFloat = 72) -> DrawerGridMetrics {
    let minCellW: CGFloat = 132
    let minCellH: CGFloat = 118
    let usableW = max(minCellW * 3, screenSize.width - sideInset * 2)
    let usableH = max(minCellH * 2, screenSize.height - topInset - bottomInset)

    let columns = min(DrawerGridMetrics.maxColumns, max(3, Int((usableW / minCellW).rounded(.down))))
    let rows = min(DrawerGridMetrics.maxRows, max(2, Int((usableH / minCellH).rounded(.down))))

    let maxGridW = min(usableW, CGFloat(columns) * 168)
    let maxGridH = min(usableH, CGFloat(rows) * 146)
    let cellW = (maxGridW / CGFloat(columns)).rounded(.down)
    let cellH = (maxGridH / CGFloat(rows)).rounded(.down)
    let gridW = cellW * CGFloat(columns)
    let gridH = cellH * CGFloat(rows)
    let originX = ((screenSize.width - gridW) / 2).rounded()
    let originY = (topInset + (usableH - gridH) / 2).rounded()

    return DrawerGridMetrics(
        columns: columns,
        rows: rows,
        cellSize: CGSize(width: cellW, height: cellH),
        gridOrigin: CGPoint(x: originX, y: originY),
        gridSize: CGSize(width: gridW, height: gridH)
    )
}

/// flipped 좌표계(원점 왼쪽 위) 기준 한 쪽 안 슬롯의 셀 사각형.
func drawerCellFrame(slotIndex: Int, metrics: DrawerGridMetrics) -> CGRect {
    let col = slotIndex % metrics.columns
    let row = slotIndex / metrics.columns
    return CGRect(
        x: metrics.gridOrigin.x + CGFloat(col) * metrics.cellSize.width,
        y: metrics.gridOrigin.y + CGFloat(row) * metrics.cellSize.height,
        width: metrics.cellSize.width,
        height: metrics.cellSize.height
    )
}

/// 항목을 한 쪽 용량(열 × 행) 단위로 나눈다. 비어 있어도 빈 첫 쪽 1개는 유지한다.
func paginateDrawerItems<T>(_ items: [T], pageCapacity: Int) -> [[T]] {
    let cap = max(1, pageCapacity)
    guard !items.isEmpty else { return [[]] }
    var pages: [[T]] = []
    var index = 0
    while index < items.count {
        let end = min(items.count, index + cap)
        pages.append(Array(items[index..<end]))
        index = end
    }
    return pages
}

/// 검색어 부분 일치(대소문자·발음 구별 기호 무시). 서랍 배치 순서를 유지하며 폴더 안 앱도 함께 검색한다.
func filterDrawerApps(items: [PinnedItem], catalog: [String: DrawerAppInfo], query: String) -> [DrawerAppInfo] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    var orderedIDs: [String] = []
    for item in items {
        switch item {
        case .app(let id): orderedIDs.append(id)
        case .folder(let folder): orderedIDs.append(contentsOf: folder.apps)
        }
    }
    return orderedIDs.compactMap { catalog[$0] }.filter { info in
        info.searchTerms.contains {
            $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

enum DrawerDropAction: Equatable, Sendable {
    case reorder(toGlobalIndex: Int)
    case intoFolder(targetGlobalIndex: Int)
}

/// 서랍 끌기 중 미리보기 순서(원본 인덱스 배열)를 계산한다.
func drawerPreviewOrder(totalCount: Int, from sourceIndex: Int, to destIndex: Int) -> [Int] {
    guard totalCount > 0, (0..<totalCount).contains(sourceIndex) else { return Array(0..<max(0, totalCount)) }
    var order = Array(0..<totalCount)
    let moved = order.remove(at: sourceIndex)
    order.insert(moved, at: min(max(0, destIndex), totalCount - 1))
    return order
}

/// 서랍 한 쪽(flipped 좌표)에서 포인터 위치로 아이콘 위(중심 50% 폴더 만들기·넣기)와 사이(순서 이동)를 판정한다.
/// `visualOrder` 가 주어지면 현재 화면에 비켜나 보이는 자리의 실제 원본 인덱스로 폴더 대상을 고른다.
func classifyDrawerDrop(flippedPoint: CGPoint,
                        pageIndex: Int,
                        pageItemCount: Int,
                        totalItemCount: Int,
                        metrics: DrawerGridMetrics,
                        draggedGlobalIndex: Int,
                        visualOrder: [Int]? = nil,
                        iconLength: CGFloat = 64,
                        canAcceptFolderDrop: (Int) -> Bool) -> DrawerDropAction {
    let pageStart = pageIndex * metrics.pageCapacity
    for slot in 0..<pageItemCount {
        let visualGlobal = pageStart + slot
        let targetIdx = (visualOrder != nil && visualOrder!.indices.contains(visualGlobal))
            ? visualOrder![visualGlobal]
            : visualGlobal
        let cell = drawerCellFrame(slotIndex: slot, metrics: metrics)
        let iconCenter = CGPoint(x: cell.midX, y: cell.minY + iconLength / 2 + 12)
        if targetIdx != draggedGlobalIndex,
           canAcceptFolderDrop(targetIdx),
           isInsideIconCenterHalf(coord: flippedPoint.x, mid: iconCenter.x, length: iconLength),
           isInsideIconCenterHalf(coord: flippedPoint.y, mid: iconCenter.y, length: iconLength) {
            return .intoFolder(targetGlobalIndex: targetIdx)
        }
    }

    for slot in 0..<pageItemCount {
        let cell = drawerCellFrame(slotIndex: slot, metrics: metrics)
        if flippedPoint.y < cell.minY {
            return .reorder(toGlobalIndex: min(totalItemCount - 1, pageStart + slot))
        }
        if flippedPoint.y <= cell.maxY && flippedPoint.x < cell.midX {
            return .reorder(toGlobalIndex: min(totalItemCount - 1, pageStart + slot))
        }
    }
    let endOfPage = min(max(0, totalItemCount - 1), pageStart + max(0, pageItemCount - 1))
    return .reorder(toGlobalIndex: endOfPage)
}

func applyDrawerReorder(items: [PinnedItem], from sourceIndex: Int, to destinationIndex: Int) -> [PinnedItem] {
    guard items.indices.contains(sourceIndex), !items.isEmpty else { return items }
    let clampedDest = min(max(0, destinationIndex), items.count - 1)
    guard sourceIndex != clampedDest else { return items }
    var next = items
    let moved = next.remove(at: sourceIndex)
    next.insert(moved, at: clampedDest)
    return next
}

/// 서랍에서 앱을 다른 앱이나 폴더 위에 놓아 폴더를 만들거나 추가한다(폴더를 다른 항목 위에 놓는 중첩은 거부).
func applyDrawerFolderDrop(items: [PinnedItem], draggedIndex: Int, onto targetIndex: Int) -> [PinnedItem] {
    guard items.indices.contains(draggedIndex),
          items.indices.contains(targetIndex),
          draggedIndex != targetIndex,
          case .app(let draggedID) = items[draggedIndex] else { return items }

    var next = items
    switch next[targetIndex] {
    case .app(let targetID):
        guard targetID != draggedID else { return items }
        next[targetIndex] = .folder(AppFolder(name: AppFolder.defaultName, apps: [targetID, draggedID]))
        next.remove(at: draggedIndex)
        return next
    case .folder(var folder):
        if !folder.apps.contains(draggedID) {
            folder.apps.append(draggedID)
        }
        next[targetIndex] = .folder(folder)
        next.remove(at: draggedIndex)
        return next
    }
}

/// 서랍 폴더에서 앱을 바깥(폴더 바로 뒤)으로 빼고, 1개만 남으면 폴더를 해제한다.
func extractAppFromDrawerFolder(appID: String, folderIndex: Int, in items: [PinnedItem]) -> [PinnedItem] {
    guard items.indices.contains(folderIndex),
          case .folder(var folder) = items[folderIndex],
          folder.apps.contains(appID) else { return items }
    var next = items
    folder.apps.removeAll { $0 == appID }
    if let kept = dissolvedFolderItem(folder) {
        next[folderIndex] = kept
        next.insert(.app(appID), at: folderIndex + 1)
    } else {
        next[folderIndex] = .app(appID)
    }
    return next
}

/// 끌기 중 화면 좌·우 끝 문턱에 닿았을 때 넘어갈 쪽 번호(넘어갈 수 없으면 nil).
func drawerEdgePageTurn(x: CGFloat, screenWidth: CGFloat, currentPage: Int, pageCount: Int, edgeMargin: CGFloat = 56) -> Int? {
    if x < edgeMargin && currentPage > 0 { return currentPage - 1 }
    if x > screenWidth - edgeMargin && currentPage + 1 < pageCount { return currentPage + 1 }
    return nil
}

/// 첫·끝 쪽 바깥으로 당길 때 고무줄 감쇠를 적용한다.
func drawerRubberBandOffset(_ offset: CGFloat, currentPage: Int, pageCount: Int, damping: CGFloat = 0.28) -> CGFloat {
    let lastPage = max(0, pageCount - 1)
    let clamped = min(max(0, currentPage), lastPage)
    if (clamped == 0 && offset > 0) || (clamped == lastPage && offset < 0) {
        return offset * damping
    }
    return offset
}

/// 서랍 페이지 띠의 X 원점(현재 쪽 기준 + 끌기/스크롤 오프셋, 끝쪽 감쇠 포함).
func drawerPageStripOriginX(currentPage: Int, pageCount: Int, pageWidth: CGFloat, dragOffset: CGFloat, damping: CGFloat = 0.28) -> CGFloat {
    let clamped = min(max(0, currentPage), max(0, pageCount - 1))
    return -CGFloat(clamped) * pageWidth + drawerRubberBandOffset(dragOffset, currentPage: clamped, pageCount: pageCount, damping: damping)
}

/// 마우스 끌기 종료 시 거리·속도로 다음/이전/제자리 쪽을 결정한다(한 번에 최대 1쪽, 반대 방향 빠른 되튕김은 제자리).
func drawerPageTurnTarget(currentPage: Int,
                          pageCount: Int,
                          translationX: CGFloat,
                          velocityX: CGFloat,
                          pageWidth: CGFloat) -> Int {
    let lastPage = max(0, pageCount - 1)
    let clamped = min(max(0, currentPage), lastPage)
    guard pageCount > 1 else { return 0 }
    let distThreshold = min(140, max(60, pageWidth * 0.18))
    let velThreshold: CGFloat = 320
    if translationX <= -distThreshold {
        return velocityX >= velThreshold ? clamped : min(lastPage, clamped + 1)
    }
    if translationX >= distThreshold {
        return velocityX <= -velThreshold ? clamped : max(0, clamped - 1)
    }
    if velocityX <= -velThreshold && translationX < -12 {
        return min(lastPage, clamped + 1)
    }
    if velocityX >= velThreshold && translationX > 12 {
        return max(0, clamped - 1)
    }
    return clamped
}

enum DrawerScrollAxis: Equatable, Sendable {
    case horizontal
    case vertical
}

/// 가로·세로 스크롤 중 주된 축의 변화량을 고른다.
func drawerDominantScrollDelta(deltaX: CGFloat, deltaY: CGFloat) -> CGFloat {
    abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
}

/// 제스처 초반에 주된 축을 한 번 정하고 끝날 때까지 유지한다.
func lockedDrawerScrollAxis(current: DrawerScrollAxis?, deltaX: CGFloat, deltaY: CGFloat) -> DrawerScrollAxis? {
    if let current { return current }
    guard deltaX != 0 || deltaY != 0 else { return nil }
    return abs(deltaX) >= abs(deltaY) ? .horizontal : .vertical
}

/// 잠긴 축 기준의 스크롤 변화량.
func drawerScrollDelta(for axis: DrawerScrollAxis?, deltaX: CGFloat, deltaY: CGFloat) -> CGFloat {
    switch axis {
    case .horizontal: deltaX
    case .vertical: deltaY
    case nil: drawerDominantScrollDelta(deltaX: deltaX, deltaY: deltaY)
    }
}

/// 트랙패드 두 손가락 스크롤 제스처 종료 시 쪽 판정(관성 이벤트 무시, 잠긴 축 유지, 1회 최대 1쪽).
func drawerScrollTurnTarget(currentPage: Int,
                            pageCount: Int,
                            totalDeltaX: CGFloat,
                            totalDeltaY: CGFloat,
                            pageWidth: CGFloat,
                            isMomentum: Bool,
                            lockedAxis: DrawerScrollAxis? = nil) -> Int {
    let lastPage = max(0, pageCount - 1)
    let clamped = min(max(0, currentPage), lastPage)
    guard !isMomentum, pageCount > 1 else { return clamped }
    let primary = drawerScrollDelta(for: lockedAxis, deltaX: totalDeltaX, deltaY: totalDeltaY)
    let threshold = min(90, max(36, pageWidth * 0.08))
    if primary < -threshold { return min(lastPage, clamped + 1) }
    if primary > threshold { return max(0, clamped - 1) }
    return clamped
}

/// 마우스 휠(비연속 스크롤) 1회 입력의 쪽 이동량(-1, 0, +1). 비정밀 휠은 0이 아니면 1칸으로 본다.
func drawerDiscreteWheelStep(deltaX: CGFloat,
                             deltaY: CGFloat,
                             hasPreciseDeltas: Bool,
                             isMomentum: Bool,
                             elapsedSinceLastTurn: TimeInterval,
                             cooldown: TimeInterval = 0.25) -> Int {
    guard !isMomentum, elapsedSinceLastTurn >= cooldown else { return 0 }
    let primary = drawerDominantScrollDelta(deltaX: deltaX, deltaY: deltaY)
    if hasPreciseDeltas {
        if primary <= -12 { return 1 }
        if primary >= 12 { return -1 }
        return 0
    }
    if primary < 0 { return 1 }
    if primary > 0 { return -1 }
    return 0
}

/// 펼친 폴더 판의 5열 격자 크기, 화면 높이 60% 초과 시 스크롤 여부, 화면 안쪽 원점을 계산한다.
func folderPanelLayout(itemCount: Int, screen: CGRect, visible: CGRect,
                       anchorRect: CGRect, barFrame: CGRect, position: DockPosition,
                       cellSize: CGSize = CGSize(width: 76, height: 78),
                       spacing: CGSize = CGSize(width: 10, height: 12),
                       headerHeight: CGFloat = 46,
                       padding: CGSize = CGSize(width: 18, height: 16)) -> FolderPanelLayout {
    let count = max(itemCount, 1)
    let columns = min(folderGridColumns, count)
    let rows = (count + folderGridColumns - 1) / folderGridColumns
    let gridWidth = CGFloat(columns) * cellSize.width + CGFloat(max(0, columns - 1)) * spacing.width
    let contentHeight = CGFloat(rows) * cellSize.height + CGFloat(max(0, rows - 1)) * spacing.height

    let maxTotalHeight = (screen.height * 0.6).rounded(.down)
    let chromeHeight = headerHeight + padding.height * 2
    let idealTotalHeight = chromeHeight + contentHeight
    let isScrollable = idealTotalHeight > maxTotalHeight
    let totalHeight = isScrollable ? maxTotalHeight : idealTotalHeight
    let viewportHeight = max(cellSize.height, totalHeight - chromeHeight)
    let scrollerExtra: CGFloat = isScrollable ? 10 : 0
    let totalWidth = max(180, gridWidth + padding.width * 2 + scrollerExtra)

    let gap: CGFloat = 10
    let edgeMargin: CGFloat = 8
    var x: CGFloat
    var y: CGFloat
    switch position {
    case .bottom:
        x = anchorRect.midX - totalWidth / 2
        y = barFrame.maxY + gap
    case .top:
        x = anchorRect.midX - totalWidth / 2
        y = barFrame.minY - totalHeight - gap
    case .left:
        x = barFrame.maxX + gap
        y = anchorRect.midY - totalHeight / 2
    case .right:
        x = barFrame.minX - totalWidth - gap
        y = anchorRect.midY - totalHeight / 2
    }
    x = min(max(x, visible.minX + edgeMargin), max(visible.minX + edgeMargin, visible.maxX - totalWidth - edgeMargin))
    y = min(max(y, visible.minY + edgeMargin), max(visible.minY + edgeMargin, visible.maxY - totalHeight - edgeMargin))

    return FolderPanelLayout(
        columns: columns,
        rows: rows,
        contentHeight: contentHeight,
        viewportHeight: viewportHeight,
        isScrollable: isScrollable,
        frame: CGRect(x: x.rounded(), y: y.rounded(), width: totalWidth.rounded(), height: totalHeight.rounded())
    )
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

/// 표시용 크기로 놓았을 때 화면을 넘는 길이(overflow)를 아이콘 수로 나눠 줄인다. 하한 24pt.
// ponytail: 24pt 까지만 줄인다. 그래도 넘칠 만큼 앱이 많으면 양끝이 잘린다 — 필요해지면 스크롤.
func iconSize(base: CGFloat = Appearance.defaultIconSize, count: Int, overflow: CGFloat) -> CGFloat {
    let clampedBase = min(Appearance.maxIconSize, max(Appearance.minDisplayIconSize, base))
    guard count > 0, overflow > 0 else { return clampedBase }
    return max(Appearance.minDisplayIconSize, clampedBase - (overflow / CGFloat(count)).rounded(.up))
}

/// 네 방향 모두에서 화면 허용 길이(양 끝 8pt 여백 제외)에 들어갈 때까지 줄인 표시용 아이콘 크기를 돌려준다.
func fittedIconSize(base: CGFloat, count: Int, measuredLength: CGFloat,
                    screen: CGRect, visible: CGRect, position: DockPosition,
                    replaceSystemDock: Bool) -> CGFloat {
    let maxLen = maxBarLength(screen: screen, visible: visible, position: position, replaceSystemDock: replaceSystemDock)
    return iconSize(base: Appearance.clampIconSize(base), count: count, overflow: measuredLength - maxLen)
}

enum TrashState: Equatable, Sendable {
    case empty
    case nonEmpty
    case unreadable
}

/// 휴지통 디렉터리 상태를 빈 상태·찬 상태·읽기 불가(권한 부족 등)로 구분한다.
func trashState(at url: URL) -> TrashState {
    do {
        let items = try FileManager.default.contentsOfDirectory(atPath: url.path)
        return items.contains { $0 != ".DS_Store" && $0 != ".localized" } ? .nonEmpty : .empty
    } catch {
        return .unreadable
    }
}

/// 휴지통 디렉터리에 실제 항목(.DS_Store·.localized 제외)이 있는지 확인한다.
func trashIsNonEmpty(at url: URL) -> Bool {
    trashState(at: url) == .nonEmpty
}

/// 지정한 디렉터리(예: 휴지통)의 내용을 모두 비운다. 한 항목이 실패해도 나머지를 계속 시도하고 실패 목록을 돌려준다.
@discardableResult
func emptyDirectoryContents(at url: URL) -> [Error] {
    let fm = FileManager.default
    let items: [URL]
    do {
        items = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    } catch {
        return [error]
    }
    var errors: [Error] = []
    for item in items {
        do {
            try fm.removeItem(at: item)
        } catch {
            errors.append(error)
        }
    }
    return errors
}

/// 아이콘 호버 이름 풍선의 화면 원점을 네 방향 배치에 맞춰 계산한다.
func nameBalloonOrigin(anchorRect: CGRect, balloonSize: CGSize, position: DockPosition, screen: CGRect, gap: CGFloat = 10) -> CGPoint {
    let margin: CGFloat = 8
    func clampX(_ x: CGFloat) -> CGFloat {
        min(max(screen.minX + margin, x), max(screen.minX + margin, screen.maxX - balloonSize.width - margin))
    }
    func clampY(_ y: CGFloat) -> CGFloat {
        min(max(screen.minY + margin, y), max(screen.minY + margin, screen.maxY - balloonSize.height - margin))
    }
    switch position {
    case .bottom:
        return CGPoint(x: clampX(anchorRect.midX - balloonSize.width / 2), y: anchorRect.maxY + gap)
    case .top:
        return CGPoint(x: clampX(anchorRect.midX - balloonSize.width / 2), y: anchorRect.minY - balloonSize.height - gap)
    case .left:
        return CGPoint(x: anchorRect.maxX + gap, y: clampY(anchorRect.midY - balloonSize.height / 2))
    case .right:
        return CGPoint(x: anchorRect.minX - balloonSize.width - gap, y: clampY(anchorRect.midY - balloonSize.height / 2))
    }
}

/// 포인터와의 거리에 따른 Dock 확대 배율(코사인 곡선, 1.0 ~ maxScale).
func magnifiedScale(distance: CGFloat, radius: CGFloat, maxScale: CGFloat = 1.45) -> CGFloat {
    guard radius > 0, maxScale > 1 else { return 1 }
    let d = abs(distance)
    guard d < radius else { return 1 }
    let t = 0.5 * (1 + cos(.pi * d / radius))
    return 1 + (maxScale - 1) * t
}

let autoHideTriggerThickness: CGFloat = 2.0
let autoHideSlideInDuration: TimeInterval = 0.25
let autoHideSlideOutDuration: TimeInterval = 0.30
let autoHideLeaveDelay: TimeInterval = 0.40
let smartHideShowDelay: TimeInterval = 0.20
let smartHidePollInterval: TimeInterval = 0.60

/// 자동 가리기 활성화 시 포인터가 주 화면 안쪽 가장자리 감지 띠(기본 2pt)에 들어왔는지 판정한다(인접 모니터 배제).
func isInAutoHideTriggerZone(point: CGPoint, screen: CGRect, position: DockPosition, edgeMargin: CGFloat = autoHideTriggerThickness) -> Bool {
    guard point.x >= screen.minX && point.x <= screen.maxX
            && point.y >= screen.minY && point.y <= screen.maxY else {
        return false
    }
    switch position {
    case .bottom: return point.y <= screen.minY + edgeMargin
    case .top: return point.y >= screen.maxY - edgeMargin
    case .left: return point.x <= screen.minX + edgeMargin
    case .right: return point.x >= screen.maxX - edgeMargin
    }
}

/// 숨은 동안 화면 가장자리에만 남기는 2pt 감지 띠 영역을 계산한다.
func autoHideEdgeStripFrame(screen: CGRect, position: DockPosition, thickness: CGFloat = autoHideTriggerThickness) -> CGRect {
    let t = max(1, thickness)
    switch position {
    case .bottom:
        return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: t)
    case .top:
        return CGRect(x: screen.minX, y: screen.maxY - t, width: screen.width, height: t)
    case .left:
        return CGRect(x: screen.minX, y: screen.minY, width: t, height: screen.height)
    case .right:
        return CGRect(x: screen.maxX - t, y: screen.minY, width: t, height: screen.height)
    }
}

struct AutoHideContext: Equatable, Sendable {
    var hideMode: DockHideMode
    var autoHideEnabled: Bool {
        get { hideMode == .always }
        set { hideMode = newValue ? .always : .never }
    }
    var hasOverlappingWindow: Bool = false
    var isCurrentlyHidden: Bool
    var pointer: CGPoint
    var screen: CGRect
    var position: DockPosition
    var visibleBarFrame: CGRect
    var popupFrames: [CGRect] = []
    var hasOpenPopup: Bool = false
    var isDragging: Bool = false

    init(autoHideEnabled: Bool,
         isCurrentlyHidden: Bool,
         pointer: CGPoint,
         screen: CGRect,
         position: DockPosition,
         visibleBarFrame: CGRect,
         popupFrames: [CGRect] = [],
         hasOpenPopup: Bool = false,
         isDragging: Bool = false) {
        self.hideMode = autoHideEnabled ? .always : .never
        self.hasOverlappingWindow = false
        self.isCurrentlyHidden = isCurrentlyHidden
        self.pointer = pointer
        self.screen = screen
        self.position = position
        self.visibleBarFrame = visibleBarFrame
        self.popupFrames = popupFrames
        self.hasOpenPopup = hasOpenPopup
        self.isDragging = isDragging
    }

    init(hideMode: DockHideMode,
         hasOverlappingWindow: Bool = false,
         isCurrentlyHidden: Bool,
         pointer: CGPoint,
         screen: CGRect,
         position: DockPosition,
         visibleBarFrame: CGRect,
         popupFrames: [CGRect] = [],
         hasOpenPopup: Bool = false,
         isDragging: Bool = false) {
        self.hideMode = hideMode
        self.hasOverlappingWindow = hasOverlappingWindow
        self.isCurrentlyHidden = isCurrentlyHidden
        self.pointer = pointer
        self.screen = screen
        self.position = position
        self.visibleBarFrame = visibleBarFrame
        self.popupFrames = popupFrames
        self.hasOpenPopup = hasOpenPopup
        self.isDragging = isDragging
    }
}

enum AutoHideDecision: Equatable, Sendable {
    case showImmediately
    case scheduleShow(delay: TimeInterval)
    case keepShown
    case stayHidden
    case scheduleHide(delay: TimeInterval)
}

/// 포인터 위치·창 겹침·열린 팝업·끌기 상태를 바탕으로 가리기(항상 보임/스마트/항상 가림) 동작을 순수하게 판정한다.
func evaluateAutoHideDecision(_ ctx: AutoHideContext,
                              leaveDelay: TimeInterval = autoHideLeaveDelay,
                              showDelay: TimeInterval = smartHideShowDelay) -> AutoHideDecision {
    guard ctx.hideMode != .never else {
        return ctx.isCurrentlyHidden ? .showImmediately : .keepShown
    }
    let holdOpen = ctx.isDragging || ctx.hasOpenPopup
    let inTrigger = isInAutoHideTriggerZone(
        point: ctx.pointer,
        screen: ctx.screen,
        position: ctx.position,
        edgeMargin: autoHideTriggerThickness
    )
    if ctx.hideMode == .smart && !ctx.hasOverlappingWindow {
        if !ctx.isCurrentlyHidden { return .keepShown }
        return (inTrigger || holdOpen) ? .showImmediately : .scheduleShow(delay: showDelay)
    }
    if ctx.isCurrentlyHidden {
        return (inTrigger || holdOpen) ? .showImmediately : .stayHidden
    }
    let inBar = isInAutoHideKeepOpenZone(
        point: ctx.pointer,
        visibleBarFrame: ctx.visibleBarFrame,
        screen: ctx.screen,
        position: ctx.position,
        margin: 12
    )
    let inPopup = ctx.popupFrames.contains { frame in
        guard frame.width > 0, frame.height > 0 else { return false }
        let expanded = frame.insetBy(dx: -6, dy: -6)
        return ctx.pointer.x >= expanded.minX && ctx.pointer.x <= expanded.maxX
            && ctx.pointer.y >= expanded.minY && ctx.pointer.y <= expanded.maxY
    }
    if holdOpen || inTrigger || inBar || inPopup {
        return .keepShown
    }
    return .scheduleHide(delay: leaveDelay)
}

/// 주기 숨김 점검 타이머를 돌려야 하는지 판정한다.
/// - 항상 보임(`.never`)과 막대가 이미 숨은 항상 가림(`.always && isCurrentlyHidden`)에서는 타이머를 돌리지 않는다.
/// - 항상 가림에서 막대가 나와 있는 동안(`!isCurrentlyHidden`)에는 포인터 이탈 되숨김 확인을 위해 돌린다.
func shouldRunAutoHidePollTimer(hideMode: DockHideMode, isCurrentlyHidden: Bool) -> Bool {
    switch hideMode {
    case .never: false
    case .smart: true
    case .always: !isCurrentlyHidden
    }
}

/// 자동 숨김(스마트·항상 가림) 지연 타이머와 주기 확인 타이머를 한곳에서 관리한다.
@MainActor
final class AutoHideTimerCoordinator {
    let pollInterval: TimeInterval
    let leaveDelay: TimeInterval
    let showDelay: TimeInterval

    private(set) var hideTimer: Timer?
    private(set) var showTimer: Timer?
    private(set) var pollTimer: Timer?

    var hasActivePollTimer: Bool { pollTimer != nil }

    init(pollInterval: TimeInterval = smartHidePollInterval,
         leaveDelay: TimeInterval = autoHideLeaveDelay,
         showDelay: TimeInterval = smartHideShowDelay) {
        self.pollInterval = pollInterval
        self.leaveDelay = leaveDelay
        self.showDelay = showDelay
    }

    func invalidateAll() {
        hideTimer?.invalidate()
        hideTimer = nil
        showTimer?.invalidate()
        showTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func cancelTransitionTimers() {
        hideTimer?.invalidate()
        hideTimer = nil
        showTimer?.invalidate()
        showTimer = nil
    }

    func syncPollTimer(hideMode: DockHideMode,
                       isCurrentlyHidden: Bool,
                       onTick: @escaping @MainActor () -> Void) {
        guard shouldRunAutoHidePollTimer(hideMode: hideMode, isCurrentlyHidden: isCurrentlyHidden) else {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }
        if pollTimer == nil {
            let timer = Timer(timeInterval: pollInterval, repeats: true) { _ in
                Task { @MainActor in onTick() }
            }
            timer.tolerance = min(0.15, pollInterval * 0.25)
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        }
    }

    func evaluate(contextProvider: @escaping @MainActor () -> AutoHideContext?,
                  setHidden: @escaping @MainActor (Bool) -> Void) {
        guard let ctx = contextProvider() else { return }
        let decision = evaluateAutoHideDecision(ctx, leaveDelay: leaveDelay, showDelay: showDelay)
        switch decision {
        case .showImmediately:
            cancelTransitionTimers()
            if ctx.isCurrentlyHidden { setHidden(false) }
        case .scheduleShow(let delay):
            hideTimer?.invalidate()
            hideTimer = nil
            if showTimer == nil {
                let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.showTimer = nil
                        guard let latest = contextProvider() else { return }
                        let next = evaluateAutoHideDecision(latest, leaveDelay: self.leaveDelay, showDelay: self.showDelay)
                        if case .scheduleShow = next {
                            setHidden(false)
                        } else if case .showImmediately = next {
                            setHidden(false)
                        }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                showTimer = timer
            }
        case .keepShown, .stayHidden:
            cancelTransitionTimers()
        case .scheduleHide(let delay):
            showTimer?.invalidate()
            showTimer = nil
            if hideTimer == nil {
                let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.hideTimer = nil
                        guard let latest = contextProvider() else { return }
                        if case .scheduleHide = evaluateAutoHideDecision(latest, leaveDelay: self.leaveDelay, showDelay: self.showDelay) {
                            setHidden(true)
                        }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                hideTimer = timer
            }
        }
    }
}

/// 자동 가리기에서 막대가 나와 있을 때(등장 애니메이션 중 포함) 열린 상태를 유지할 영역을 계산한다.
/// 가장자리 감지 영역과 막대(상단 메뉴 막대·시스템 Dock 예약 여백 포함) 사이 빈 구간을 없앤다.
func autoHideKeepOpenRect(visibleBarFrame: CGRect, screen: CGRect, position: DockPosition, margin: CGFloat = 16) -> CGRect {
    guard visibleBarFrame.width > 0, visibleBarFrame.height > 0 else { return .null }
    let expanded = visibleBarFrame.insetBy(dx: -margin, dy: -margin)
    switch position {
    case .bottom:
        let minY = min(expanded.minY, screen.minY)
        return CGRect(x: expanded.minX, y: minY, width: expanded.width, height: expanded.maxY - minY)
    case .top:
        let maxY = max(expanded.maxY, screen.maxY)
        return CGRect(x: expanded.minX, y: expanded.minY, width: expanded.width, height: maxY - expanded.minY)
    case .left:
        let minX = min(expanded.minX, screen.minX)
        return CGRect(x: minX, y: expanded.minY, width: expanded.maxX - minX, height: expanded.height)
    case .right:
        let maxX = max(expanded.maxX, screen.maxX)
        return CGRect(x: expanded.minX, y: expanded.minY, width: maxX - expanded.minX, height: expanded.height)
    }
}

/// 포인터가 주 화면 안에서 자동 가리기 열린 유지 영역(가장자리~막대)에 있는지 판정한다(인접 모니터 배제).
func isInAutoHideKeepOpenZone(point: CGPoint, visibleBarFrame: CGRect, screen: CGRect, position: DockPosition, margin: CGFloat = 16) -> Bool {
    guard point.x >= screen.minX && point.x <= screen.maxX
            && point.y >= screen.minY && point.y <= screen.maxY else {
        return false
    }
    let rect = autoHideKeepOpenRect(visibleBarFrame: visibleBarFrame, screen: screen, position: position, margin: margin)
    guard !rect.isNull else { return false }
    return point.x >= rect.minX && point.x <= rect.maxX
        && point.y >= rect.minY && point.y <= rect.maxY
}

/// 자동 가리기 숨김 상태의 막대 화면 원점을 계산한다.
func hiddenBarOrigin(visibleOrigin: CGPoint, size: CGSize, screen: CGRect, position: DockPosition) -> CGPoint {
    switch position {
    case .bottom: CGPoint(x: visibleOrigin.x, y: screen.minY - size.height - 6)
    case .top: CGPoint(x: visibleOrigin.x, y: screen.maxY + 6)
    case .left: CGPoint(x: screen.minX - size.width - 6, y: visibleOrigin.y)
    case .right: CGPoint(x: screen.maxX + 6, y: visibleOrigin.y)
    }
}

/// 종료된 정규 앱을 최근 사용 앱 목록 맨 앞에 기록한다(고정 앱·Finder 제외, 최대 maxCount).
func updateRecentApps(_ recent: [String], terminatedID: String, pinnedIDs: Set<String>, maxCount: Int = 3) -> [String] {
    guard canPinApp(terminatedID), !pinnedIDs.contains(terminatedID), maxCount > 0 else { return recent }
    var next = recent.filter { $0 != terminatedID }
    next.insert(terminatedID, at: 0)
    if next.count > maxCount { next = Array(next.prefix(maxCount)) }
    return next
}

/// 최근 사용 앱 중 현재 실행 중이거나 고정된 앱·미설치 앱을 제외하고 표시할 목록을 추린다.
func visibleRecentApps(_ recent: [String], running: Set<String>, pinnedIDs: Set<String>, installed: (String) -> Bool, maxCount: Int = 3) -> [String] {
    Array(recent.filter { !running.contains($0) && !pinnedIDs.contains($0) && installed($0) }.prefix(maxCount))
}

/// 유리 판 위 글자·실행 표시가 배경 밝기·투명도·라이트/다크 모드와 무관하게 3:1 이상 대비를 유지하도록 쓰는 고정 색·바탕.
enum BarContrastStyle {
    static var scrimColor: NSColor { NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.72) }
    static var primaryTextColor: NSColor { .white }
    static var runningDotColor: NSColor { .white }
}

/// Dock 판 위 글자 바로 뒤에 최소 어두운 바탕을 깔아 밝은·어두운 배경 모두에서 대비를 보장한다.
@MainActor
func wrapWithContrastBacking(_ content: NSView, cornerRadius: CGFloat = 10, x: CGFloat = 8, y: CGFloat = 4) -> NSBox {
    let box = NSBox()
    box.boxType = .custom
    box.borderWidth = 0
    box.cornerRadius = cornerRadius
    box.fillColor = BarContrastStyle.scrimColor
    box.contentViewMargins = .zero
    box.translatesAutoresizingMaskIntoConstraints = false
    content.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(content)
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: x),
        content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -x),
        content.topAnchor.constraint(equalTo: box.topAnchor, constant: y),
        content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -y),
    ])
    return box
}

/// 실행 중 표시 점(지름 5pt 원). 흰 중심 + 어두운 1pt 테두리로 네 위치·밝은/어두운 배경 모두에서 대비를 확보한다.
@MainActor
func makeRunningMarkView(visible: Bool) -> NSBox {
    let dot = NSBox()
    dot.boxType = .custom
    dot.setAccessibilityElement(false)
    dot.cornerRadius = 2.5
    dot.borderWidth = visible ? 1.0 : 0
    dot.borderColor = visible ? BarContrastStyle.scrimColor : .clear
    dot.fillColor = visible ? BarContrastStyle.runningDotColor : .clear
    dot.contentViewMargins = .zero
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.widthAnchor.constraint(equalToConstant: 5).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 5).isActive = true
    return dot
}

// MARK: 실행 중 앱별 CPU·RAM 점유율 (libproc)

enum ResourceStyle: String, Codable, CaseIterable, Equatable, Sendable {
    case gauge
    case number
    case hybrid

    static let defaultStyle: ResourceStyle = .number

    var label: String {
        switch self {
        case .number: "한 줄 숫자"
        case .gauge: "미니 게이지"
        case .hybrid: "게이지 + 호버 숫자"
        }
    }

    static func parse(_ raw: String?) -> ResourceStyle? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        return ResourceStyle(rawValue: trimmed)
    }
}

let resourceStyleDefaultsKey = "resourceStyle"

func resolveResourceStyle(envValue: String?, defaultsValue: String?) -> ResourceStyle {
    ResourceStyle.parse(envValue) ?? ResourceStyle.parse(defaultsValue) ?? .defaultStyle
}

func readPersistedResourceStyle(
    defaults: UserDefaults,
    env: [String: String] = ProcessInfo.processInfo.environment
) -> ResourceStyle {
    resolveResourceStyle(
        envValue: env["SNIKT_RESOURCE_STYLE"],
        defaultsValue: defaults.string(forKey: resourceStyleDefaultsKey)
    )
}

func savePersistedResourceStyle(_ style: ResourceStyle, defaults: UserDefaults) {
    defaults.set(style.rawValue, forKey: resourceStyleDefaultsKey)
}

let sniktDefaultsDomain = "io.github.lokihost.snikt"

// MARK: 옛 이름(0.11 이하)의 설정 이전

let legacyDefaultsDomain = "lab.docklab"
let legacyDefaultsKeyPrefix = "docklab."
let legacySupportFolderName = "DockLab"

/// 새 앱에서 다시 해야 하는 일의 기록이라 옮기지 않는 키(새 이름 기준). 번들 ID 가 바뀌어 macOS 에는 새 앱이므로 로그인 자동 시작 등록과 손쉬운 사용 요청을 한 번 더 해야 한다.
let legacyDefaultsKeysNotCopied: Set<String> = [startAtLoginAttemptedDefaultsKey, accessibilityPromptedDefaultsKey]

/// 새 설정 영역이 비어 있고 옛 영역에 옮길 값이 있을 때만 새 영역에 쓸 값을 돌려준다. 옛 이름이 붙은 키는 새 이름으로 바꾼다.
func legacyDefaultsToCopy(current: [String: Any], legacy: [String: Any]) -> [String: Any]? {
    guard current.isEmpty else { return nil }
    let renamed = Dictionary(uniqueKeysWithValues: legacy.map { key, value in
        (key.hasPrefix(legacyDefaultsKeyPrefix) ? "snikt." + key.dropFirst(legacyDefaultsKeyPrefix.count) : key, value)
    })
    let next = renamed.filter { !legacyDefaultsKeysNotCopied.contains($0.key) }
    return next.isEmpty ? nil : next
}

/// 첫 실행(새 설정 영역이 비어 있음)에 옛 설정 영역과 설정 폴더의 파일을 새 자리로 복사한다. 옛 값·파일은 지우지 않고, 새 자리에 있는 것은 덮어쓰지 않는다.
func migrateLegacySettings(defaults: UserDefaults, domain: String, legacyDomain: String,
                           supportDir: URL, legacySupportDir: URL) throws {
    let current = defaults.persistentDomain(forName: domain) ?? [:]
    guard current.isEmpty else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: supportDir.appending(path: "config.json").path) {
        for name in ["config.json", "drawer.json", "dock-restore.json"] {
            let from = legacySupportDir.appending(path: name), to = supportDir.appending(path: name)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
        }
    }
    if let next = legacyDefaultsToCopy(current: current, legacy: defaults.persistentDomain(forName: legacyDomain) ?? [:]) {
        defaults.setPersistentDomain(next, forName: domain)
    }
}

let accessibilityPromptedDefaultsKey = "accessibilityPrompted"
let accessibilitySystemSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

enum AccessibilityPermissionUI {
    static let settingsRowTitle = "손쉬운 사용"
    static let trustedStatus = "허용됨"
    static let untrustedStatus = "허용 안 됨"
    static let allowButtonTitle = "권한 허용…"
    static let untrustedDescription = "배지, 최소화한 창, 창 목록이 보이지 않습니다."
    static let appMenuHintTitle = "열린 창 목록 (손쉬운 사용 권한 필요)"
}

func readPersistedAccessibilityPrompted(defaults: UserDefaults) -> Bool {
    defaults.bool(forKey: accessibilityPromptedDefaultsKey)
}

func savePersistedAccessibilityPrompted(_ prompted: Bool, defaults: UserDefaults) {
    defaults.set(prompted, forKey: accessibilityPromptedDefaultsKey)
}

/// 아직 권한을 요청한 기록이 없을 때만 요청 함수(`AXIsProcessTrustedWithOptions`)를 한 번 호출하고,
/// 반환값이 미허용(`false`)일 때만 요청 기록을 남긴다. 묻지 않는 조회(`AXIsProcessTrusted`)는 호출하지 않는다.
@discardableResult
func requestAccessibilityPermissionOnceIfNeeded(
    hasPrompted: () -> Bool,
    markPrompted: () -> Void,
    requestPrompt: () -> Bool
) -> Bool {
    guard !hasPrompted() else { return false }
    let trusted = requestPrompt()
    guard !trusted else { return false }
    markPrompted()
    return true
}

@discardableResult
func requestAccessibilityPermissionOnceIfNeeded(
    defaults: UserDefaults,
    requestPrompt: () -> Bool
) -> Bool {
    requestAccessibilityPermissionOnceIfNeeded(
        hasPrompted: { readPersistedAccessibilityPrompted(defaults: defaults) },
        markPrompted: { savePersistedAccessibilityPrompted(true, defaults: defaults) },
        requestPrompt: requestPrompt
    )
}

/// 격리 실행(`SNIKT_SUPPORT_DIR`) 시 손쉬운 사용 허용 여부를 환경변수에서 해석한다.
/// 값이 없거나 비어 있으면 미허용(`false`)이다.
func resolveIsolatedAccessibilityTrusted(env: [String: String]) -> Bool {
    let raw = env["SNIKT_TEST_AX_TRUSTED"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return raw == "1" || raw.lowercased() == "true"
}

struct AppResourceUsage: Equatable, Sendable {
    let cpuPct: Double?
    let ramPct: Double?
}

/// 시험용 주입 JSON(`{"com.apple.Safari":{"cpu":4,"ram":19}}`)을 해석한다.
func parseInjectedAppResources(_ data: Data) -> [String: AppResourceUsage]? {
    guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    var out: [String: AppResourceUsage] = [:]
    for (bundleID, entry) in raw {
        guard !bundleID.isEmpty, let dict = entry as? [String: Any] else { continue }
        let cpu = (dict["cpu"] as? NSNumber)?.doubleValue
        let ram = (dict["ram"] as? NSNumber)?.doubleValue
        out[bundleID] = AppResourceUsage(cpuPct: cpu, ramPct: ram)
    }
    return out
}

struct RunningAppProcessRoot: Equatable, Sendable {
    let appID: String
    let mainPID: Int32
    let bundlePathPrefix: String
}

enum ResourceAlertLevel: Equatable, Sendable {
    case normal
    case warning   // 50% 이상 (주황)
    case critical  // 80% 이상 (빨강)
}

func resourceAlertLevel(for pct: Double?) -> ResourceAlertLevel {
    guard let pct, pct.isFinite, pct >= 0 else { return .normal }
    let rounded = pct.rounded()
    if rounded >= 80.0 { return .critical }
    if rounded >= 50.0 { return .warning }
    return .normal
}

/// 바탕 상자 없이 유리 판 위에 바로 놓는 색. 놓인 창의 외형을 따라 그릴 때마다 다시 고른다
/// (라이트: 짙은 글자, 다크: 밝은 글자). 막대 창은 darkAqua 로 고정돼 늘 밝은 글자다.
enum ResourceVisualStyle {
    private static func adaptive(light: (CGFloat, CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
    }

    static var normalColor: NSColor { adaptive(light: (0.11, 0.12, 0.14, 1), dark: (0.95, 0.96, 0.97, 1)) }
    static var warningColor: NSColor { adaptive(light: (0.66, 0.30, 0.00, 1), dark: (1.00, 0.66, 0.26, 1)) }
    static var criticalColor: NSColor { adaptive(light: (0.75, 0.08, 0.10, 1), dark: (1.00, 0.50, 0.46, 1)) }
    static var trackColor: NSColor { adaptive(light: (0.11, 0.12, 0.14, 0.22), dark: (0.95, 0.96, 0.97, 0.28)) }

    static func color(for pct: Double?) -> NSColor {
        switch resourceAlertLevel(for: pct) {
        case .normal: normalColor
        case .warning: warningColor
        case .critical: criticalColor
        }
    }
}

/// SF Rounded + 고정폭 숫자(monospacedDigit) 글꼴을 만든다.
func resourceRoundedMonospacedFont(ofSize size: CGFloat, weight: NSFont.Weight = .medium) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    let roundedDesc = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
    let monoDesc = roundedDesc.addingAttributes([
        .featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]
    ])
    return NSFont(descriptor: monoDesc, size: size) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
}

/// CPU/RAM 정수 표기(시안 B·풍선): nil 이면 "-", 1% 미만은 "0", 1% 이상은 반올림 정수(최대 100).
func formatResourceNumber(_ pct: Double?) -> String {
    guard let pct, pct.isFinite, pct >= 0 else { return "-" }
    if pct < 1.0 { return "0" }
    return "\(min(100, Int(pct.rounded())))"
}

func formatResourceInlinePair(_ usage: AppResourceUsage?) -> (cpu: String, ram: String, combined: String) {
    let c = formatResourceNumber(usage?.cpuPct)
    let r = formatResourceNumber(usage?.ramPct)
    return (c, r, "\(c) · \(r)")
}

/// 시안 A(gauge)에서는 실행 중 앱 이름 풍선에 `Safari — CPU 4% · 메모리 19%` 형식으로 정확한 % 를 함께 보여 준다.
func formatTileBalloonTitle(baseTitle: String, isRunningApp: Bool, style: ResourceStyle, usage: AppResourceUsage?) -> String {
    guard style == .gauge, isRunningApp, let usage, (usage.cpuPct != nil || usage.ramPct != nil) else {
        return baseTitle
    }
    let cpuText = usage.cpuPct == nil ? "-" : "\(formatResourceNumber(usage.cpuPct))%"
    let ramText = usage.ramPct == nil ? "-" : "\(formatResourceNumber(usage.ramPct))%"
    return "\(baseTitle) — CPU \(cpuText) · 메모리 \(ramText)"
}

/// 아이콘 크기에 맞춰 한 줄 숫자 글자 크기를 정한다(기본 44pt 기준 9pt, 축소 시 비례 축소).
func resourceLabelFontSize(forIconSize iconSize: CGFloat) -> CGFloat {
    if iconSize <= 28 { return 6.0 }
    if iconSize <= 34 { return 7.0 }
    return 9.0
}

/// 한 줄 숫자 앞 SF Symbol(`cpu`·`memorychip`) 크기(기본 44pt 기준 7pt).
func resourceSymbolPointSize(forIconSize iconSize: CGFloat) -> CGFloat {
    if iconSize <= 28 { return 4.5 }
    if iconSize <= 34 { return 5.5 }
    return 7.0
}

/// 시안 A·C 의 미니 게이지 폭(아이콘 폭의 60%).
func resourceGaugeWidth(forIconSize iconSize: CGFloat) -> CGFloat {
    max(12, (iconSize * 0.60).rounded())
}

/// 가로 배치에서 모든 타일(실행 중/미실행/서랍/휴지통/폴더)이 같은 기준선·판 높이를 쓰도록 시안별 한 줄 이하 자리 높이를 계산한다.
func resourceSlotHeight(forIconSize iconSize: CGFloat, style: ResourceStyle = .defaultStyle) -> CGFloat {
    switch style {
    case .gauge:
        return 8.0  // 상하 1pt 여유 + 2pt CPU 막대 + 2pt 간격 + 2pt RAM 막대
    case .number, .hybrid:
        if iconSize <= 28 { return 9.0 }
        if iconSize <= 34 { return 10.0 }
        return 12.0
    }
}

/// 가로 배치 막대 판의 공통 높이(아이콘 + 원 + 시안별 리소스 자리 + 상하 여백).
func uniformHorizontalPlateHeight(forIconSize iconSize: CGFloat, style: ResourceStyle = .defaultStyle) -> CGFloat {
    iconSize + 2 + 5 + 2 + resourceSlotHeight(forIconSize: iconSize, style: style) + 12
}

/// 시안 C(hybrid)에서 숫자로 페이드 전환할 타일 순번 집합(포인터에 가장 가까운 타일 + 양옆 1칸씩)을 계산한다.
func hybridNumberRevealedIndices(pointerCoordinate: CGFloat, tileCenters: [CGFloat], maxSnapDistance: CGFloat) -> Set<Int> {
    guard !tileCenters.isEmpty, maxSnapDistance > 0 else { return [] }
    var bestIndex: Int?
    var bestDist = CGFloat.greatestFiniteMagnitude
    for (idx, center) in tileCenters.enumerated() {
        let d = abs(pointerCoordinate - center)
        if d < bestDist {
            bestDist = d
            bestIndex = idx
        }
    }
    guard let bestIndex, bestDist <= maxSnapDistance else { return [] }
    var result: Set<Int> = [bestIndex]
    if bestIndex > 0 { result.insert(bestIndex - 1) }
    if bestIndex + 1 < tileCenters.count { result.insert(bestIndex + 1) }
    return result
}

let hybridCrossfadeDuration: TimeInterval = 0.15
let resourceMinSampleInterval: TimeInterval = 1.5
let resourceFollowUpDelay: TimeInterval = 1.6

/// 직전 수집에서 최소 간격(기본 1.5초)이 안 지났으면 중복 수집을 건너뛴다(앱 전환 시 CPU 튐 방지).
func shouldSkipResourceSample(now: TimeInterval, lastSample: TimeInterval?, minInterval: TimeInterval = resourceMinSampleInterval) -> Bool {
    guard let lastSample else { return false }
    return (now - lastSample) < minInterval
}

/// 시안 A·C 공용 미니 게이지(두께 2pt 캡슐 2개, 위 CPU·아래 메모리, 간격 2pt, 폭 = 아이콘 폭의 60%).
@MainActor
final class ResourceGaugeView: NSView {
    var iconSize: CGFloat = Appearance.defaultIconSize { didSet { if oldValue != iconSize { needsDisplay = true } } }
    var usage: AppResourceUsage? { didSet { if oldValue != usage { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    var barWidth: CGFloat { resourceGaugeWidth(forIconSize: iconSize) }

    func fillWidth(for pct: Double?) -> CGFloat {
        guard let pct, pct.isFinite, pct >= 0.5 else { return 0 }
        let clamped = min(100.0, max(0.0, pct))
        return min(barWidth, max(2.0, barWidth * CGFloat(clamped) / 100.0))
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = barWidth
        let h: CGFloat = 2.0
        let gap: CGFloat = 2.0
        let totalH = h * 2 + gap
        let x0 = ((bounds.width - w) / 2.0).rounded()
        let y0 = ((bounds.height - totalH) / 2.0).rounded()

        let cpuRect = NSRect(x: x0, y: y0, width: w, height: h)
        let ramRect = NSRect(x: x0, y: y0 + h + gap, width: w, height: h)

        ResourceVisualStyle.trackColor.setFill()
        NSBezierPath(roundedRect: cpuRect, xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: ramRect, xRadius: 1, yRadius: 1).fill()

        let cpuFill = fillWidth(for: usage?.cpuPct)
        if cpuFill > 0 {
            ResourceVisualStyle.color(for: usage?.cpuPct).setFill()
            NSBezierPath(roundedRect: NSRect(x: x0, y: y0, width: cpuFill, height: h), xRadius: 1, yRadius: 1).fill()
        }
        let ramFill = fillWidth(for: usage?.ramPct)
        if ramFill > 0 {
            ResourceVisualStyle.color(for: usage?.ramPct).setFill()
            NSBezierPath(roundedRect: NSRect(x: x0, y: y0 + h + gap, width: ramFill, height: h), xRadius: 1, yRadius: 1).fill()
        }
    }
}

/// 시안 B·C 공용 한 줄 숫자(`[cpu 7pt] 4 · [memorychip 7pt] 19`, SF Rounded monospacedDigit 9pt, 바탕 없음).
@MainActor
final class ResourceNumberView: NSView {
    var iconSize: CGFloat = Appearance.defaultIconSize { didSet { if oldValue != iconSize { needsDisplay = true } } }
    var usage: AppResourceUsage? { didSet { if oldValue != usage { needsDisplay = true } } }

    var summaryText: String { formatResourceInlinePair(usage).combined }

    private func makeTintedSymbol(_ name: String, pointSize: CGFloat, color: NSColor) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium, scale: .small)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        let size = base.size
        return NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    func measuredContentWidth() -> CGFloat {
        let fontSize = resourceLabelFontSize(forIconSize: iconSize)
        let symSize = resourceSymbolPointSize(forIconSize: iconSize)
        let font = resourceRoundedMonospacedFont(ofSize: fontSize, weight: .medium)
        let pair = formatResourceInlinePair(usage)
        let symGap: CGFloat = iconSize <= 28 ? 0.4 : 0.7
        let dotGap: CGFloat = iconSize <= 28 ? 0.7 : 1.0
        let cfg = NSImage.SymbolConfiguration(pointSize: symSize, weight: .medium, scale: .small)
        let cpuSymW = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)?.size.width ?? symSize
        let ramSymW = NSImage(systemSymbolName: "memorychip", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)?.size.width ?? symSize
        let cpuW = (pair.cpu as NSString).size(withAttributes: [.font: font]).width
        let dotW = ("·" as NSString).size(withAttributes: [.font: font]).width
        let ramW = (pair.ram as NSString).size(withAttributes: [.font: font]).width
        return cpuSymW + symGap + cpuW + dotGap + dotW + dotGap + ramSymW + symGap + ramW
    }

    override func draw(_ dirtyRect: NSRect) {
        let fontSize = resourceLabelFontSize(forIconSize: iconSize)
        let symSize = resourceSymbolPointSize(forIconSize: iconSize)
        let pair = formatResourceInlinePair(usage)
        let cpuLevel = resourceAlertLevel(for: usage?.cpuPct)
        let ramLevel = resourceAlertLevel(for: usage?.ramPct)
        let cpuFont = resourceRoundedMonospacedFont(ofSize: fontSize, weight: cpuLevel == .normal ? .medium : .semibold)
        let ramFont = resourceRoundedMonospacedFont(ofSize: fontSize, weight: ramLevel == .normal ? .medium : .semibold)
        let sepFont = resourceRoundedMonospacedFont(ofSize: fontSize, weight: .medium)

        let cpuColor = ResourceVisualStyle.color(for: usage?.cpuPct)
        let ramColor = ResourceVisualStyle.color(for: usage?.ramPct)
        let sepColor = ResourceVisualStyle.normalColor

        let cpuSym = makeTintedSymbol("cpu", pointSize: symSize, color: cpuColor)
        let ramSym = makeTintedSymbol("memorychip", pointSize: symSize, color: ramColor)

        let cpuAttrs: [NSAttributedString.Key: Any] = [.font: cpuFont, .foregroundColor: cpuColor]
        let ramAttrs: [NSAttributedString.Key: Any] = [.font: ramFont, .foregroundColor: ramColor]
        let sepAttrs: [NSAttributedString.Key: Any] = [.font: sepFont, .foregroundColor: sepColor]

        let cpuSize = (pair.cpu as NSString).size(withAttributes: cpuAttrs)
        let sepSize = ("·" as NSString).size(withAttributes: sepAttrs)
        let ramSize = (pair.ram as NSString).size(withAttributes: ramAttrs)
        let cpuSymSize = cpuSym?.size ?? NSSize(width: symSize, height: symSize)
        let ramSymSize = ramSym?.size ?? NSSize(width: symSize, height: symSize)

        let symGap: CGFloat = iconSize <= 28 ? 0.4 : 0.7
        let dotGap: CGFloat = iconSize <= 28 ? 0.7 : 1.0
        let totalW = cpuSymSize.width + symGap + cpuSize.width + dotGap + sepSize.width + dotGap + ramSymSize.width + symGap + ramSize.width

        var x = (bounds.width - totalW) / 2.0
        let textY = ((bounds.height - cpuSize.height) / 2.0).rounded()
        let capMidY = textY - cpuFont.descender + cpuFont.capHeight / 2.0

        if let cpuSym {
            let symY = (capMidY - cpuSymSize.height / 2.0).rounded()
            cpuSym.draw(in: NSRect(x: x, y: symY, width: cpuSymSize.width, height: cpuSymSize.height))
        }
        x += cpuSymSize.width + symGap
        (pair.cpu as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: cpuAttrs)
        x += cpuSize.width + dotGap
        ("·" as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: sepAttrs)
        x += sepSize.width + dotGap
        if let ramSym {
            let symY = (capMidY - ramSymSize.height / 2.0).rounded()
            ramSym.draw(in: NSRect(x: x, y: symY, width: ramSymSize.width, height: ramSymSize.height))
        }
        x += ramSymSize.width + symGap
        (pair.ram as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: ramAttrs)
    }
}

/// 시안 A(gauge)·B(number)·C(hybrid)를 한 자리에서 전환·표시하는 리소스 슬롯 뷰(바탕 상자 없음).
@MainActor
final class ResourceSlotView: NSView {
    let gaugeView = ResourceGaugeView()
    let numberView = ResourceNumberView()
    private(set) var style: ResourceStyle
    private(set) var iconSize: CGFloat
    private(set) var usage: AppResourceUsage?
    private(set) var isHybridShowingNumber = false

    init(iconSize: CGFloat, style: ResourceStyle, usage: AppResourceUsage?) {
        self.iconSize = iconSize
        self.style = style
        self.usage = usage
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        clipsToBounds = false
        setAccessibilityElement(false)

        for sub in [gaugeView, numberView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            sub.wantsLayer = true
            sub.clipsToBounds = false
            addSubview(sub)
            NSLayoutConstraint.activate([
                sub.leadingAnchor.constraint(equalTo: leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: trailingAnchor),
                sub.topAnchor.constraint(equalTo: topAnchor),
                sub.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        apply(iconSize: iconSize, style: style, usage: usage)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(iconSize: CGFloat, style: ResourceStyle, usage: AppResourceUsage?) {
        let styleChanged = self.style != style
        self.iconSize = iconSize
        self.style = style
        self.usage = usage
        gaugeView.iconSize = iconSize
        gaugeView.usage = usage
        numberView.iconSize = iconSize
        numberView.usage = usage
        if styleChanged {
            isHybridShowingNumber = false
        }
        switch style {
        case .gauge:
            gaugeView.isHidden = false
            gaugeView.alphaValue = 1
            numberView.isHidden = true
            numberView.alphaValue = 0
        case .number:
            gaugeView.isHidden = true
            gaugeView.alphaValue = 0
            numberView.isHidden = false
            numberView.alphaValue = 1
        case .hybrid:
            gaugeView.isHidden = false
            numberView.isHidden = false
            gaugeView.alphaValue = isHybridShowingNumber ? 0 : 1
            numberView.alphaValue = isHybridShowingNumber ? 1 : 0
        }
    }

    func setHybridShowingNumber(_ show: Bool, animated: Bool, duration: TimeInterval = hybridCrossfadeDuration) {
        guard style == .hybrid, isHybridShowingNumber != show else { return }
        isHybridShowingNumber = show
        let targetGaugeAlpha: CGFloat = show ? 0 : 1
        let targetNumberAlpha: CGFloat = show ? 1 : 0
        if animated && duration > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                gaugeView.animator().alphaValue = targetGaugeAlpha
                numberView.animator().alphaValue = targetNumberAlpha
            }
        } else {
            gaugeView.alphaValue = targetGaugeAlpha
            numberView.alphaValue = targetNumberAlpha
        }
    }
}

/// 아이콘 + 5pt 원형 실행 표시 + (실행 중 앱일 때) 시안 A/B/C 리소스 슬롯을 한 타일 컨테이너로 조립한다.
/// 가로 배치에서는 미실행·서랍·휴지통·폴더 타일에도 같은 높이의 빈 자리를 두어 모든 아이콘 중심선을 한 줄로 맞춘다.
@MainActor
func buildTileContainerView(
    button: NSView,
    running: Bool,
    position: DockPosition,
    iconSize: CGFloat,
    showResources: Bool,
    usage: AppResourceUsage?,
    resourceStyle: ResourceStyle = .defaultStyle
) -> (container: NSStackView, resourceView: ResourceSlotView?, resourceSlotHeightConstraint: NSLayoutConstraint?) {
    button.wantsLayer = true
    let mark = makeRunningMarkView(visible: running)
    var parts: [NSView] = [button, mark]
    var slotRef: ResourceSlotView?
    var slotHConstraint: NSLayoutConstraint?

    let slotH = resourceSlotHeight(forIconSize: iconSize, style: resourceStyle)
    if showResources && running {
        let slot = ResourceSlotView(iconSize: iconSize, style: resourceStyle, usage: usage)
        let hCon = slot.heightAnchor.constraint(equalToConstant: slotH)
        hCon.isActive = true
        slotHConstraint = hCon
        slotRef = slot
        parts.append(slot)
    } else if !position.isVertical {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 1).isActive = true
        let hCon = spacer.heightAnchor.constraint(equalToConstant: slotH)
        hCon.isActive = true
        slotHConstraint = hCon
        parts.append(spacer)
    }

    let container = NSStackView(views: parts)
    container.orientation = .vertical
    container.spacing = 2
    container.alignment = .centerX
    container.wantsLayer = true
    container.clipsToBounds = false
    if let slotRef {
        slotRef.widthAnchor.constraint(equalTo: button.widthAnchor).isActive = true
    }
    return (container, slotRef, slotHConstraint)
}

/// 전체 코어 대비 CPU % 와 물리 메모리 대비 RAM(phys_footprint) % 를 계산한다.
func computeAppResourcePercents(
    deltaCPUNs: UInt64?,
    elapsedNs: UInt64,
    coreCount: Int,
    totalFootprintBytes: UInt64,
    physicalMemoryBytes: UInt64
) -> AppResourceUsage {
    let cpuPct: Double?
    if let deltaCPUNs, elapsedNs > 0, coreCount > 0 {
        let denom = Double(elapsedNs) * Double(coreCount)
        cpuPct = min(100.0, max(0.0, (Double(deltaCPUNs) / denom) * 100.0))
    } else {
        cpuPct = nil
    }
    let ramPct: Double?
    if physicalMemoryBytes > 0 {
        ramPct = min(100.0, max(0.0, (Double(totalFootprintBytes) / Double(physicalMemoryBytes)) * 100.0))
    } else {
        ramPct = nil
    }
    return AppResourceUsage(cpuPct: cpuPct, ramPct: ramPct)
}

/// 프로세스 귀속용 사전(PID 맵 + 가장 긴 번들 경로 우선 정렬)을 수집 1회당 한 번만 만든다.
struct ProcessAppIndex: Sendable {
    let byPID: [Int32: String]
    let rootsByLongestPath: [RunningAppProcessRoot]

    init(appRoots: [RunningAppProcessRoot]) {
        let valid = appRoots.filter { $0.mainPID > 0 }
        self.byPID = Dictionary(valid.map { ($0.mainPID, $0.appID) }, uniquingKeysWith: { first, _ in first })
        self.rootsByLongestPath = appRoots
            .filter { !$0.bundlePathPrefix.isEmpty }
            .sorted { $0.bundlePathPrefix.count > $1.bundlePathPrefix.count }
    }

    func matchByPath(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        for root in rootsByLongestPath {
            if path == root.bundlePathPrefix || path.hasPrefix(root.bundlePathPrefix + "/") {
                return root.appID
            }
        }
        return nil
    }
}

/// 개별 프로세스(pid/실행경로/책임 PID/부모 사슬)가 어느 실행 중 앱에 속하는지 찾는다.
func matchProcessToApp(
    pid: Int32,
    path: String,
    index: ProcessAppIndex,
    parentMap: [Int32: Int32],
    pathMap: [Int32: String] = [:],
    responsiblePID: Int32? = nil
) -> String? {
    if pid > 0, let direct = index.byPID[pid] { return direct }
    if let byPath = index.matchByPath(path) { return byPath }
    if let rpid = responsiblePID, rpid > 0, rpid != pid {
        if let hit = index.byPID[rpid] { return hit }
        if let rPath = pathMap[rpid], let hit = index.matchByPath(rPath) { return hit }
    }
    var cur = parentMap[pid] ?? 0
    var hops = 0
    while cur > 1 && hops < 12 {
        if let hit = index.byPID[cur] { return hit }
        if let ancPath = pathMap[cur], let hit = index.matchByPath(ancPath) { return hit }
        let next = parentMap[cur] ?? 0
        if next == cur { break }
        cur = next
        hops += 1
    }
    return nil
}

func matchProcessToApp(
    pid: Int32,
    path: String,
    appRoots: [RunningAppProcessRoot],
    parentMap: [Int32: Int32],
    pathMap: [Int32: String] = [:],
    responsiblePID: Int32? = nil
) -> String? {
    matchProcessToApp(pid: pid, path: path, index: ProcessAppIndex(appRoots: appRoots),
                      parentMap: parentMap, pathMap: pathMap, responsiblePID: responsiblePID)
}

/// WebKit 도우미 등 launchd 산하 XPC 프로세스의 책임 PID 를 런타임 dlsym 으로만 조회한다(링크 의존 없음).
private let responsiblePIDLookup: (@convention(c) (pid_t) -> pid_t)? = {
    guard let handle = dlopen(nil, RTLD_LAZY),
          let sym = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(sym, to: (@convention(c) (pid_t) -> pid_t).self)
}()

/// libproc(proc_listallpids·proc_pidpath·proc_pidinfo·proc_pid_rusage) 만으로 실행 중 앱별 CPU·RAM % 를 수집한다.
final class ProcessResourceSampler: @unchecked Sendable {
    private var prevCPUTimeNs: [Int32: UInt64] = [:]
    private var prevTimestampNs: UInt64?
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private let coreCount: Int
    private let physicalMemory: UInt64
    let useResponsibilityAPI: Bool

    init(useResponsibilityAPI: Bool = true) {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(max(1, info.numer))
        self.timebaseDenom = UInt64(max(1, info.denom))
        self.coreCount = max(1, ProcessInfo.processInfo.processorCount)
        self.physicalMemory = ProcessInfo.processInfo.physicalMemory
        self.useResponsibilityAPI = useResponsibilityAPI
    }

    func resetBaseline() {
        prevCPUTimeNs = [:]
        prevTimestampNs = nil
    }

    private func machTicksToNs(_ ticks: UInt64) -> UInt64 {
        let (hi, lo) = ticks.multipliedFullWidth(by: timebaseNumer)
        if hi == 0 { return lo / timebaseDenom }
        return (ticks / timebaseDenom) &* timebaseNumer
    }

    func sample(appRoots: [RunningAppProcessRoot]) -> [String: AppResourceUsage] {
        let validRoots = appRoots.filter { $0.mainPID > 0 }
        guard !validRoots.isEmpty else {
            resetBaseline()
            return [:]
        }
        let appIndex = ProcessAppIndex(appRoots: validRoots)
        let nowNs = machTicksToNs(mach_absolute_time())
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [:] }
        let cap = Int(estimatedCount) + 64
        var pids = [pid_t](repeating: 0, count: cap)
        let count = Int(proc_listallpids(&pids, Int32(cap * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [:] }

        var parentMap: [Int32: Int32] = [:]
        var pathMap: [Int32: String] = [:]
        var pathBuf = [CChar](repeating: 0, count: 4096)

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize {
                parentMap[pid] = Int32(bsd.pbi_ppid)
            }
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            if pathLen > 0 {
                let bytes = pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }
                pathMap[pid] = String(decoding: bytes, as: UTF8.self)
            }
        }

        var cpuByApp: [String: UInt64] = [:]
        var ramByApp: [String: UInt64] = [:]
        var hasDeltaByApp: Set<String> = []
        var nextCPUTimeNs: [Int32: UInt64] = [:]
        let elapsedNs: UInt64 = prevTimestampNs.map { nowNs > $0 ? nowNs - $0 : 0 } ?? 0

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let respPID: Int32? = (useResponsibilityAPI ? responsiblePIDLookup?(pid) : nil)
            guard let appID = matchProcessToApp(pid: pid, path: pathMap[pid] ?? "", index: appIndex,
                                                parentMap: parentMap, pathMap: pathMap, responsiblePID: respPID) else {
                continue
            }
            var rusage = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr) == 0
                }
            }
            guard ok else { continue }
            ramByApp[appID, default: 0] &+= rusage.ri_phys_footprint
            let totalTicks = rusage.ri_user_time &+ rusage.ri_system_time
            let totalNs = machTicksToNs(totalTicks)
            nextCPUTimeNs[pid] = totalNs
            if elapsedNs > 0, let prev = prevCPUTimeNs[pid], totalNs >= prev {
                cpuByApp[appID, default: 0] &+= (totalNs - prev)
                hasDeltaByApp.insert(appID)
            }
        }

        prevCPUTimeNs = nextCPUTimeNs
        prevTimestampNs = nowNs

        var result: [String: AppResourceUsage] = [:]
        for root in validRoots {
            let id = root.appID
            guard let ramBytes = ramByApp[id] else { continue }
            let delta: UInt64? = (elapsedNs > 0 && hasDeltaByApp.contains(id)) ? (cpuByApp[id] ?? 0) : nil
            result[id] = computeAppResourcePercents(
                deltaCPUNs: delta,
                elapsedNs: elapsedNs,
                coreCount: coreCount,
                totalFootprintBytes: ramBytes,
                physicalMemoryBytes: physicalMemory
            )
        }
        return result
    }
}

final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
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

/// Finder 에서 파일·앱을 막대에 끌어다 놓을 수 있게 받는 루트 뷰.
/// NSGlassEffectContainerView 를 쓰면 하위 아이콘 층 위로 유리 효과가 덮어 합성되므로 일반 NSView 를 쓴다.
@MainActor
final class DockDropView: NSView {
    var onExternalDrag: (([URL], NSPoint) -> NSDragOperation)?
    var onExternalExit: (() -> Void)?
    var onExternalDrop: (([URL], NSPoint) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    func attachBar(_ bar: NSView) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func screenPoint(for sender: NSDraggingInfo) -> NSPoint {
        window?.convertPoint(toScreen: sender.draggingLocation) ?? NSEvent.mouseLocation
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        return onExternalDrag?(urls, screenPoint(for: sender)) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        return onExternalDrag?(urls, screenPoint(for: sender)) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onExternalExit?() }
    override func draggingEnded(_ sender: NSDraggingInfo) { onExternalExit?() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        return onExternalDrop?(urls, screenPoint(for: sender)) ?? false
    }
}

/// 유리 판(NSGlassEffectView)과 내용(글자·아이콘)을 형제 뷰로 분리해 투명도가 유리 판에만 적용되게 한 블록 컨테이너.
/// 외부에서 파일·앱 번들을 끌어 올 때 휴지통 위인지 판정한다.
/// `.app` 끌기는 빈칸(placeholder) 개폐로 막대가 밀려 판정이 진동하지 않도록 빈칸이 없던 기준 자리(baselineTrashRect)를 우선 사용한다.
func isExternalDragOverTrash(
    point: CGPoint,
    liveTrashRect: CGRect?,
    baselineTrashRect: CGRect?,
    isAppBundleDrag: Bool
) -> Bool {
    let targetRect = isAppBundleDrag ? (baselineTrashRect ?? liveTrashRect) : liveTrashRect
    guard let targetRect else { return false }
    return targetRect.contains(point)
}

/// 앱 열기·활성화 결과에 따라 ⌥ / ⌥⌘ 클릭의 후속 가리기(이전 앱·기타 앱 숨김)를 실행할지 판정한다.
/// 열기가 실패했거나 URL 없는 타일의 PID 활성화가 실패했으면 다른 앱을 숨기지 않는다.
func shouldPerformPostOpenHide(
    hasAppURL: Bool,
    activatedFallbackPIDApp: Bool,
    openErrorPresent: Bool
) -> Bool {
    if hasAppURL {
        return !openErrorPresent
    }
    return activatedFallbackPIDApp
}

/// 유리 판 바로 위·글자 아래에 까는 검은 층의 불투명도. 밝은 배경에서도 흰 글자가 4.5:1 이 되는 값이며 투명도 설정과 무관하다.
let glassScrimAlpha: CGFloat = 0.65

/// 판과 같은 둥글기의 검은 층. 클릭·끌기를 가로채지 않는다.
final class GlassScrimBox: NSBox {
    convenience init(radius: CGFloat) {
        self.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        cornerRadius = radius
        fillColor = NSColor(white: 0, alpha: glassScrimAlpha)
        translatesAutoresizingMaskIntoConstraints = false
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `parent` 를 가득 채우도록 `sibling` 바로 위(없으면 맨 아래)에 끼운다.
    func fill(_ parent: NSView, above sibling: NSView? = nil) {
        parent.addSubview(self, positioned: sibling == nil ? .below : .above, relativeTo: sibling)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            topAnchor.constraint(equalTo: parent.topAnchor),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }
}

@MainActor
final class BlockPlateView: NSView {
    let glass = NSGlassEffectView()
    let scrim = GlassScrimBox(radius: 20)
    let contentStack: NSStackView
    let bodyView: NSView
    let isVertical: Bool
    private var thicknessConstraint: NSLayoutConstraint?

    init(content: NSStackView, isVertical: Bool, opacity: Double, resourceStyle: ResourceStyle = .defaultStyle) {
        self.contentStack = content
        self.isVertical = isVertical
        let body = inset(content, x: isVertical ? 6 : 12, y: isVertical ? 12 : 6)
        self.bodyView = body
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        clipsToBounds = false
        content.wantsLayer = true
        content.clipsToBounds = false

        glass.style = .regular
        glass.cornerRadius = 20
        glass.alphaValue = CGFloat(opacity)
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        scrim.fill(self, above: glass)

        body.wantsLayer = true
        body.clipsToBounds = false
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
            ? widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
            : heightAnchor.constraint(equalToConstant: uniformHorizontalPlateHeight(forIconSize: Appearance.defaultIconSize, style: resourceStyle))
        thickness.isActive = true
        thicknessConstraint = thickness
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyMetrics(iconSize: CGFloat, opacity: Double, resourceStyle: ResourceStyle = .defaultStyle) {
        let thickness = isVertical ? (iconSize + 20) : uniformHorizontalPlateHeight(forIconSize: iconSize, style: resourceStyle)
        thicknessConstraint?.constant = thickness
        glass.cornerRadius = min(32, max(14, ((iconSize + 20) * 0.3125).rounded()))
        scrim.cornerRadius = glass.cornerRadius
        glass.alphaValue = CGFloat(opacity)
    }
}

/// 폴더 스택 팝오버의 스크롤 뷰를 너비·높이 제약과 위에서부터 보이는 뒤집힌 문서 뷰로 구성한다.
@MainActor
func makeStackScrollView(documentContent: NSView, viewportSize: CGSize) -> NSScrollView {
    documentContent.layoutSubtreeIfNeeded()
    let contentSize = documentContent.fittingSize
    let docWidth = max(viewportSize.width, contentSize.width)
    let docHeight = max(viewportSize.height, contentSize.height)
    let doc = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: docWidth, height: docHeight))
    documentContent.translatesAutoresizingMaskIntoConstraints = false
    doc.addSubview(documentContent)
    NSLayoutConstraint.activate([
        documentContent.topAnchor.constraint(equalTo: doc.topAnchor),
        documentContent.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        documentContent.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor),
    ])
    doc.layoutSubtreeIfNeeded()

    let scroll = NSScrollView(frame: NSRect(origin: .zero, size: viewportSize))
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = doc
    NSLayoutConstraint.activate([
        scroll.widthAnchor.constraint(equalToConstant: viewportSize.width),
        scroll.heightAnchor.constraint(equalToConstant: viewportSize.height),
    ])
    doc.scroll(.zero)
    return scroll
}

/// 폴더 스택 팝오버의 스크롤 뷰 크기(격자·목록)를 계산한다.
func stackScrollViewportSize(entryCount: Int, viewMode: StackViewMode) -> CGSize {
    let count = max(1, entryCount)
    switch viewMode {
    case .list:
        return CGSize(width: 270, height: min(340, CGFloat(count * 26 + 24)))
    case .grid:
        let rows = (count + 3) / 4
        return CGSize(width: 324, height: min(360, CGFloat(rows * 82 + 24)))
    }
}

/// 폴더 스택 디렉터리 안의 보이는 항목을 지정한 정렬 기준으로 나열한다.
func listStackEntries(at directoryURL: URL, sortBy: StackSortBy, limit: Int = 40) -> [URL] {
    let keys: [URLResourceKey] = [.nameKey, .contentModificationDateKey, .addedToDirectoryDateKey, .localizedTypeDescriptionKey, .isHiddenKey]
    guard let raw = try? FileManager.default.contentsOfDirectory(
        at: directoryURL,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles]
    ) else { return [] }
    let sorted = raw.sorted { a, b in
        let va = try? a.resourceValues(forKeys: Set(keys))
        let vb = try? b.resourceValues(forKeys: Set(keys))
        switch sortBy {
        case .name:
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        case .dateModified:
            let da = va?.contentModificationDate ?? .distantPast
            let db = vb?.contentModificationDate ?? .distantPast
            return da == db ? a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending : da > db
        case .dateAdded:
            let da = va?.addedToDirectoryDate ?? va?.contentModificationDate ?? .distantPast
            let db = vb?.addedToDirectoryDate ?? vb?.contentModificationDate ?? .distantPast
            return da == db ? a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending : da > db
        case .kind:
            let ka = va?.localizedTypeDescription ?? a.pathExtension
            let kb = vb?.localizedTypeDescription ?? b.pathExtension
            let cmp = ka.localizedStandardCompare(kb)
            return cmp == .orderedSame ? a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending : cmp == .orderedAscending
        }
    }
    return Array(sorted.prefix(max(0, limit)))
}

// MARK: 사용량

struct Provider: Decodable, Equatable, Sendable {
    struct Window: Decodable, Equatable, Sendable {
        let leftPct: Double?
        let resetsAt: Double?  // epoch 밀리초
    }
    struct Billing: Decodable, Equatable, Sendable {
        let totalPercentUsed: Double?
        let cycleEnd: Double?  // epoch 밀리초
    }
    struct Tokens: Decodable, Equatable, Sendable {
        let today: Double?
        let last30d: Double?
    }
    enum CodingKeys: String, CodingKey {
        case provider, label, available, session, weekly, tokens, billing, note
    }
    let provider: String
    let label: String
    let available: Bool
    let session: Window?
    let weekly: Window?
    let tokens: Tokens?
    let billing: Billing?
    var note: String? = nil

    init(provider: String, label: String, available: Bool, session: Window?, weekly: Window?, tokens: Tokens?, billing: Billing? = nil, note: String? = nil) {
        self.provider = provider
        self.label = label
        self.available = available
        self.session = session
        self.weekly = weekly
        self.tokens = tokens
        self.billing = billing
        self.note = note
    }

    var hasSessionOrWeekly: Bool {
        session?.leftPct != nil || session?.resetsAt != nil || weekly?.leftPct != nil || weekly?.resetsAt != nil
    }

    /// session·weekly 가 둘 다 없을 때 팝오버에 보일 한도 초기화 시각(epoch 밀리초, 0 이하 제외).
    var billingResetAt: Double? {
        guard !hasSessionOrWeekly, let ms = billing?.cycleEnd, ms.isFinite, ms > 0 else { return nil }
        return ms
    }

    /// 막대에 그릴 값. 없는 창은 뺀다 — 0 으로 채우지 않는다.
    /// session·weekly 가 둘 다 없을 때만 billing.totalPercentUsed 로 "한도"(100 − used, 0~100)를 보여 준다.
    var meters: [(name: String, leftPct: Double)] {
        let windows = [("세션", session?.leftPct), ("주간", weekly?.leftPct)].compactMap { name, pct in
            pct.map { (name, min(100, max(0, $0))) }
        }
        if !windows.isEmpty { return windows }
        guard !hasSessionOrWeekly, let used = billing?.totalPercentUsed, used.isFinite else { return [] }
        return [("한도", min(100, max(0, 100 - used)))]
    }
}

// MARK: 공급자 아이콘

enum IconSource: Equatable {
    case file(String)
    case app(String)
    case bundled(String)
    case badge(letter: String, color: Int)
}

/// 실제 설치된 앱에서 확인한 번들 ID 만 넣는다. 앱이 없어도 번들 로고(providerBundledIcons)로 폴백한다.
let providerApps = [
    "claude": "com.anthropic.claudefordesktop",
    "codex": "com.openai.codex",
    "gemini": "com.google.GeminiMacOS",
]

let providerBundledIcons = [
    "claude": "claude.svg",
    "codex": "codex.svg",
    "gemini": "gemini.svg",
    "cursor": "grok.svg",
    "grok": "grok.svg",
]

/// 설정한 파일 → 설치된 앱 → 번들 로고 → 글자 배지. 배지 색은 provider 마다 늘 같다.
func iconSource(for provider: Provider, icons: [String: String], badgeColors: Int,
                readable: (String) -> Bool, installed: (String) -> Bool,
                bundledReadable: (String) -> Bool = { _ in true }) -> IconSource {
    if let path = icons[provider.provider].map({ ($0 as NSString).expandingTildeInPath }), readable(path) { return .file(path) }
    if let id = providerApps[provider.provider], installed(id) { return .app(id) }
    if let name = providerBundledIcons[provider.provider], bundledReadable(name) { return .bundled(name) }
    let letter = provider.label.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    return .badge(letter: letter, color: provider.provider.utf8.reduce(0) { $0 + Int($1) } % badgeColors)
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// 사용량을 지금 조회할지. 겹쳐 돌리지 않고, 결과를 보일 자리가 없으면 돌리지 않는다.
func shouldRunUsage(running: Bool, configBroken: Bool, shown: [ShownBlock]) -> Bool {
    !running && !configBroken && shown.contains { $0.type == .usage }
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
func usageNotice(configBroken: Bool, totalProviders: Int, visibleProviders: Int,
                 updated: Bool, failed: Bool) -> String? {
    if configBroken { return "설정 파일 오류" }
    if visibleProviders > 0 { return nil }
    if totalProviders > 0 { return "표시할 에이전트 없음" }
    if failed { return "— 읽지 못함" }
    return updated ? "— 로그인한 AI 없음" : "— 읽는 중"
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

/// 셸 없이 프로세스를 실행하고 종료 상태와 표준 출력을 돌려준다. 끝날 때까지 스레드를 막으므로 메인에서 부르지 않는다.
func runProcess(_ argv: [String], cwd: URL? = nil, environment: [String: String]? = nil,
                timeout: TimeInterval) throws -> (status: Int32, exited: Bool, output: Data) {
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
    if let cwd { process.currentDirectoryURL = cwd }
    if let environment { process.environment = environment }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { throw Failure("명령을 실행하지 못했습니다: \(path)") }

    if done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if done.wait(timeout: .now() + 1) == .timedOut { kill(-process.processIdentifier, SIGKILL) }
        throw Failure("명령이 \(Int(timeout))초 안에 끝나지 않았습니다.")
    }
    try output.seek(toOffset: 0)
    let data = try output.readToEnd() ?? Data()
    return (process.terminationStatus, process.terminationReason == .exit, data)
}

/// 셸 없이 실행하고 표준 출력을 돌려준다. 끝날 때까지 스레드를 막으므로 메인에서 부르지 않는다.
func runCommand(_ argv: [String], timeout: TimeInterval = 30) throws -> Data {
    guard let path = argv.first, path.hasPrefix("/") else { throw Failure("usageCommand 의 첫 값은 절대경로여야 합니다.") }
    let result = try runProcess(argv, timeout: timeout)
    guard result.exited, result.status == 0 else {
        throw Failure("명령이 실패했습니다(코드 \(result.status)).")
    }
    return result.output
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

func resetText(_ window: Provider.Window?, now: Date = Date(), calendar: Calendar = .current) -> String {
    timeText(window?.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) }, now: now, calendar: calendar)
}

func billingResetText(_ provider: Provider, now: Date = Date(), calendar: Calendar = .current) -> String {
    timeText(provider.billingResetAt.map { Date(timeIntervalSince1970: $0 / 1000) }, now: now, calendar: calendar)
}

// MARK: 로그인 시 자동 시작 (SMAppService 판정)

enum StartAtLoginStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
}

enum StartAtLoginSyncAction: Equatable, Sendable {
    case noOp
    case register
    case unregister
}

let startAtLoginAttemptedDefaultsKey = "snikt.startAtLoginAttempted"
let startAtLoginErrorDefaultsKey = "snikt.startAtLoginLastError"

func loadPersistedStartAtLoginError(defaults: UserDefaults) -> String? {
    guard let msg = defaults.string(forKey: startAtLoginErrorDefaultsKey), !msg.isEmpty else { return nil }
    return msg
}

func savePersistedStartAtLoginError(_ message: String?, defaults: UserDefaults) {
    if let message, !message.isEmpty {
        defaults.set(message, forKey: startAtLoginErrorDefaultsKey)
    } else {
        defaults.removeObject(forKey: startAtLoginErrorDefaultsKey)
    }
}

/// `/Applications` 설치본이고 `SNIKT_SUPPORT_DIR` 격리 실행이 아닐 때만 로그인 항목을 다룬다.
func canManageStartAtLogin(bundlePath: String, env: [String: String]) -> Bool {
    if let support = env["SNIKT_SUPPORT_DIR"], !support.isEmpty { return false }
    let standardized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
    return standardized.hasPrefix("/Applications/") && standardized.hasSuffix(".app")
}

/// 앱 시작 시 로그인 자동 시작 동기화 판정.
/// - 사용자가 시스템 설정에서 끈 경우(`alreadyAttempted == true` && `.notRegistered`) 다시 켜지 않는다.
/// - `.requiresApproval` 이면 매 실행마다 다시 묻지 않는다.
func evaluateStartAtLoginSync(canManage: Bool,
                              configEnabled: Bool,
                              status: StartAtLoginStatus,
                              alreadyAttempted: Bool) -> StartAtLoginSyncAction {
    guard canManage else { return .noOp }
    if configEnabled {
        switch status {
        case .notRegistered, .notFound:
            return alreadyAttempted ? .noOp : .register
        case .enabled, .requiresApproval:
            return .noOp
        }
    } else {
        return status == .enabled ? .unregister : .noOp
    }
}

/// 우클릭 메뉴의 로그인 시 자동 시작 항목 표시(체크는 실제 등록 상태 기준).
func startAtLoginMenuDisplay(canManage: Bool,
                             status: StartAtLoginStatus,
                             lastError: String?,
                             configError: String? = nil) -> (title: String, checked: Bool, enabled: Bool) {
    guard canManage else {
        return ("로그인 시 자동 시작 (/Applications 전용)", false, false)
    }
    let checked = (status == .enabled)
    let enabled = (configError == nil)
    if status == .requiresApproval {
        return ("로그인 시 자동 시작 (시스템 설정 승인 필요)", false, enabled)
    }
    if let err = lastError, !err.isEmpty {
        let short = err.count > 36 ? String(err.prefix(36)) + "…" : err
        return ("로그인 시 자동 시작 (등록 실패: \(short))", checked, enabled)
    }
    return ("로그인 시 자동 시작", checked, enabled)
}

// MARK: 스마트 가리기 창 겹침 판정

struct SmartHideWindowInfo: Equatable, Sendable {
    let bounds: CGRect       // AppKit 화면 좌표계(주 화면 왼쪽 아래 원점)
    let layer: Int
    let ownerPID: pid_t
    let isMinimized: Bool
    let isHiddenApp: Bool
    let isRegularApp: Bool
    let isOnScreen: Bool
}

/// Quartz 전역 좌표(주 화면 왼쪽 위 원점, Y 아래 증가)를 AppKit 화면 좌표(왼쪽 아래 원점, Y 위 증가)로 변환한다.
func quartzRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
    CGRect(
        x: cgRect.origin.x,
        y: primaryScreenHeight - cgRect.origin.y - cgRect.size.height,
        width: cgRect.size.width,
        height: cgRect.size.height
    )
}

/// 스마트 가리기 겹침 판정에서 투명한 튐·확대 여유(`bar.edgeInsets`)를 제외한 실제 보이는 Dock 사각형을 구한다.
func smartHideDockRect(visibleBarFrame: CGRect, headroom: NSEdgeInsets) -> CGRect {
    CGRect(
        x: visibleBarFrame.minX + headroom.left,
        y: visibleBarFrame.minY + headroom.bottom,
        width: max(0, visibleBarFrame.width - headroom.left - headroom.right),
        height: max(0, visibleBarFrame.height - headroom.top - headroom.bottom)
    )
}

/// 주 화면의 현재 공간에서 일반 앱 창이 Dock 자리와 겹치는지(또는 전체 화면인지) 판정한다.
/// 최소화·숨긴 앱·Snikt 자신·바탕화면 층(layer != 0)·다른 화면 창은 제외한다.
func smartHideHasOverlappingWindow(windows: [SmartHideWindowInfo],
                                     dockFrame: CGRect,
                                     screen: CGRect,
                                     sniktPID: pid_t) -> Bool {
    guard dockFrame.width > 0, dockFrame.height > 0,
          screen.width > 0, screen.height > 0 else { return false }
    for w in windows {
        guard w.ownerPID != sniktPID else { continue }
        guard !w.isMinimized, !w.isHiddenApp, w.isRegularApp, w.isOnScreen else { continue }
        guard w.layer == 0 else { continue }
        guard w.bounds.width > 0, w.bounds.height > 0 else { continue }
        guard w.bounds.intersects(screen) else { continue }
        if w.bounds.intersects(dockFrame) {
            return true
        }
    }
    return false
}

// MARK: 다운로드 진행 표시 판정

struct DownloadProgressSample: Equatable, Sendable {
    let completedUnitCount: Int64
    let totalUnitCount: Int64
    let isIndeterminate: Bool
}

enum DownloadIndicatorState: Equatable, Sendable {
    case idle
    case indeterminate
    case determinate(Double)
}

func isDownloadsFolderURL(_ url: URL,
                          downloadsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")) -> Bool {
    url.standardizedFileURL.resolvingSymlinksInPath().path
        == downloadsURL.standardizedFileURL.resolvingSymlinksInPath().path
}

func isIncompleteDownloadFilename(_ name: String) -> Bool {
    let lower = name.lowercased()
    for suffix in [".crdownload", ".download", ".part"] {
        if lower.hasSuffix(suffix) && lower.count > suffix.count {
            return true
        }
    }
    return false
}

/// 여러 다운로드의 진행률을 합쳐 막대 상태를 계산한다.
/// - 전체 크기를 모르는 항목이 하나라도 있으면 짐작 숫자를 만들지 않고 `.indeterminate`.
/// - 진행 정보 없이 임시 파일(.crdownload/.download/.part)만 있으면 `.indeterminate`.
func aggregateDownloadProgress(published: [DownloadProgressSample], tempFileCount: Int) -> DownloadIndicatorState {
    if published.isEmpty {
        return tempFileCount > 0 ? .indeterminate : .idle
    }
    var completed: Int64 = 0
    var total: Int64 = 0
    for sample in published {
        if sample.isIndeterminate || sample.totalUnitCount <= 0 {
            return .indeterminate
        }
        completed += max(0, min(sample.completedUnitCount, sample.totalUnitCount))
        total += sample.totalUnitCount
    }
    guard total > 0 else { return .indeterminate }
    let ratio = Double(completed) / Double(total)
    return .determinate(min(1.0, max(0.0, ratio)))
}

func shouldBounceOnDownloadTransition(from previous: DownloadIndicatorState,
                                      to next: DownloadIndicatorState,
                                      reduceMotion: Bool,
                                      wasCancelled: Bool = false) -> Bool {
    previous != .idle && next == .idle && !reduceMotion && !wasCancelled
}

/// 복수 다운로드 중 마지막에 끝난 항목의 취소 여부를 기록하고, 전체 `.idle` 전환 때 꺼내 초기화한다.
struct DownloadCancelTracker: Equatable, Sendable {
    private(set) var lastFinishedWasCancelled = false

    mutating func recordItemFinished(wasCancelled: Bool) {
        lastFinishedWasCancelled = wasCancelled
    }

    mutating func consumeCancelledForTransition(to next: DownloadIndicatorState) -> Bool {
        guard next == .idle else { return false }
        defer { lastFinishedWasCancelled = false }
        return lastFinishedWasCancelled
    }

    mutating func reset() {
        lastFinishedWasCancelled = false
    }
}

/// 미확정 진행 막대 애니메이션을 유지할 수 있는지 판정(상태·크기·동작 줄이기 설정이 같고 이미 돌고 있으면 재시작하지 않는다).
func shouldKeepIndeterminateSlideAnimation(previousState: DownloadIndicatorState,
                                           nextState: DownloadIndicatorState,
                                           previousBounds: CGRect,
                                           nextBounds: CGRect,
                                           previousReduceMotion: Bool,
                                           nextReduceMotion: Bool,
                                           hasActiveAnimation: Bool) -> Bool {
    previousState == .indeterminate
        && nextState == .indeterminate
        && previousBounds == nextBounds
        && previousReduceMotion == nextReduceMotion
        && hasActiveAnimation
}

/// NSView 에 딸린 레이어에서도 확대(1.45→1.0) 복귀가 실제로 애니메이션되도록 명시적 CABasicAnimation 을 건다.
@MainActor
func applyMagnificationReset(to layer: CALayer,
                             duration: TimeInterval,
                             timingFunction: CAMediaTimingFunction? = nil) {
    if duration > 0 {
        let current = layer.presentation()?.transform ?? layer.transform
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: current)
        anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        anim.duration = duration
        anim.timingFunction = timingFunction ?? CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        anim.isRemovedOnCompletion = true
        layer.removeAnimation(forKey: "magnificationReset")
        layer.add(anim, forKey: "magnificationReset")
    } else {
        layer.removeAnimation(forKey: "magnificationReset")
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = CATransform3DIdentity
    CATransaction.commit()
}

// MARK: 위젯 배치 · 페이지 넘김 · 위젯별 판정 (0.9)

enum WidgetDisplaySize: String, Equatable, Sendable {
    case compact
    case wide
}

struct PlannedWidget: Equatable, Sendable {
    let kind: WidgetKind
    let size: WidgetDisplaySize
    let mainAxisLength: CGFloat
}

struct WidgetLayoutPlan: Equatable, Sendable {
    let pages: [[PlannedWidget]]
    let activePage: Int
    let pagerMainAxisLength: CGFloat

    var pageCount: Int { pages.count }
    var showsPager: Bool { pages.count > 1 }
    var visibleWidgets: [PlannedWidget] {
        pages.indices.contains(activePage) ? pages[activePage] : []
    }
}

func widgetOuterLength(kind: WidgetKind, size: WidgetDisplaySize, iconSize: CGFloat, isVertical: Bool) -> CGFloat {
    if isVertical {
        let vScale = min(1.25, max(0.92, iconSize / Appearance.defaultIconSize))
        switch (kind, size) {
        case (.clock, .compact): return max(68, (70 * vScale).rounded())
        case (.clock, .wide):    return max(86, (94 * vScale).rounded())
        case (_, .compact):      return max(78, (82 * vScale).rounded())
        case (_, .wide):         return max(98, (110 * vScale).rounded())
        }
    }
    // 가로 위젯은 글자·버튼·어두운 대비 바탕(40pt 여백)이 들어가므로 32pt 작은 아이콘에서도 1.0 미만으로 줄이지 않는다.
    let hScale = min(1.25, max(1.0, iconSize / Appearance.defaultIconSize))
    switch (kind, size) {
    case (.music, .compact):    return (176 * hScale).rounded()
    case (.music, .wide):       return (268 * hScale).rounded()
    case (.battery, .compact):  return (164 * hScale).rounded()
    case (.battery, .wide):     return (232 * hScale).rounded()
    case (.calendar, .compact): return (176 * hScale).rounded()
    case (.calendar, .wide):    return (248 * hScale).rounded()
    case (.clock, .compact):    return (140 * hScale).rounded()
    case (.clock, .wide):       return (196 * hScale).rounded()
    }
}

func widgetPagerOuterLength(pageCount: Int, isVertical: Bool) -> CGFloat {
    guard pageCount > 1 else { return 0 }
    return isVertical ? 24 : 22
}

struct WidgetPagerMetrics: Equatable, Sendable {
    let outerSize: CGSize
    let hitRect: CGRect
    let pillRect: CGRect
    let pillCornerRadius: CGFloat
    let dotRects: [CGRect]
    let buttonRects: [CGRect]
    let activeDotDiameter: CGFloat
    let inactiveDotDiameter: CGFloat

    var allDotsInsidePill: Bool {
        !dotRects.isEmpty && dotRects.allSatisfy { pillRect.contains($0) }
    }

    var pillInsideOuter: Bool {
        CGRect(origin: .zero, size: outerSize).contains(pillRect)
    }

    var hitInsideOuter: Bool {
        CGRect(origin: .zero, size: outerSize).contains(hitRect) && hitRect.contains(pillRect)
    }

    var allButtonsInsideHit: Bool {
        !buttonRects.isEmpty && buttonRects.allSatisfy { hitRect.insetBy(dx: -0.01, dy: -0.01).contains($0) }
    }

    var allButtonsInsideOuter: Bool {
        let bounds = CGRect(origin: .zero, size: outerSize)
        return !buttonRects.isEmpty && buttonRects.allSatisfy { bounds.insetBy(dx: -0.01, dy: -0.01).contains($0) }
    }

    var allDotsInsideMatchingButtons: Bool {
        guard dotRects.count == buttonRects.count, !dotRects.isEmpty else { return false }
        for i in dotRects.indices {
            if !buttonRects[i].contains(dotRects[i]) { return false }
            let center = CGPoint(x: dotRects[i].midX, y: dotRects[i].midY)
            for j in buttonRects.indices where j != i {
                if buttonRects[j].contains(center) { return false }
            }
        }
        return true
    }

    func buttonIndex(at point: CGPoint) -> Int? {
        buttonRects.firstIndex { $0.contains(point) }
    }
}

/// 얇고 작은 어두운 알약(판 높이의 절반 안팎)과 점·클릭 영역 좌표를 계산한다.
/// - 가로 막대: 세로 알약(세로 점), 세로 막대(좌·우): 가로 알약(가로 점).
/// - 버튼 경계는 이웃한 두 점의 중간에 두고 양 끝 버튼만 클릭 영역 끝까지 넓혀 모든 점이 자신의 버튼 안에 들어오게 한다.
/// - 아이콘 24~96pt·1~4쪽 전체에서 모든 점이 알약·자신 버튼 안에, 알약·버튼이 클릭 영역과 외곽 뷰 안에 들어오도록 보장한다.
func widgetPagerMetrics(
    pageCount: Int,
    activePage: Int,
    isVertical: Bool,
    crossThickness: CGFloat
) -> WidgetPagerMetrics {
    let count = max(1, pageCount)
    let clampedActive = min(max(0, activePage), count - 1)
    let outerMain = widgetPagerOuterLength(pageCount: max(2, count), isVertical: isVertical)
    let pillThickness: CGFloat = 12
    let activeDiameter: CGFloat = 5.0
    let inactiveDiameter: CGFloat = 4.0
    let dotPitch: CGFloat = 8.0
    let endPadding: CGFloat = 6.0

    let minPillCross = CGFloat(max(0, count - 1)) * dotPitch + activeDiameter + endPadding * 2
    let targetHalfCross = (crossThickness * 0.48).rounded()
    let preferredPillCross = min(crossThickness, max(minPillCross, min(minPillCross + 8, targetHalfCross)))
    let pillCross = max(minPillCross, preferredPillCross)
    let outerCross = max(pillCross, crossThickness)
    let hitCross = min(outerCross, max(pillCross + 12, 40))
    let hitStart = ((outerCross - hitCross) / 2).rounded()

    let outerSize = isVertical
        ? CGSize(width: outerCross, height: outerMain)
        : CGSize(width: outerMain, height: outerCross)
    let hitRect = isVertical
        ? CGRect(x: hitStart, y: 0, width: hitCross, height: outerMain)
        : CGRect(x: 0, y: hitStart, width: outerMain, height: hitCross)
    let pillRect = isVertical
        ? CGRect(x: ((outerCross - pillCross) / 2).rounded(),
                 y: ((outerMain - pillThickness) / 2).rounded(),
                 width: pillCross,
                 height: pillThickness)
        : CGRect(x: ((outerMain - pillThickness) / 2).rounded(),
                 y: ((outerCross - pillCross) / 2).rounded(),
                 width: pillThickness,
                 height: pillCross)

    var dotCenters: [CGFloat] = []
    var dotRects: [CGRect] = []
    for idx in 0..<count {
        let d = (idx == clampedActive) ? activeDiameter : inactiveDiameter
        let r = d / 2
        let offset = (CGFloat(idx) - CGFloat(count - 1) / 2.0) * dotPitch
        if isVertical {
            let cx = pillRect.midX + offset
            let cy = pillRect.midY
            dotCenters.append(cx)
            dotRects.append(CGRect(x: cx - r, y: cy - r, width: d, height: d))
        } else {
            let cx = pillRect.midX
            let cy = pillRect.midY - offset
            dotCenters.append(cy)
            dotRects.append(CGRect(x: cx - r, y: cy - r, width: d, height: d))
        }
    }

    var buttonRects: [CGRect] = []
    for idx in 0..<count {
        if isVertical {
            let minX = (idx == 0) ? hitRect.minX : (dotCenters[idx - 1] + dotCenters[idx]) / 2
            let maxX = (idx == count - 1) ? hitRect.maxX : (dotCenters[idx] + dotCenters[idx + 1]) / 2
            buttonRects.append(CGRect(x: minX, y: 0, width: maxX - minX, height: outerMain))
        } else {
            // AppKit 기본 좌표계에서 idx 0 이 가장 위쪽(y 가 큰 쪽)
            let maxY = (idx == 0) ? hitRect.maxY : (dotCenters[idx - 1] + dotCenters[idx]) / 2
            let minY = (idx == count - 1) ? hitRect.minY : (dotCenters[idx] + dotCenters[idx + 1]) / 2
            buttonRects.append(CGRect(x: 0, y: minY, width: outerMain, height: maxY - minY))
        }
    }

    return WidgetPagerMetrics(
        outerSize: outerSize,
        hitRect: hitRect,
        pillRect: pillRect,
        pillCornerRadius: pillThickness / 2,
        dotRects: dotRects,
        buttonRects: buttonRects,
        activeDotDiameter: activeDiameter,
        inactiveDotDiameter: inactiveDiameter
    )
}

/// 어느 페이지로 넘기더라도 막대가 화면 밖으로 나가지 않기 위해 확보해야 하는 최소 위젯 자리.
/// - 위젯 1개: 그 위젯의 작은 크기 길이(+ 앞 간격)
/// - 위젯 2개 이상: 한 페이지에 모두 들어가는 길이와 (가장 큰 작은 위젯 1개 + 페이지 점) 길이 중 작은 값
func minimumSingleWidgetBudget(
    enabled: [WidgetKind],
    hasLeadingPlates: Bool = true,
    iconSize: CGFloat = Appearance.defaultIconSize,
    isVertical: Bool = false,
    spacing: CGFloat = 10
) -> CGFloat {
    guard !enabled.isEmpty else { return 0 }
    let leading = hasLeadingPlates ? spacing : 0
    let compacts = enabled.map { widgetOuterLength(kind: $0, size: .compact, iconSize: iconSize, isVertical: isVertical) }
    let allOnOnePage = leading + compacts.reduce(0, +) + CGFloat(max(0, compacts.count - 1)) * spacing
    if enabled.count == 1 {
        return allOnOnePage
    }
    let largestCompact = compacts.max() ?? 0
    let pager = widgetPagerOuterLength(pageCount: 2, isVertical: isVertical)
    let singlePaged = leading + largestCompact + spacing + pager
    return min(allOnOnePage, singlePaged)
}

/// 남은 막대 길이에 맞춰 위젯 크기(작은·넓은)와 세트(페이지) 분할을 계산한다.
/// - 최소 위젯 1개(+ 페이지 점) 자리도 남지 않으면 위젯을 숨겨 막대가 화면 밖으로 나가지 않게 한다.
/// - 모두 작은 크기로도 한 페이지에 들어가지 않으면 한 세트씩 나누고 점 표시기 자리를 확보한다.
/// - 한 세트 안에서는 남은 자리가 허락하는 만큼 앞쪽 위젯부터 넓은 크기로 키운다.
func planWidgetLayout(
    enabled: [WidgetKind],
    remainingLength: CGFloat,
    hasLeadingPlates: Bool = true,
    iconSize: CGFloat = Appearance.defaultIconSize,
    isVertical: Bool = false,
    spacing: CGFloat = 10,
    currentPage: Int = 0,
    widgetsPerSet: WidgetsPerSet = .auto
) -> WidgetLayoutPlan {
    guard !enabled.isEmpty else {
        return WidgetLayoutPlan(pages: [], activePage: 0, pagerMainAxisLength: 0)
    }
    let minRequired = minimumSingleWidgetBudget(
        enabled: enabled,
        hasLeadingPlates: hasLeadingPlates,
        iconSize: iconSize,
        isVertical: isVertical,
        spacing: spacing
    )
    guard remainingLength >= minRequired else {
        return WidgetLayoutPlan(pages: [], activePage: 0, pagerMainAxisLength: 0)
    }

    func totalCost(_ lengths: [CGFloat], pagerLen: CGFloat) -> CGFloat {
        guard !lengths.isEmpty else { return 0 }
        let leading = hasLeadingPlates ? spacing : 0
        let internalGaps = CGFloat(max(0, lengths.count - 1)) * spacing
        let pager = pagerLen > 0 ? (spacing + pagerLen) : 0
        return leading + lengths.reduce(0, +) + internalGaps + pager
    }

    func upgradePage(_ kinds: [WidgetKind], budget: CGFloat, pagerLen: CGFloat) -> [PlannedWidget] {
        var sizes = Array(repeating: WidgetDisplaySize.compact, count: kinds.count)
        var lengths = kinds.map { widgetOuterLength(kind: $0, size: .compact, iconSize: iconSize, isVertical: isVertical) }
        var used = totalCost(lengths, pagerLen: pagerLen)
        for i in kinds.indices {
            let wideLen = widgetOuterLength(kind: kinds[i], size: .wide, iconSize: iconSize, isVertical: isVertical)
            let diff = wideLen - lengths[i]
            if used + diff <= budget {
                sizes[i] = .wide
                lengths[i] = wideLen
                used += diff
            }
        }
        return zip(kinds, zip(sizes, lengths)).map { kind, pair in
            PlannedWidget(kind: kind, size: pair.0, mainAxisLength: pair.1)
        }
    }

    let maxPerSet = widgetsPerSet.limit
    let allCompactLengths = enabled.map {
        widgetOuterLength(kind: $0, size: .compact, iconSize: iconSize, isVertical: isVertical)
    }
    let fitsSingleSetLimit = (maxPerSet == nil) || (enabled.count <= maxPerSet!)
    if fitsSingleSetLimit && totalCost(allCompactLengths, pagerLen: 0) <= remainingLength {
        let singlePage = upgradePage(enabled, budget: remainingLength, pagerLen: 0)
        return WidgetLayoutPlan(pages: [singlePage], activePage: 0, pagerMainAxisLength: 0)
    }

    let pagerLen = widgetPagerOuterLength(pageCount: 2, isVertical: isVertical)
    var rawPages: [[WidgetKind]] = []
    var index = 0
    while index < enabled.count {
        var chunk: [WidgetKind] = [enabled[index]]
        var chunkLengths: [CGFloat] = [allCompactLengths[index]]
        index += 1
        while index < enabled.count {
            if let limit = maxPerSet, chunk.count >= limit {
                break
            }
            let candidateLengths = chunkLengths + [allCompactLengths[index]]
            if totalCost(candidateLengths, pagerLen: pagerLen) <= remainingLength {
                chunk.append(enabled[index])
                chunkLengths = candidateLengths
                index += 1
            } else {
                break
            }
        }
        rawPages.append(chunk)
    }

    let actualPagerLen = widgetPagerOuterLength(pageCount: rawPages.count, isVertical: isVertical)
    let pages = rawPages.map { upgradePage($0, budget: remainingLength, pagerLen: actualPagerLen) }
    let clampedPage = min(max(0, currentPage), max(0, pages.count - 1))
    return WidgetLayoutPlan(pages: pages, activePage: clampedPage, pagerMainAxisLength: actualPagerLen)
}

func stepWidgetPage(current: Int, pageCount: Int, delta: Int) -> Int {
    guard pageCount > 1 else { return 0 }
    return min(max(0, current + delta), pageCount - 1)
}

/// 트랙패드·마우스 휠 스크롤로 위젯 세트를 한 쪽씩 넘긴다(관성 스크롤은 무시).
struct WidgetScrollPager: Equatable, Sendable {
    var accumulatedDelta: CGFloat = 0
    var lockedInCurrentGesture = false
    var lastEventTime: TimeInterval = 0
    let threshold: CGFloat = 22
    let idleResetInterval: TimeInterval = 0.35

    mutating func consume(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isBegan: Bool,
        isEnded: Bool,
        isMomentum: Bool,
        timestamp: TimeInterval
    ) -> Int? {
        if isMomentum { return nil }
        if isBegan || (lastEventTime > 0 && timestamp - lastEventTime > idleResetInterval) {
            accumulatedDelta = 0
            lockedInCurrentGesture = false
        }
        lastEventTime = timestamp
        if isEnded {
            accumulatedDelta = 0
            lockedInCurrentGesture = false
            return nil
        }
        if lockedInCurrentGesture && hasPreciseDeltas {
            return nil
        }
        let dominant = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
        guard dominant != 0 else { return nil }
        if !hasPreciseDeltas {
            return dominant < 0 ? 1 : -1
        }
        accumulatedDelta += dominant
        if abs(accumulatedDelta) >= threshold {
            let step = accumulatedDelta < 0 ? 1 : -1
            accumulatedDelta = 0
            lockedInCurrentGesture = true
            return step
        }
        return nil
    }
}

// MARK: 음악 위젯 판정 (Music · Spotify)

let musicAppBundleID = "com.apple.Music"
let spotifyAppBundleID = "com.spotify.client"

enum MusicPlaybackState: String, Equatable, Sendable {
    case playing
    case paused
    case stopped
}

struct MusicTrackSnapshot: Equatable, Sendable {
    let bundleID: String
    let appName: String
    let title: String
    let artist: String
    let state: MusicPlaybackState
    let updatedAt: TimeInterval
}

enum MusicWidgetDisplay: Equatable, Sendable {
    case track(bundleID: String, appName: String, title: String, artist: String, isPlaying: Bool)
    case permissionNeeded
    case idle
}

/// 앱이 꺼져 있을 때 AppleScript 로 그 앱이 실행되지 않도록 실행 중이고 권한 거부 기록이 없을 때만 허용한다.
func shouldQueryMusicPlayerWithAppleScript(
    widgetEnabled: Bool,
    bundleID: String,
    runningBundleIDs: Set<String>,
    deniedBundleIDs: Set<String>
) -> Bool {
    guard widgetEnabled else { return false }
    guard bundleID == musicAppBundleID || bundleID == spotifyAppBundleID else { return false }
    return runningBundleIDs.contains(bundleID) && !deniedBundleIDs.contains(bundleID)
}

func musicSourceAppName(for bundleID: String) -> String {
    switch bundleID {
    case musicAppBundleID: "Music"
    case spotifyAppBundleID: "Spotify"
    default: bundleID
    }
}

func parseMusicDistributedNotification(
    bundleID: String,
    userInfo: [AnyHashable: Any],
    now: TimeInterval = 0
) -> MusicTrackSnapshot? {
    guard bundleID == musicAppBundleID || bundleID == spotifyAppBundleID else { return nil }
    let rawState = (userInfo["Player State"] as? String)?.lowercased() ?? ""
    let state: MusicPlaybackState
    switch rawState {
    case "playing": state = .playing
    case "paused":  state = .paused
    case "stopped": state = .stopped
    default: return nil
    }
    let title = ((userInfo["Name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let artist = ((userInfo["Artist"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return MusicTrackSnapshot(
        bundleID: bundleID,
        appName: musicSourceAppName(for: bundleID),
        title: title,
        artist: artist,
        state: state,
        updatedAt: now
    )
}

enum MusicAppleScriptParseResult: Equatable, Sendable {
    case snapshot(MusicTrackSnapshot)
    case permissionDenied
    case unavailable
}

func parseMusicAppleScriptResult(
    output: String?,
    errorText: String?,
    bundleID: String,
    now: TimeInterval = 0
) -> MusicAppleScriptParseResult {
    if let err = errorText?.lowercased(),
       err.contains("-1743") || err.contains("not authorized to send apple events") || err.contains("not permitted") {
        return .permissionDenied
    }
    guard let raw = output?.trimmingCharacters(in: .newlines), !raw.isEmpty else {
        return .unavailable
    }
    let parts = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard let stateRaw = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
        return .unavailable
    }
    if stateRaw == "err:-1743" { return .permissionDenied }
    let state: MusicPlaybackState
    switch stateRaw {
    case "playing": state = .playing
    case "paused":  state = .paused
    case "stopped": state = .stopped
    default: return .unavailable
    }
    let title = (parts.count > 1 ? parts[1] : "").trimmingCharacters(in: .whitespacesAndNewlines)
    let artist = (parts.count > 2 ? parts[2] : "").trimmingCharacters(in: .whitespacesAndNewlines)
    return .snapshot(MusicTrackSnapshot(
        bundleID: bundleID,
        appName: musicSourceAppName(for: bundleID),
        title: title,
        artist: artist,
        state: state,
        updatedAt: now
    ))
}

func resolveMusicWidgetDisplay(
    snapshots: [String: MusicTrackSnapshot],
    runningBundleIDs: Set<String>,
    deniedBundleIDs: Set<String>
) -> MusicWidgetDisplay {
    let active = snapshots.values
        .filter { runningBundleIDs.contains($0.bundleID) && $0.state != .stopped && !$0.title.isEmpty }
        .sorted { a, b in
            if (a.state == .playing) != (b.state == .playing) {
                return a.state == .playing
            }
            return a.updatedAt > b.updatedAt
        }
    if let top = active.first {
        return .track(
            bundleID: top.bundleID,
            appName: top.appName,
            title: top.title,
            artist: top.artist,
            isPlaying: top.state == .playing
        )
    }
    let relevantRunning = runningBundleIDs.intersection([musicAppBundleID, spotifyAppBundleID])
    if !relevantRunning.isEmpty && !relevantRunning.intersection(deniedBundleIDs).isEmpty {
        return .permissionNeeded
    }
    return .idle
}

// MARK: 배터리 위젯 판정 (IOPowerSources)

struct BatteryDeviceReading: Equatable, Sendable {
    let name: String
    let percent: Int
}

struct BatteryWidgetDisplay: Equatable, Sendable {
    let hasInternalBattery: Bool
    let percent: Int?
    let isCharging: Bool
    let isOnACPower: Bool
    let statusText: String
    let accessories: [BatteryDeviceReading]
}

func formatDurationMinutes(_ minutes: Int) -> String {
    let h = minutes / 60
    let m = minutes % 60
    if h > 0 && m > 0 { return "\(h)시간 \(m)분" }
    if h > 0 { return "\(h)시간" }
    return "\(m)분"
}

private func powerBool(_ value: Any?) -> Bool {
    if let b = value as? Bool { return b }
    if let n = value as? NSNumber { return n.intValue != 0 }
    return false
}

private func powerInt(_ value: Any?) -> Int? {
    if let i = value as? Int { return i }
    if let n = value as? NSNumber { return n.intValue }
    return nil
}

/// IOPowerSources 사전 목록에서 내장 배터리·남은 시간·연결 기기를 해석한다.
/// 남은 시간을 모르면(`<= 0` 또는 없음) 숫자를 지어내지 않고 상태 문구만 돌려준다.
func parsePowerSourceDescriptions(_ sources: [[String: Any]]) -> BatteryWidgetDisplay {
    var internalPercent: Int?
    var hasInternal = false
    var isCharging = false
    var isOnAC = true
    var statusText = "전원 연결"
    var accessories: [BatteryDeviceReading] = []

    for desc in sources {
        if let present = desc["Is Present"], !powerBool(present) {
            continue
        }
        let type = (desc["Type"] as? String) ?? ""
        let transport = (desc["Transport Type"] as? String) ?? ""
        let curCap = powerInt(desc["Current Capacity"])
        let maxCap = powerInt(desc["Max Capacity"])
        let computedPct: Int? = {
            guard let cur = curCap, let maxC = maxCap, maxC > 0 else { return nil }
            return min(100, max(0, Int((Double(cur) / Double(maxC) * 100.0).rounded())))
        }()

        if type == "InternalBattery" || (transport == "Internal" && !hasInternal && computedPct != nil) {
            hasInternal = true
            internalPercent = computedPct
            let powerState = (desc["Power Source State"] as? String) ?? "AC Power"
            isOnAC = (powerState == "AC Power")
            isCharging = powerBool(desc["Is Charging"])
            let isCharged = powerBool(desc["Is Charged"])
            if isOnAC {
                if isCharged || ((computedPct ?? 0) >= 100 && !isCharging) {
                    statusText = "충전 완료"
                } else if isCharging {
                    if let mins = powerInt(desc["Time to Full Charge"]), mins > 0 {
                        statusText = "완충까지 \(formatDurationMinutes(mins))"
                    } else {
                        statusText = "충전 중"
                    }
                } else {
                    statusText = "전원 연결됨"
                }
            } else {
                if let mins = powerInt(desc["Time to Empty"]), mins > 0 {
                    statusText = "\(formatDurationMinutes(mins)) 남음"
                } else {
                    statusText = "배터리 사용 중"
                }
            }
        } else if let pct = computedPct {
            let rawName = ((desc["Name"] as? String) ?? "기기").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? "기기" : rawName
            accessories.append(BatteryDeviceReading(name: name, percent: pct))
        }
    }

    return BatteryWidgetDisplay(
        hasInternalBattery: hasInternal,
        percent: internalPercent,
        isCharging: isCharging,
        isOnACPower: isOnAC,
        statusText: statusText,
        accessories: accessories
    )
}

// MARK: 다음 일정 위젯 판정 (EventKit)

enum CalendarAccessState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

/// 위젯이 켜져 있고 아직 결정되지 않았으며 이번 실행에서 묻지 않았을 때만 권한을 요청한다.
func shouldRequestCalendarAccess(
    widgetEnabled: Bool,
    accessState: CalendarAccessState,
    alreadyRequestedInSession: Bool
) -> Bool {
    widgetEnabled && accessState == .notDetermined && !alreadyRequestedInSession
}

struct CalendarEventCandidate: Equatable, Sendable {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
}

enum CalendarWidgetDisplay: Equatable, Sendable {
    case event(dayNumber: String, weekday: String, title: String, timeText: String)
    case empty(dayNumber: String, weekday: String)
    case permissionNeeded
}

/// 끝난 일정과 조회 범위 밖 일정을 빼고, 진행 중이거나 가장 먼저 시작하는 시간 지정 일정을 우선 고른다(없으면 오늘 종일 일정).
func selectNextCalendarEvent(
    from candidates: [CalendarEventCandidate],
    now: Date,
    horizonHours: Double = 24
) -> CalendarEventCandidate? {
    let limit = now.addingTimeInterval(max(1, horizonHours) * 3600)
    let valid = candidates.filter { $0.endDate > now && $0.startDate <= limit }
    let timed = valid.filter { !$0.isAllDay }.sorted { a, b in
        if a.startDate != b.startDate { return a.startDate < b.startDate }
        return a.endDate < b.endDate
    }
    if let nextTimed = timed.first { return nextTimed }
    return valid.filter(\.isAllDay).sorted { $0.startDate < $1.startDate }.first
}

func resolveCalendarWidgetDisplay(
    accessState: CalendarAccessState,
    candidates: [CalendarEventCandidate],
    now: Date,
    calendar: Calendar = .current,
    locale: Locale = Locale(identifier: "ko_KR")
) -> CalendarWidgetDisplay {
    guard accessState == .authorized else {
        return .permissionNeeded
    }
    let dayFmt = DateFormatter()
    dayFmt.calendar = calendar
    dayFmt.timeZone = calendar.timeZone
    dayFmt.locale = locale
    dayFmt.dateFormat = "d"

    let weekFmt = DateFormatter()
    weekFmt.calendar = calendar
    weekFmt.timeZone = calendar.timeZone
    weekFmt.locale = locale
    weekFmt.dateFormat = "E"

    guard let chosen = selectNextCalendarEvent(from: candidates, now: now) else {
        return .empty(dayNumber: dayFmt.string(from: now), weekday: weekFmt.string(from: now))
    }

    let badgeDate = chosen.startDate > now ? chosen.startDate : now
    let cleanTitle = chosen.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let displayTitle = cleanTitle.isEmpty ? "(제목 없음)" : cleanTitle

    let hmFmt = DateFormatter()
    hmFmt.calendar = calendar
    hmFmt.timeZone = calendar.timeZone
    hmFmt.locale = locale
    hmFmt.dateFormat = "HH:mm"

    let timeText: String
    if chosen.isAllDay {
        timeText = calendar.isDate(chosen.startDate, inSameDayAs: now) ? "오늘 종일" : "종일"
    } else if chosen.startDate <= now {
        timeText = "진행 중 · ~\(hmFmt.string(from: chosen.endDate))"
    } else {
        let diffMinutes = Int(ceil(chosen.startDate.timeIntervalSince(now) / 60.0))
        if diffMinutes > 0 && diffMinutes <= 60 {
            timeText = "\(hmFmt.string(from: chosen.startDate)) · \(diffMinutes)분 뒤"
        } else if calendar.isDate(chosen.startDate, inSameDayAs: now) {
            timeText = "\(hmFmt.string(from: chosen.startDate))–\(hmFmt.string(from: chosen.endDate))"
        } else {
            timeText = "내일 \(hmFmt.string(from: chosen.startDate))"
        }
    }

    return .event(
        dayNumber: dayFmt.string(from: badgeDate),
        weekday: weekFmt.string(from: badgeDate),
        title: displayTitle,
        timeText: timeText
    )
}

// MARK: 시계 위젯 판정

struct ClockWidgetDisplay: Equatable, Sendable {
    let timeText: String
    let dateText: String
    let secondsText: String?

    init(timeText: String, dateText: String, secondsText: String? = nil) {
        self.timeText = timeText
        self.dateText = dateText
        self.secondsText = secondsText
    }
}

func formatClockWidget(
    now: Date,
    size: WidgetDisplaySize,
    isVertical: Bool = false,
    calendar: Calendar = .current,
    locale: Locale = Locale(identifier: "ko_KR")
) -> ClockWidgetDisplay {
    let timeFmt = DateFormatter()
    timeFmt.calendar = calendar
    timeFmt.timeZone = calendar.timeZone
    timeFmt.locale = locale

    let dateFmt = DateFormatter()
    dateFmt.calendar = calendar
    dateFmt.timeZone = calendar.timeZone
    dateFmt.locale = locale

    if isVertical {
        timeFmt.dateFormat = "HH:mm"
        if size == .wide {
            let secFmt = DateFormatter()
            secFmt.calendar = calendar
            secFmt.timeZone = calendar.timeZone
            secFmt.locale = locale
            secFmt.dateFormat = ":ss"
            dateFmt.dateFormat = "M/d E"
            return ClockWidgetDisplay(
                timeText: timeFmt.string(from: now),
                dateText: dateFmt.string(from: now),
                secondsText: secFmt.string(from: now)
            )
        } else {
            dateFmt.dateFormat = "M/d"
            return ClockWidgetDisplay(
                timeText: timeFmt.string(from: now),
                dateText: dateFmt.string(from: now)
            )
        }
    }

    timeFmt.dateFormat = (size == .wide) ? "HH:mm:ss" : "HH:mm"
    dateFmt.dateFormat = (size == .wide) ? "M월 d일 EEEE" : "M월 d일 (E)"
    return ClockWidgetDisplay(
        timeText: timeFmt.string(from: now),
        dateText: dateFmt.string(from: now)
    )
}

// MARK: 설정 창 상태 스냅샷 (우클릭 메뉴와 표시·안전 조건 일치)

enum ClaudeDirectUsageUI {
    static let providerID = "claude"
    static let unofficialSuffix = "(비공식)"
    static let defaultRowLabel = "Claude (비공식)"
    static let alertTitle = "Claude 사용량 직접 조회(비공식)를 켜시겠습니까?"
    static let warningMessage = "Anthropic 문서에 없는 주소에 이 Mac 의 Claude 로그인 토큰으로 요청합니다. 언제든 막히거나 바뀔 수 있습니다."
    static let confirmButtonTitle = "켜기"
    static let cancelButtonTitle = "취소"

    static func rowLabel(base: String = "Claude") -> String {
        base.hasSuffix(unofficialSuffix) ? base : "\(base) \(unofficialSuffix)"
    }
}

struct SettingsProviderRow: Equatable, Sendable {
    let id: String
    let label: String
    let isVisible: Bool
}

enum SettingsProviderToggleAction: Equatable, Sendable {
    case setProviderHidden(id: String, shouldHide: Bool)
    case confirmEnableClaudeDirectUsage
    case setClaudeDirectUsage(Bool)
}

private func hasClaudeFromUsageCommand(usageCommand: [String], discovered: [Provider]) -> Bool {
    !usageCommand.isEmpty && discovered.contains { $0.provider == ClaudeDirectUsageUI.providerID }
}

/// 발견된 공급자와 hiddenProviders 에만 적힌 공급자를 합치고 Claude 행을 항상 포함해 설정 창의 공급자 토글 행을 만든다.
func settingsProviderRows(
    discovered: [Provider],
    hidden: [String],
    usageCommand: [String] = [],
    claudeDirectUsageEnabled: Bool = false
) -> [SettingsProviderRow] {
    let hiddenSet = Set(hidden)
    let hasClaudeInDiscovered = discovered.contains { $0.provider == ClaudeDirectUsageUI.providerID }
    let claudeFromUsageCommand = hasClaudeFromUsageCommand(usageCommand: usageCommand, discovered: discovered)
    var seen: Set<String> = []
    var rows: [SettingsProviderRow] = []
    if !hasClaudeInDiscovered {
        seen.insert(ClaudeDirectUsageUI.providerID)
        rows.append(SettingsProviderRow(
            id: ClaudeDirectUsageUI.providerID,
            label: ClaudeDirectUsageUI.defaultRowLabel,
            isVisible: claudeDirectUsageEnabled
        ))
    }
    for p in discovered where seen.insert(p.provider).inserted {
        if p.provider == ClaudeDirectUsageUI.providerID {
            let visible = claudeFromUsageCommand ? !hiddenSet.contains(p.provider) : claudeDirectUsageEnabled
            rows.append(SettingsProviderRow(
                id: p.provider,
                label: ClaudeDirectUsageUI.rowLabel(base: p.label),
                isVisible: visible
            ))
        } else {
            rows.append(SettingsProviderRow(id: p.provider, label: p.label, isVisible: !hiddenSet.contains(p.provider)))
        }
    }
    for rawID in hidden where seen.insert(rawID).inserted {
        rows.append(SettingsProviderRow(id: rawID, label: rawID, isVisible: false))
    }
    return rows
}

func resolveSettingsProviderToggle(
    id: String,
    isChecked: Bool,
    usageCommand: [String],
    discoveredProviders: [Provider]
) -> SettingsProviderToggleAction {
    if id == ClaudeDirectUsageUI.providerID
        && !hasClaudeFromUsageCommand(usageCommand: usageCommand, discovered: discoveredProviders) {
        return isChecked ? .confirmEnableClaudeDirectUsage : .setClaudeDirectUsage(false)
    }
    return .setProviderHidden(id: id, shouldHide: !isChecked)
}

@discardableResult
func applyClaudeDirectUsageConfirmation(confirmed: Bool, onConfirm: () throws -> Void) rethrows -> Bool {
    guard confirmed else { return false }
    try onConfirm()
    return true
}

struct SettingsWindowSnapshot: Equatable, Sendable {
    let configError: String?
    let isConfigEditable: Bool
    let iconSize: Int
    let transparencyPercent: Int
    let position: DockPosition
    let hideModeTitle: String
    let hideMode: DockHideMode
    let hideModeDescription: String
    let magnification: Bool
    let resourceStyle: ResourceStyle
    let isResourceStyleEditable: Bool
    let isAccessibilityTrusted: Bool
    let accessibilityStatusText: String
    let accessibilityAllowButtonTitle: String
    let isAccessibilityAllowButtonEnabled: Bool
    let accessibilityDetailText: String?
    let startAtLoginTitle: String
    let startAtLoginChecked: Bool
    let startAtLoginEnabled: Bool
    let replaceSystemDockChecked: Bool
    let replaceSystemDockEnabled: Bool
    let widgets: [WidgetItem]
    let widgetsPerSet: WidgetsPerSet
    let stacks: [FolderStack]
    let providerRows: [SettingsProviderRow]
}

func buildSettingsWindowSnapshot(
    config: Config,
    configError: String?,
    resourceStyle: ResourceStyle,
    resourceStyleOverriddenByEnv: Bool,
    canManageStartAtLogin: Bool,
    startAtLoginStatus: StartAtLoginStatus,
    startAtLoginLastError: String?,
    discoveredProviders: [Provider],
    accessibilityTrusted: Bool = false
) -> SettingsWindowSnapshot {
    let editable = (configError == nil)
    let login = startAtLoginMenuDisplay(
        canManage: canManageStartAtLogin,
        status: startAtLoginStatus,
        lastError: startAtLoginLastError,
        configError: configError
    )
    return SettingsWindowSnapshot(
        configError: configError,
        isConfigEditable: editable,
        iconSize: Int(config.appearance.iconSize.rounded()),
        transparencyPercent: Int(Appearance.transparencyPercent(fromOpacity: config.appearance.opacity).rounded()),
        position: config.appearance.position,
        hideModeTitle: DockHideMode.settingTitle,
        hideMode: config.appearance.hideMode,
        hideModeDescription: config.appearance.hideMode.modeDescription,
        magnification: config.appearance.magnification,
        resourceStyle: resourceStyle,
        isResourceStyleEditable: !resourceStyleOverriddenByEnv,
        isAccessibilityTrusted: accessibilityTrusted,
        accessibilityStatusText: accessibilityTrusted ? AccessibilityPermissionUI.trustedStatus : AccessibilityPermissionUI.untrustedStatus,
        accessibilityAllowButtonTitle: AccessibilityPermissionUI.allowButtonTitle,
        isAccessibilityAllowButtonEnabled: !accessibilityTrusted,
        accessibilityDetailText: accessibilityTrusted ? nil : AccessibilityPermissionUI.untrustedDescription,
        startAtLoginTitle: login.title,
        startAtLoginChecked: login.checked,
        startAtLoginEnabled: login.enabled,
        replaceSystemDockChecked: config.replaceSystemDock,
        replaceSystemDockEnabled: editable,
        widgets: normalizeWidgetItems(config.widgets),
        widgetsPerSet: config.widgetsPerSet,
        stacks: config.stacks,
        providerRows: settingsProviderRows(
            discovered: discoveredProviders,
            hidden: config.hiddenProviders,
            usageCommand: config.usageCommand,
            claudeDirectUsageEnabled: config.claudeDirectUsageEnabled
        )
    )
}
