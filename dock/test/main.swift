import Foundation

var failures = 0
var checks = 0
@MainActor func check(_ name: String, _ ok: Bool) {
    checks += 1
    if !ok { failures += 1; print("실패: \(name)") }
}
func message(_ body: () throws -> Void) -> String? {
    do { try body(); return nil } catch { return error.localizedDescription }
}
func parse(_ json: String) throws -> [Provider] { try parseUsage(Data(json.utf8)).providers }

// 블록 선택
func show(_ blocks: [Block], _ running: [String], needsUsage: Bool = false) -> [ShownBlock] {
    blocksToShow(blocks, running: running, installed: { $0 != "missing" }, needsUsage: needsUsage)
}
let work = Block(type: .apps, title: " 일 ", apps: ["a", "b", "a", "missing"])
let play = Block(type: .apps, title: "", apps: ["c"])
check("설정 순서, apps 여러 개, 이름표, 중복·미설치 제외, running 은 나머지만, trash 자동 추가",
      show([Block(type: .usage), work, Block(type: .running), play], ["c", "d", "b", "d"]) == [
    ShownBlock(type: .usage),
    ShownBlock(type: .apps, title: "일", apps: [AppEntry(id: "a", running: false), AppEntry(id: "b", running: true)]),
    ShownBlock(type: .running, apps: [AppEntry(id: "d", running: true)]),
    ShownBlock(type: .apps, apps: [AppEntry(id: "c", running: true)]),
    ShownBlock(type: .trash),
])
check("빈 블록은 안 그림", show([Block(type: .apps, title: "빈"), Block(type: .apps, apps: ["missing"]), play, Block(type: .running)], ["c"]).map(\.type) == [.apps, .trash])
check("running·usage·trash 는 하나씩", show([Block(type: .running), Block(type: .usage), Block(type: .trash), Block(type: .running), Block(type: .usage), Block(type: .trash)], ["a"]).map(\.type) == [.running, .usage, .trash])
check("기본 배치에 trash 가 맨 오른쪽에 포함됨", Config().blocks.last?.type == .trash)
check("trash 배치: 없으면 맨 오른쪽, 있으면 지정 자리, 두 번 적히면 처음 자리만",
      show([play, Block(type: .usage)], []).map(\.type) == [.apps, .usage, .trash]
      && show([Block(type: .trash), play, Block(type: .usage)], []).map(\.type) == [.trash, .apps, .usage]
      && show([play, Block(type: .trash), Block(type: .usage), Block(type: .trash)], []).map(\.type) == [.apps, .trash, .usage])
check("그릴 것이 없으면 usage 와 trash", show([], []).map(\.type) == [.usage, .trash])
check("설정 오류 안내 자리", show([play], [], needsUsage: true).map(\.type) == [.apps, .usage, .trash]
    && show([Block(type: .usage)], [], needsUsage: true).map(\.type) == [.usage, .trash])

// 배치
let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
let bar = CGSize(width: 400, height: 60)
check("Dock 표시 중이면 그 위", barOrigin(size: bar, screen: screen, visible: CGRect(x: 0, y: 70, width: 1000, height: 700),
                                 dock: SystemDock()) == CGPoint(x: 300, y: 78))
check("자동 숨김 아래 Dock 자리 비움", barOrigin(size: bar, screen: screen, visible: screen,
                                    dock: SystemDock(autohide: true, tileSize: 50)) == CGPoint(x: 300, y: 82))
check("오른쪽 Dock 이면 바닥", barOrigin(size: bar, screen: screen, visible: screen,
                                dock: SystemDock(atBottom: false, autohide: true)) == CGPoint(x: 300, y: 8))
check("대체 모드는 원래 Dock 자리에 배치", barOrigin(size: bar, screen: screen, visible: CGRect(x: 0, y: 70, width: 920, height: 700),
                                    dock: SystemDock(atBottom: true, autohide: true, tileSize: 64), replaceSystemDock: true) == CGPoint(x: 300, y: 8))
check("아이콘 크기 한계", iconSize(count: 0, overflow: -5) == 44 && iconSize(count: 20, overflow: 101) == 38
    && iconSize(count: 10, overflow: 5000) == 24)

// 원래 Dock 숨기기·복구
let expectedHideCommands = [
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "1000"],
    ["/usr/bin/killall", "Dock"],
]
for original in [
    DockDefaults(autohide: false, autohideDelay: nil),
    DockDefaults(autohide: true, autohideDelay: 0.2),
    DockDefaults(autohide: nil, autohideDelay: nil),
    DockDefaults(autohide: nil, autohideDelay: 0.0),
] {
    let plan = dockHidePlan(current: original, hasRestoreFile: false)
    check("숨기기 계획: 원래 값 저장 + 숨김 명령", plan.snapshotToSave == original && plan.commands == expectedHideCommands)
}
let keepPlan = dockHidePlan(current: DockDefaults(autohide: true, autohideDelay: 1000), hasRestoreFile: true)
check("복구 파일이 있고 이미 숨김 상태면 덮어쓰지 않고 유지", keepPlan.snapshotToSave == nil && keepPlan.commands.isEmpty)
let reapplyPlan = dockHidePlan(current: DockDefaults(autohide: false, autohideDelay: nil), hasRestoreFile: true)
check("복구 파일이 있으면 덮어쓰지 않고 숨김만 다시 적용", reapplyPlan.snapshotToSave == nil && reapplyPlan.commands == expectedHideCommands)

check("복구 명령: false + 없음", dockRestoreCommands(for: DockDefaults(autohide: false, autohideDelay: nil)) == [
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "false"],
    ["/usr/bin/defaults", "delete", "com.apple.dock", "autohide-delay"],
    ["/usr/bin/killall", "Dock"],
])
check("복구 명령: true + 값 있음", dockRestoreCommands(for: DockDefaults(autohide: true, autohideDelay: 0.25)) == [
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.25"],
    ["/usr/bin/killall", "Dock"],
])
check("복구 명령: 둘 다 없음", dockRestoreCommands(for: DockDefaults(autohide: nil, autohideDelay: nil)) == [
    ["/usr/bin/defaults", "delete", "com.apple.dock", "autohide"],
    ["/usr/bin/defaults", "delete", "com.apple.dock", "autohide-delay"],
    ["/usr/bin/killall", "Dock"],
])
check("복구 명령: autohide 없음 + delay 0", dockRestoreCommands(for: DockDefaults(autohide: nil, autohideDelay: 0.0)) == [
    ["/usr/bin/defaults", "delete", "com.apple.dock", "autohide"],
    ["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.0"],
    ["/usr/bin/killall", "Dock"],
])

check("시작 시 정리 판정",
      dockSyncAction(replaceSystemDock: false, hasRestoreFile: false) == .none
      && dockSyncAction(replaceSystemDock: false, hasRestoreFile: true) == .restore
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: false) == .hide
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: true) == .hide)

// 사용량 해석
let sample = try parse("""
[{"provider":"a","label":"A","available":true,"session":null,"weekly":{"leftPct":96,"resetsAt":1798966800000},"tokens":{"today":66170118,"last30d":8763291367},"extra":{"x":[1]}},
 {"provider":"b","label":"B","available":true,"session":{"leftPct":0,"resetsAt":null},"tokens":null},
 {"provider":"c","label":"C","available":true},
 {"provider":"d","label":"D","available":false,"weekly":{"leftPct":50}},
 {"label":"형식 틀림"}]
""")
check("숨김·불량 항목 제외", sample.map(\.provider) == ["a", "b", "c"])
check("주간만", sample[0].meters.map(\.name) == ["주간"] && sample[0].meters[0].leftPct == 96)
check("진짜 0 은 0", sample[1].meters.map(\.leftPct) == [0])
check("없는 값은 0 이 아니라 없음", sample[2].meters.isEmpty)
check("범위 밖 % 는 자름", try parse(#"[{"provider":"a","label":"A","available":true,"session":{"leftPct":140},"weekly":{"leftPct":-3}}]"#)[0].meters.map(\.leftPct) == [100, 0])
check("빈 배열은 성공", try parse("[]").isEmpty)
check("배열이 아니면 실패", message { _ = try parse("{}") } != nil && message { _ = try parse("") } != nil)
check("읽지 못한 항목 수: 숨긴 공급자는 안 셈", try parseUsage(Data(#"[{"provider":"a","label":"A","available":true},{"label":"B"},3,{"provider":"d","label":"D","available":false}]"#.utf8)).broken == 2
    && parseUsage(Data("[]".utf8)).broken == 0)
check("쓸 항목이 없으면 실패", message { _ = try parse("[1,2]") } != nil)

// 사용량 명령을 띄울지
func runs(_ command: [String] = ["/bin/x"], running: Bool = false, configBroken: Bool = false, shown: [Block.Kind] = [.apps, .usage]) -> Bool {
    shouldRunUsage(command: command, running: running, configBroken: configBroken, shown: shown.map { ShownBlock(type: $0) })
}
check("평소에는 실행", runs())
check("실행 중이면 건너뜀", !runs(running: true))
check("설정 오류·usage 블록 없음·명령 없음이면 실행 안 함", !runs(configBroken: true) && !runs(shown: [.apps]) && !runs([]))

// 공급자 걸러내기 (hiddenProviders)
let allProviders = ["claude", "codex", "gemini"].map {
    Provider(provider: $0, label: $0.capitalized, available: true, session: nil, weekly: nil, tokens: nil)
}
check("끈 공급자 제외, 새 공급자는 기본 표시", visibleProviders(allProviders, hidden: ["codex"]).map(\.provider) == ["claude", "gemini"])
check("옛 설정(빈 hidden)은 전부 표시", visibleProviders(allProviders, hidden: []).map(\.provider) == ["claude", "codex", "gemini"])
check("전부 끄면 빈 목록 + 작은 안내",
      visibleProviders(allProviders, hidden: ["claude", "codex", "gemini"]).isEmpty
      && usageNotice(configBroken: false, commandEmpty: false, totalProviders: 3, visibleProviders: 0, updated: true, failed: false) == "표시할 에이전트 없음"
      && usageNotice(configBroken: false, commandEmpty: false, totalProviders: 3, visibleProviders: 1, updated: true, failed: false) == nil)
check("토글 시 목록에 없는 기존 id 유지",
      togglingHiddenProvider("codex", in: ["stale"]) == ["stale", "codex"]
      && togglingHiddenProvider("codex", in: ["stale", "codex"]) == ["stale"])

// 공급자 아이콘
func icon(_ id: String, _ label: String = "x", icons: [String: String] = [:], installed: Bool = true) -> IconSource {
    iconSource(for: Provider(provider: id, label: label, available: true, session: nil, weekly: nil, tokens: nil),
               icons: icons, badgeColors: 4, readable: { $0 == "/ok.png" }, installed: { _ in installed })
}
check("아이콘 1순위 설정 파일", icon("claude", icons: ["claude": "/ok.png"]) == .file("/ok.png"))
check("못 읽는 파일이면 설치된 앱", icon("claude", icons: ["claude": "/bad.png"]) == .app("com.anthropic.claudefordesktop"))
check("앱이 없거나 모르는 공급자는 글자 배지", icon("ab", " grok") == .badge(letter: "G", color: (97 + 98) % 4)
    && icon("claude", "", installed: false) == .badge(letter: "?", color: 2))

// 표기
check("퍼센트", percentText(nil) == "—" && percentText(0) == "0%" && percentText(0.4) == "1% 미만" && percentText(99.9) == "99%")
check("토큰", [nil, 0, 9999, 66170118, 8763291367].map(tokenText) == ["—", "0", "9999", "6617만", "87.6억"])
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let day = Date(timeIntervalSince1970: 1_798_416_000)  // 2026-12-28 00:00 UTC
check("시각", timeText(nil) == "—" && timeText(day.addingTimeInterval(3600), now: day, calendar: utc) == "01:00"
    && timeText(day.addingTimeInterval(86400), now: day, calendar: utc) == "12월 29일 (화) 00:00")

// 설정
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dock-test-\(UUID().uuidString)")
let file = folder.appendingPathComponent("DockLab/config.json")
check("없으면 기본값으로 만듦", try Config.load(from: file) == Config() && FileManager.default.fileExists(atPath: file.path))
check("만든 파일을 다시 읽음", try Config.load(from: file) == Config())
try Data(#"{"usageCommand":["/bin/x","--json"],"icons":{"a":"/a.png"},"unknown":1}"#.utf8).write(to: file)
let partial = try Config.load(from: file)
check("빠진 키는 기본값", partial.blocks == Config().blocks && partial.usageCommand == ["/bin/x", "--json"] && partial.icons == ["a": "/a.png"]
    && partial.replaceSystemDock == false && partial.hiddenProviders.isEmpty)
try Data(#"{"blocks":"#.utf8).write(to: file)
check("깨진 파일은 오류, 덮어쓰지 않음", try message { _ = try Config.load(from: file) } != nil
    && Data(contentsOf: file) == Data(#"{"blocks":"#.utf8))
try Data(#"{"blocks":[{"type":"usage"},{"type":"apps","title":"일","apps":["a"],"color":1},{"type":"running"},{"type":"trash"}],"replaceSystemDock":true,"hiddenProviders":["codex","old"]}"#.utf8).write(to: file)
let loadedRich = try Config.load(from: file)
check("blocks·replaceSystemDock·hiddenProviders 해석", loadedRich.blocks == [Block(type: .usage), Block(type: .apps, title: "일", apps: ["a"]), Block(type: .running), Block(type: .trash)]
    && loadedRich.replaceSystemDock == true && loadedRich.hiddenProviders == ["codex", "old"])
var toggled = Config()
toggled.replaceSystemDock = true
toggled.hiddenProviders = ["gemini"]
try toggled.save(to: file)
let reloadedToggled = try Config.load(from: file)
check("설정 저장 뒤 다시 읽기", reloadedToggled.replaceSystemDock == true && reloadedToggled.hiddenProviders == ["gemini"])
let restoreFile = folder.appendingPathComponent("DockLab/dock-restore.json")
let firstSaved = DockDefaults(autohide: false, autohideDelay: nil)
check("복구 파일 첫 저장", try saveDockRestore(firstSaved, to: restoreFile) == true && loadDockRestore(from: restoreFile) == firstSaved)
check("복구 파일이 이미 있으면 덮어쓰지 않음", try saveDockRestore(DockDefaults(autohide: true, autohideDelay: 1000), to: restoreFile) == false
    && loadDockRestore(from: restoreFile) == firstSaved)
try Data(#"{"blocks":[{"type":"clock"}]}"#.utf8).write(to: file)
check("모르는 블록 종류는 오류", message { _ = try Config.load(from: file) } != nil)
try FileManager.default.removeItem(at: folder)

// 명령 실행
check("셸을 거치지 않음", try runCommand(["/bin/echo", "$HOME;", "a b"]) == Data("$HOME; a b\n".utf8))
check("큰 출력", try runCommand(["/usr/bin/seq", "200000"]).count > 1_000_000)
check("상대 경로 거부", message { _ = try runCommand(["echo"]) }?.contains("절대경로") == true)
check("없는 파일", message { _ = try runCommand(["/no/such"]) }?.contains("실행하지 못했습니다") == true)
check("실패 코드", message { _ = try runCommand(["/usr/bin/false"]) }?.contains("코드 1") == true)
let start = Date()
check("시간 제한", message { _ = try runCommand(["/bin/sleep", "20"], timeout: 0.3) }?.contains("끝나지 않았습니다") == true)
check("TERM 을 무시해도 끝냄", message { _ = try runCommand(["/bin/sh", "-c", "trap '' TERM; while :; do :; done"], timeout: 0.3) } != nil
    && Date().timeIntervalSince(start) < 5)

print("\(checks)개 검사, 실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
