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

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try c.decodeIfPresent([Block].self, forKey: .blocks) ?? blocks
        usageCommand = try c.decodeIfPresent([String].self, forKey: .usageCommand) ?? usageCommand
        icons = try c.decodeIfPresent([String: String].self, forKey: .icons) ?? icons
        replaceSystemDock = try c.decodeIfPresent(Bool.self, forKey: .replaceSystemDock) ?? replaceSystemDock
        hiddenProviders = try c.decodeIfPresent([String].self, forKey: .hiddenProviders) ?? hiddenProviders
    }

    func save(to url: URL) throws {
        let encoded = try JSONEncoder().encode(self)
        var merged = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard var existing = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                throw Failure("설정 파일 최상위가 JSON 객체가 아닙니다.")
            }
            for (key, value) in merged { existing[key] = value }
            merged = existing
        }
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// 파일이 없으면 기본값으로 만든다. 읽을 수 없는 파일은 덮어쓰지 않고 오류를 낸다.
    static func load(from url: URL) throws -> Config {
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        }
        let defaults = Config()
        try defaults.save(to: url)
        return defaults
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

/// 설정 순서대로 그릴 블록. 빈 블록은 뺀다. running 은 어느 apps 블록에도 없는 앱만 담고,
/// running·usage·trash 는 처음 것만 쓴다. 그릴 것이 없거나 needsUsage 면 안내를 보일 usage 를 붙이고,
/// trash 는 설정에 없어도 항상 맨 오른쪽에 붙인다.
func blocksToShow(_ blocks: [Block], running: [String], installed: (String) -> Bool, needsUsage: Bool = false) -> [ShownBlock] {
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
            if !apps.isEmpty { shown.append(ShownBlock(type: .apps, title: title.isEmpty ? nil : title, apps: apps, blockIndex: index)) }
        case .running:
            let apps = entries(running.filter { !pinned.contains($0) })
            if !apps.isEmpty && !shown.contains(where: { $0.type == .running }) { shown.append(ShownBlock(type: .running, apps: apps)) }
        case .usage:
            if !shown.contains(where: { $0.type == .usage }) { shown.append(ShownBlock(type: .usage)) }
        case .trash:
            if !shown.contains(where: { $0.type == .trash }) { shown.append(ShownBlock(type: .trash)) }
        }
    }
    if (needsUsage || shown.isEmpty) && !shown.contains(where: { $0.type == .usage }) { shown.append(ShownBlock(type: .usage)) }
    if !shown.contains(where: { $0.type == .trash }) { shown.append(ShownBlock(type: .trash)) }
    return shown
}

// MARK: 아이콘 편집·끌기 판정

let unremovableApps: Set<String> = ["com.apple.finder"]

func canPinApp(_ id: String) -> Bool { !id.isEmpty && !id.hasPrefix("pid:") }
func canRemovePinnedApp(_ id: String) -> Bool { !unremovableApps.contains(id) }

/// 고정 앱을 지정한 apps 블록·위치로 옮기거나 새로 고정한다. 중복은 만들지 않는다.
func movePinnedApp(_ id: String, in blocks: [Block], toBlock targetBlock: Int, at targetIndex: Int) -> [Block] {
    guard canPinApp(id), blocks.indices.contains(targetBlock), blocks[targetBlock].type == .apps else { return blocks }
    var next = blocks
    for i in next.indices where next[i].type == .apps {
        next[i].apps?.removeAll { $0 == id }
    }
    var apps = next[targetBlock].apps ?? []
    let clamped = min(max(0, targetIndex), apps.count)
    apps.insert(id, at: clamped)
    next[targetBlock].apps = apps
    return next
}

/// 앱을 고정한다. 이미 어느 apps 블록에 있으면 중복 추가하지 않고, 위치가 지정된 경우에만 옮긴다.
func pinApp(_ id: String, into blocks: [Block], blockIndex: Int? = nil, at insertIndex: Int? = nil) -> [Block] {
    guard canPinApp(id) else { return blocks }
    let alreadyPinned = blocks.contains { $0.type == .apps && ($0.apps ?? []).contains(id) }
    if alreadyPinned {
        if let target = blockIndex {
            let fallback = blocks.indices.contains(target) ? (blocks[target].apps?.count ?? 0) : 0
            return movePinnedApp(id, in: blocks, toBlock: target, at: insertIndex ?? fallback)
        }
        return blocks
    }
    if let target = blockIndex, blocks.indices.contains(target), blocks[target].type == .apps {
        let count = blocks[target].apps?.count ?? 0
        return movePinnedApp(id, in: blocks, toBlock: target, at: insertIndex ?? count)
    }
    if let firstApps = blocks.firstIndex(where: { $0.type == .apps }) {
        let count = blocks[firstApps].apps?.count ?? 0
        return movePinnedApp(id, in: blocks, toBlock: firstApps, at: insertIndex ?? count)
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
    case move(blockIndex: Int, index: Int)
    case remove
    case cancel
}

struct AppsBlockDropArea: Equatable {
    let blockIndex: Int
    let frame: CGRect
    let iconMidXs: [CGFloat]
}

/// 클릭과 끌기를 구분하는 이동 거리 문턱.
func isDragStart(from start: CGPoint, to current: CGPoint, threshold: CGFloat = 6) -> Bool {
    hypot(current.x - start.x, current.y - start.y) >= threshold
}

/// 끌기 끝 지점(화면 좌표)으로 이동·삭제·취소를 판정한다.
func classifyDrop(point: CGPoint, barFrame: CGRect, appsBlocks: [AppsBlockDropArea],
                  removable: Bool, removeThreshold: CGFloat = 60) -> DockDropResult {
    for block in appsBlocks where block.frame.insetBy(dx: -10, dy: -18).contains(point) {
        let index = block.iconMidXs.filter { $0 < point.x }.count
        return .move(blockIndex: block.blockIndex, index: index)
    }
    if removable && point.y > barFrame.maxY + removeThreshold {
        return .remove
    }
    return .cancel
}

// MARK: 배치

struct SystemDock {
    var atBottom = true
    var autohide = false
    var tileSize: CGFloat = 64
}

/// 원래 Dock 위, 가로 가운데. 대체 모드에서는 화면 맨 아래(원래 Dock 자리)에 놓는다.
/// 자동으로 숨는 Dock 은 visibleFrame 에 안 잡히므로 나타날 자리를 비워 둔다.
func barOrigin(size: CGSize, screen: CGRect, visible: CGRect, dock: SystemDock, replaceSystemDock: Bool = false) -> CGPoint {
    if replaceSystemDock {
        return CGPoint(x: screen.midX - size.width / 2, y: screen.minY + 8)
    }
    var reserved = visible.minY - screen.minY
    if dock.atBottom && dock.autohide { reserved = max(reserved, dock.tileSize + 24) }
    return CGPoint(x: visible.midX - size.width / 2, y: screen.minY + reserved + 8)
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

/// 설정과 복구 파일 유무로 지금 원래 Dock 에 할 일을 정한다.
func dockSyncAction(replaceSystemDock: Bool, hasRestoreFile: Bool) -> DockSyncAction {
    if replaceSystemDock { return .hide }
    return hasRestoreFile ? .restore : .none
}

/// 숨길 때 저장할 값과 실행할 명령. 복구 파일이 이미 있으면 덮어쓰지 않고, 이미 숨김 상태면 다시 띄우지 않는다.
func dockHidePlan(current: DockDefaults, hasRestoreFile: Bool) -> DockHidePlan {
    let alreadyHidden = current.autohide == true && current.autohideDelay == 1000
    let commands: [[String]] = hasRestoreFile && alreadyHidden ? [] : [
        ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
        ["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "1000"],
        ["/usr/bin/killall", "Dock"],
    ]
    return DockHidePlan(snapshotToSave: hasRestoreFile ? nil : current, commands: commands)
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

/// 복구 파일을 만든다. 이미 있으면 덮어쓰지 않는다(원래 값을 잃지 않게).
@discardableResult
func saveDockRestore(_ snapshot: DockDefaults, to url: URL) throws -> Bool {
    if FileManager.default.fileExists(atPath: url.path) { return false }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
        try encoder.encode(snapshot).write(to: url, options: .withoutOverwriting)
        return true
    } catch CocoaError.fileWriteFileExists {
        return false
    }
}

func loadDockRestore(from url: URL) throws -> DockDefaults {
    try JSONDecoder().decode(DockDefaults.self, from: Data(contentsOf: url))
}

/// 기본 크기로 놓았을 때 화면을 넘는 폭(overflow)을 아이콘 수로 나눠 줄인다.
// ponytail: 24pt 까지만 줄인다. 그래도 넘칠 만큼 앱이 많으면 양끝이 잘린다 — 필요해지면 스크롤.
func iconSize(count: Int, overflow: CGFloat) -> CGFloat {
    max(24, 44 - (max(0, overflow) / CGFloat(max(count, 1))).rounded(.up))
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

/// 공급자 표시 여부를 뒤집은 hiddenProviders 를 돌려준다. 목록에 없는 기존 id 는 지우지 않는다.
func togglingHiddenProvider(_ id: String, in hidden: [String]) -> [String] {
    hidden.contains(id) ? hidden.filter { $0 != id } : hidden + [id]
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
