import AppKit
import Foundation

let isolatedTestBackupRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dock-test-backups-\(UUID().uuidString)")
setenv("SNIKT_BACKUP_DIR", isolatedTestBackupRoot.path, 1)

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
let play = Block(type: .apps, title: "", apps: ["c", "b"])
check("설정 순서, apps 여러 개면 첫 apps 자리·제목으로 병합, 중복·미설치 제외, running 은 나머지만, 별도 trash 블록 없음",
      show([Block(type: .usage), work, Block(type: .running), play], ["c", "d", "b", "d"]) == [
    ShownBlock(type: .usage),
    ShownBlock(type: .apps, title: "일", apps: [
        AppEntry(id: "a", running: false),
        AppEntry(id: "b", running: true),
        AppEntry(id: "c", running: true),
    ], blockIndex: 1),
    ShownBlock(type: .running, apps: [AppEntry(id: "d", running: true)]),
])
check("빈 running 은 안 그리고, apps 는 서랍·휴지통을 담으므로 비어도 단일 판으로 항상 표시",
      show([Block(type: .apps, title: "빈"), Block(type: .apps, apps: ["missing"]), play, Block(type: .running)], ["c"]).map(\.type) == [.apps]
      && show([Block(type: .apps, title: "빈"), Block(type: .running)], []) == [ShownBlock(type: .apps, title: "빈", items: [], blockIndex: 0)]
      && blocksToShow([Block(type: .apps, title: "빈"), play], running: [], installed: { $0 != "missing" }).map(\.blockIndex) == [0])
check("running·usage 는 하나씩이고 레거시 trash 는 단일 apps 로 흡수",
      show([Block(type: .running), Block(type: .usage), Block(type: .trash), Block(type: .running), Block(type: .usage), Block(type: .trash)], ["a"]).map(\.type) == [.apps, .running, .usage])
check("기본 배치 블록은 단일 apps → running → usage (휴지통은 apps 판 내부 끝)",
      Config().blocks.map(\.type) == [.apps, .running, .usage])
check("레거시 trash 블록이 어디에 적혀 있어도 별도 trash 판을 만들지 않고 단일 apps 판으로 통합",
      show([play, Block(type: .usage)], []).map(\.type) == [.apps, .usage]
      && show([Block(type: .trash), play, Block(type: .usage)], []).map(\.type) == [.apps, .usage]
      && show([play, Block(type: .trash), Block(type: .usage), Block(type: .trash)], []).map(\.type) == [.apps, .usage])
check("설정이 비었으면 서랍·휴지통을 담은 apps 와 안내 usage", show([], []).map(\.type) == [.apps, .usage])
check("설정 오류 안내 자리 (needsUsage 면 usage 보장, apps 판 유지)",
      show([play], [], needsUsage: true).map(\.type) == [.apps, .usage]
      && show([Block(type: .usage)], [], needsUsage: true).map(\.type) == [.apps, .usage]
      && show([Block(type: .trash)], [], needsUsage: true).map(\.type) == [.apps, .usage])

// 아이콘 추가·삭제·이동·단일 apps 병합·중복 방지·삭제 불가·끌기 판정
let editBlocksBase = [
    Block(type: .apps, title: "기본", apps: ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.dev.a", "com.dev.b"]),
    Block(type: .running),
    Block(type: .usage),
]
check("앱 추가: 단일 apps 블록 끝에 추가, 중복 추가 안 함, 두 번째 apps 블록 생성 안 함",
      pinApp("com.new.app", into: editBlocksBase)[0].apps == ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.dev.a", "com.dev.b", "com.new.app"]
      && pinApp("com.new.app", into: editBlocksBase).filter { $0.type == .apps }.count == 1
      && pinApp("com.dev.a", into: editBlocksBase) == editBlocksBase
      && pinApp("pid:123", into: editBlocksBase) == editBlocksBase)
check("apps 블록이 없으면 하나만 새로 만들어 추가",
      pinApp("com.new.app", into: [Block(type: .running), Block(type: .usage)]) == [Block(type: .apps, apps: ["com.new.app"]), Block(type: .running), Block(type: .usage)])
check("앱 삭제: 일반 고정 앱 삭제, Finder 는 삭제 불가",
      removePinnedApp("com.apple.Safari", from: editBlocksBase)[0].apps == ["com.apple.finder", "com.apple.Terminal", "com.dev.a", "com.dev.b"]
      && removePinnedApp("com.apple.finder", from: editBlocksBase) == editBlocksBase
      && !canRemovePinnedApp("com.apple.finder") && canRemovePinnedApp("com.apple.Safari"))
check("블록 안 위치 이동",
      movePinnedApp("com.apple.Terminal", in: editBlocksBase, toBlock: 0, before: "com.apple.finder")[0].apps == ["com.apple.Terminal", "com.apple.finder", "com.apple.Safari", "com.dev.a", "com.dev.b"]
      && movePinnedApp("com.apple.finder", in: editBlocksBase, toBlock: 0, before: nil)[0].apps == ["com.apple.Safari", "com.apple.Terminal", "com.dev.a", "com.dev.b", "com.apple.finder"])
let movedFromMulti = movePinnedApp("com.apple.Safari", in: [
    Block(type: .apps, title: "기본", apps: ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal"]),
    Block(type: .apps, title: "개발", apps: ["com.dev.a", "com.dev.b"]),
    Block(type: .running),
], toBlock: 1, before: "com.dev.b")
check("다중 apps 상태에서 이동 시 첫 블록 제목을 유지한 단일 apps 블록으로 병합된 채 지정 자리로 이동하고 두 번째 apps 블록 남지 않음",
      movedFromMulti.filter { $0.type == .apps }.count == 1
      && movedFromMulti[0].apps == ["com.apple.finder", "com.apple.Terminal", "com.dev.a", "com.apple.Safari", "com.dev.b"]
      && movedFromMulti[0].title == "기본")
check("running 앱을 apps 블록 특정 자리에 끌어서 고정(엉뚱한 blockIndex 여도 단일 apps 블록으로 고정)",
      movePinnedApp("com.run.app", in: editBlocksBase, toBlock: 9, before: "com.dev.a")[0].apps == ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.run.app", "com.dev.a", "com.dev.b"]
      && movePinnedApp("com.run.app", in: editBlocksBase, toBlock: 9, before: "com.dev.a").filter { $0.type == .apps }.count == 1)
check("이미 고정된 앱을 지정 자리에 pin 하면 중복 없이 이동",
      pinApp("com.dev.b", into: editBlocksBase, blockIndex: 0, before: "com.apple.Safari")[0].apps == ["com.apple.finder", "com.dev.b", "com.apple.Safari", "com.apple.Terminal", "com.dev.a"])
check("끌기 문턱 판정",
      !isDragStart(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 13, y: 14))
      && isDragStart(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 16, y: 10)))
let dropAreas = [
    AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 8, width: 150, height: 64), icons: [
        .init(appID: "com.apple.finder", midX: 130),
        .init(appID: "com.apple.Safari", midX: 180),
        .init(appID: "com.apple.Terminal", midX: 230),
    ]),
    AppsBlockDropArea(blockIndex: 1, frame: CGRect(x: 270, y: 8, width: 100, height: 64), icons: [
        .init(appID: "com.dev.a", midX: 300),
        .init(appID: "com.dev.b", midX: 350),
    ]),
]
let barRect = CGRect(x: 100, y: 8, width: 500, height: 64)
check("놓기 판정: 블록 안 슬롯·블록 간 이동·위쪽 삭제·근처 취소·삭제 불가 취소",
      classifyDrop(point: CGPoint(x: 155, y: 40), barFrame: barRect, appsBlocks: dropAreas, removable: true) == .move(blockIndex: 0, beforeAppID: "com.apple.Safari")
      && classifyDrop(point: CGPoint(x: 360, y: 40), barFrame: barRect, appsBlocks: dropAreas, removable: true) == .move(blockIndex: 1, beforeAppID: nil)
      && classifyDrop(point: CGPoint(x: 200, y: 150), barFrame: barRect, appsBlocks: dropAreas, removable: true) == .remove
      && classifyDrop(point: CGPoint(x: 200, y: 110), barFrame: barRect, appsBlocks: dropAreas, removable: true) == .cancel
      && classifyDrop(point: CGPoint(x: 200, y: 150), barFrame: barRect, appsBlocks: dropAreas, removable: false) == .cancel)

// must 2 회귀: 미설치 앱이 설정에 있을 때 / 이미 고정된 앱을 Finder 에서 다시 끌어 놓을 때
let blocksWithMissing = [Block(type: .apps, apps: ["missing", "com.apple.finder", "com.apple.Safari", "com.apple.mail"])]
let areaWithoutDraggedFinder = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 8, width: 150, height: 64), icons: [
    .init(appID: "com.apple.Safari", midX: 130),
    .init(appID: "com.apple.mail", midX: 180),
])]
if case .move(let targetBlock, let beforeID) = classifyDrop(point: CGPoint(x: 155, y: 40), barFrame: barRect, appsBlocks: areaWithoutDraggedFinder, removable: false) {
    let reordered = movePinnedApp("com.apple.finder", in: blocksWithMissing, toBlock: targetBlock, before: beforeID)
    check("must 2 회귀: 미설치 앱이 앞쪽에 있어도 화면의 Safari·Mail 사이에 놓으면 설정도 Safari·Mail 사이로 저장",
          beforeID == "com.apple.mail"
          && reordered[0].apps == ["missing", "com.apple.Safari", "com.apple.finder", "com.apple.mail"])
} else {
    check("must 2 회귀: 미설치 앱이 앞쪽에 있어도 화면의 Safari·Mail 사이에 놓으면 설정도 Safari·Mail 사이로 저장", false)
}
let blocksABC = [Block(type: .apps, apps: ["A", "B", "C"])]
let areaABC = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 8, width: 150, height: 64), icons: [
    .init(appID: "A", midX: 130),
    .init(appID: "B", midX: 180),
    .init(appID: "C", midX: 230),
])]
if case .move(let targetBlock, let beforeID) = classifyDrop(point: CGPoint(x: 205, y: 40), barFrame: barRect, appsBlocks: areaABC, removable: false) {
    let repinned = pinApp("A", into: blocksABC, blockIndex: targetBlock, before: beforeID)
    check("must 2 회귀: 이미 고정된 앱을 Finder 에서 B·C 사이에 다시 끌어 놓으면 [B, A, C]",
          beforeID == "C" && repinned[0].apps == ["B", "A", "C"]
          && pinApp("A", into: blocksABC, blockIndex: 0, before: "A")[0].apps == ["A", "B", "C"])
} else {
    check("must 2 회귀: 이미 고정된 앱을 Finder 에서 B·C 사이에 다시 끌어 놓으면 [B, A, C]", false)
}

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

// 크기·투명도·위치 (네 방향 배치, 상단 메뉴막대 여백, 양 끝 8pt 제외 자동 축소, 세로 놓기·네 방향 끌어 삭제, 안쪽 팝오버 모서리)
let visibleWithMenuAndBottomDock = CGRect(x: 0, y: 70, width: 1000, height: 700)  // 아래 Dock 70, 위 메뉴 막대 30 (maxY=770)
let vBar = CGSize(width: 64, height: 300)
check("위치 네 방향 원점 (기본 모드: 하·상·좌·우, 메뉴 막대 아래 8pt 여백)",
      barOrigin(size: bar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), position: .bottom) == CGPoint(x: 300, y: 78)
      && barOrigin(size: bar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), position: .top) == CGPoint(x: 300, y: 702)
      && barOrigin(size: vBar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), position: .left) == CGPoint(x: 8, y: 270)
      && barOrigin(size: vBar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), position: .right) == CGPoint(x: 928, y: 270))
check("위치 네 방향 원점 (대체 모드: 하·상·좌·우 + 원래 Dock 좌·우 자동숨김 회피)",
      barOrigin(size: bar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), replaceSystemDock: true, position: .bottom) == CGPoint(x: 300, y: 8)
      && barOrigin(size: bar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), replaceSystemDock: true, position: .top) == CGPoint(x: 300, y: 702)
      && barOrigin(size: vBar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), replaceSystemDock: true, position: .left) == CGPoint(x: 8, y: 235)
      && barOrigin(size: vBar, screen: screen, visible: visibleWithMenuAndBottomDock, dock: SystemDock(), replaceSystemDock: true, position: .right) == CGPoint(x: 928, y: 235)
      && barOrigin(size: vBar, screen: screen, visible: CGRect(x: 0, y: 0, width: 1000, height: 770),
                   dock: SystemDock(orientation: .left, autohide: true, tileSize: 50), replaceSystemDock: false, position: .left) == CGPoint(x: 82, y: 235)
      && barOrigin(size: vBar, screen: screen, visible: CGRect(x: 0, y: 0, width: 1000, height: 770),
                   dock: SystemDock(orientation: .right, autohide: true, tileSize: 50), replaceSystemDock: false, position: .right) == CGPoint(x: 854, y: 235))

check("네 방향 허용 길이(양 끝 8pt 제외) 및 자동 축소(하한 24pt, 설정값 불변)",
      maxBarLength(screen: screen, visible: visibleWithMenuAndBottomDock, position: .bottom, replaceSystemDock: false) == 984
      && maxBarLength(screen: screen, visible: visibleWithMenuAndBottomDock, position: .top, replaceSystemDock: true) == 984
      && maxBarLength(screen: screen, visible: visibleWithMenuAndBottomDock, position: .left, replaceSystemDock: false) == 684
      && maxBarLength(screen: screen, visible: visibleWithMenuAndBottomDock, position: .right, replaceSystemDock: true) == 754
      && fittedIconSize(base: 80, count: 10, measuredLength: 1084, screen: screen, visible: visibleWithMenuAndBottomDock, position: .bottom, replaceSystemDock: false) == 70
      && fittedIconSize(base: 80, count: 10, measuredLength: 1084, screen: screen, visible: visibleWithMenuAndBottomDock, position: .top, replaceSystemDock: true) == 70
      && fittedIconSize(base: 64, count: 10, measuredLength: 784, screen: screen, visible: visibleWithMenuAndBottomDock, position: .left, replaceSystemDock: false) == 54
      && fittedIconSize(base: 64, count: 10, measuredLength: 5000, screen: screen, visible: visibleWithMenuAndBottomDock, position: .right, replaceSystemDock: true) == 24)

check("네 방향 팝오버 안쪽 모서리 (unflipped·flipped)",
      inwardRectEdge(for: .bottom, isFlipped: false) == .maxYEdge
      && inwardRectEdge(for: .top, isFlipped: false) == .minYEdge
      && inwardRectEdge(for: .left, isFlipped: false) == .maxXEdge
      && inwardRectEdge(for: .right, isFlipped: false) == .minXEdge
      && inwardRectEdge(for: .bottom, isFlipped: true) == .minYEdge
      && inwardRectEdge(for: .top, isFlipped: true) == .maxYEdge)

// 네 방향 놓기·삭제 판정 (가로축 vs 세로축 위→아래 + 반대쪽 60pt 삭제)
let topBarRect = CGRect(x: 100, y: 700, width: 500, height: 64)
let topAreas = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 700, width: 150, height: 64), icons: [
    .init(appID: "A", midX: 130, midY: 732),
    .init(appID: "B", midX: 180, midY: 732),
])]
check("상단 막대 놓기·아래쪽(반대쪽) 끌어 삭제",
      classifyDrop(point: CGPoint(x: 155, y: 732), barFrame: topBarRect, appsBlocks: topAreas, removable: true, position: .top) == .move(blockIndex: 0, beforeAppID: "B")
      && classifyDrop(point: CGPoint(x: 200, y: 639), barFrame: topBarRect, appsBlocks: topAreas, removable: true, position: .top) == .remove
      && classifyDrop(point: CGPoint(x: 200, y: 650), barFrame: topBarRect, appsBlocks: topAreas, removable: true, position: .top) == .cancel)

let leftBarRect = CGRect(x: 8, y: 200, width: 64, height: 300)
let leftAreas = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 8, y: 300, width: 64, height: 180), icons: [
    .init(appID: "Top", midX: 40, midY: 450),
    .init(appID: "Mid", midX: 40, midY: 400),
    .init(appID: "Bot", midX: 40, midY: 350),
])]
check("왼쪽 세로 막대: 세로축(위→아래) 놓을 자리 + 오른쪽(반대쪽) 60pt 끌어 삭제",
      classifyDrop(point: CGPoint(x: 40, y: 470), barFrame: leftBarRect, appsBlocks: leftAreas, removable: true, position: .left) == .move(blockIndex: 0, beforeAppID: "Top")
      && classifyDrop(point: CGPoint(x: 40, y: 425), barFrame: leftBarRect, appsBlocks: leftAreas, removable: true, position: .left) == .move(blockIndex: 0, beforeAppID: "Mid")
      && classifyDrop(point: CGPoint(x: 40, y: 320), barFrame: leftBarRect, appsBlocks: leftAreas, removable: true, position: .left) == .move(blockIndex: 0, beforeAppID: nil)
      && classifyDrop(point: CGPoint(x: 133, y: 380), barFrame: leftBarRect, appsBlocks: leftAreas, removable: true, position: .left) == .remove
      && classifyDrop(point: CGPoint(x: 120, y: 380), barFrame: leftBarRect, appsBlocks: leftAreas, removable: true, position: .left) == .cancel)

let rightBarRect = CGRect(x: 928, y: 200, width: 64, height: 300)
let rightAreas = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 928, y: 300, width: 64, height: 180), icons: [
    .init(appID: "Top", midX: 960, midY: 450),
    .init(appID: "Bot", midX: 960, midY: 350),
])]
check("오른쪽 세로 막대: 세로축 놓을 자리 + 왼쪽(반대쪽) 60pt 끌어 삭제",
      classifyDrop(point: CGPoint(x: 960, y: 400), barFrame: rightBarRect, appsBlocks: rightAreas, removable: true, position: .right) == .move(blockIndex: 0, beforeAppID: "Bot")
      && classifyDrop(point: CGPoint(x: 867, y: 380), barFrame: rightBarRect, appsBlocks: rightAreas, removable: true, position: .right) == .remove
      && classifyDrop(point: CGPoint(x: 880, y: 380), barFrame: rightBarRect, appsBlocks: rightAreas, removable: true, position: .right) == .cancel)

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
let hiddenWithoutRestore = dockHidePlan(current: DockDefaults(autohide: true, autohideDelay: 1000), hasRestoreFile: false)
check("should 3: 이미 숨겨진 상태(true, 1000)인데 복구 파일이 없으면 autohide-delay 를 없음으로 저장",
      hiddenWithoutRestore.snapshotToSave == DockDefaults(autohide: true, autohideDelay: nil)
      && hiddenWithoutRestore.commands == expectedHideCommands
      && dockRestoreCommands(for: hiddenWithoutRestore.snapshotToSave!) == [
          ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
          ["/usr/bin/defaults", "delete", "com.apple.dock", "autohide-delay"],
          ["/usr/bin/killall", "Dock"],
      ])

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

check("시작 시 정리 판정 (설정 오류 자동 복구는 시작 때만)",
      dockSyncAction(replaceSystemDock: false, hasRestoreFile: false) == .none
      && dockSyncAction(replaceSystemDock: false, hasRestoreFile: true) == .restore
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: false) == .hide
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: true) == .hide
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: true, configBroken: true, isStartup: true) == .restore
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: false, configBroken: true, isStartup: true) == .none
      && dockSyncAction(replaceSystemDock: true, hasRestoreFile: true, configBroken: true, isStartup: false) == .none)

let dummyConfigURL = URL(fileURLWithPath: "/tmp/dock-eval-config.json")
var activeConfig = Config()
activeConfig.replaceSystemDock = true
activeConfig.usageCommand = ["/bin/usage"]
let startupBroken = evaluateConfigLoad(.failure(Failure("문법 오류")), configURL: dummyConfigURL,
                                       previous: Config(), previousError: nil, hasRestoreFile: true, isStartup: true)
let reloadBrokenAfterValid = evaluateConfigLoad(.failure(Failure("문법 오류")), configURL: dummyConfigURL,
                                                previous: activeConfig, previousError: nil, hasRestoreFile: true, isStartup: false)
let reloadBrokenAfterStartupError = evaluateConfigLoad(.failure(Failure("새 오류")), configURL: dummyConfigURL,
                                                       previous: Config(), previousError: startupBroken.configError, hasRestoreFile: true, isStartup: false)
check("should 1: 자동 복구는 시작 때만 하고, 다시 읽기 실패 시 직전 설정과 대체 상태를 유지하며 오류만 알림",
      startupBroken.syncAction == .restore && startupBroken.configError != nil && startupBroken.alertMessage == nil
      && reloadBrokenAfterValid.config == activeConfig
      && reloadBrokenAfterValid.config.replaceSystemDock == true
      && reloadBrokenAfterValid.configError == nil
      && reloadBrokenAfterValid.syncAction == .none
      && reloadBrokenAfterValid.alertMessage == "문법 오류"
      && reloadBrokenAfterStartupError.syncAction == .none
      && reloadBrokenAfterStartupError.configError?.contains("새 오류") == true
      && reloadBrokenAfterStartupError.alertMessage == "새 오류")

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
check("usageCommand JSON 의 note 필드 디코드",
      try parse(#"[{"provider":"grok","label":"Grok","available":true,"note":"연결됨 · 한도 조회 실패"}]"#).first?.note == "연결됨 · 한도 조회 실패"
      && parse(#"[{"provider":"grok","label":"Grok","available":true}]"#).first?.note == nil)

// usageCommand 반영: 직전 정상값 15분 유지·note 보존·숨김 및 Claude 직접 조회 끄기 제외
do {
    let t0 = Date(timeIntervalSince1970: 1_798_600_000)
    let futureMs = Int64((t0.timeIntervalSince1970 + 86_400) * 1000)
    func parsedResult(_ json: String) -> Result<(providers: [Provider], broken: Int), any Error> {
        Result { try parseUsage(Data(json.utf8)) }
    }

    let okJSON = #"""
    [
      {"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)},"tokens":{"today":1000,"last30d":50000},"note":"정상 상태 안내"},
      {"provider":"grok","label":"Grok","available":true,"session":null,"weekly":null,"tokens":null,"billing":{"totalPercentUsed":25,"cycleEnd":\#(futureMs)}}
    ]
    """#
    let r1 = applyUsageCommandResult(parsedResult(okJSON), previous: [], now: t0, state: UsageState())
    check("usageCommand 정상 조회: 한도 값 저장 및 한도 있는 공급자의 note 는 비움",
          r1.providers.map(\.provider) == ["claude", "grok"]
          && r1.providers[0].note == nil
          && r1.providers[1].meters.first?.name == "한도"
          && r1.providers[1].meters.first?.leftPct == 75
          && r1.error == nil
          && r1.updatedAt == t0)

    // (가) 정상 → 한도 값 없는 결과 = 직전 정상값 유지 + 이유(note) 보존
    let emptyGrokJSON = #"""
    [
      {"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)},"tokens":{"today":1200,"last30d":50200}},
      {"provider":"grok","label":"Grok","available":true,"session":null,"weekly":null,"tokens":null,"billing":null,"note":"연결됨 · 한도 조회 실패"}
    ]
    """#
    let r2 = applyUsageCommandResult(
        parsedResult(emptyGrokJSON),
        previous: r1.providers,
        previousBroken: r1.broken,
        previousUpdatedAt: r1.updatedAt,
        now: t0.addingTimeInterval(300),
        state: r1.state
    )
    check("usageCommand (가) 정상 → 한도 값 없는 결과: 15분 이내 직전 정상값 유지 및 실패 note 보존",
          r2.providers.count == 2
          && r2.providers[1].provider == "grok"
          && r2.providers[1].meters.first?.leftPct == 75
          && r2.providers[1].billing?.totalPercentUsed == 25
          && r2.providers[1].note == "연결됨 · 한도 조회 실패"
          && r2.error == nil)

    // (나) 정상 → 공급자 빠짐·available=false = 유지
    let omittedJSON = #"""
    [{"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)}}]
    """#
    let unavailableJSON = #"""
    [
      {"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)}},
      {"provider":"grok","label":"Grok","available":false,"session":null,"weekly":null,"billing":null}
    ]
    """#
    let rOmitted = applyUsageCommandResult(
        parsedResult(omittedJSON),
        previous: r1.providers,
        now: t0.addingTimeInterval(300),
        state: r1.state
    )
    let rUnavailable = applyUsageCommandResult(
        parsedResult(unavailableJSON),
        previous: r1.providers,
        now: t0.addingTimeInterval(300),
        state: r1.state
    )
    check("usageCommand (나) 정상 → 공급자 빠짐·available=false: 15분 이내 직전 정상값 유지",
          rOmitted.providers.map(\.provider) == ["claude", "grok"]
          && rOmitted.providers[1].meters.first?.leftPct == 75
          && rUnavailable.providers.map(\.provider) == ["claude", "grok"]
          && rUnavailable.providers[1].meters.first?.leftPct == 75)

    // (회복) 유지 중 → 정상 복귀 시 새 값으로 바뀌고 note 가 사라짐
    let recoveredGrokJSON = #"""
    [
      {"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)}},
      {"provider":"grok","label":"Grok","available":true,"session":null,"weekly":null,"tokens":null,"billing":{"totalPercentUsed":40,"cycleEnd":\#(futureMs)},"note":"정상 복귀 메모"}
    ]
    """#
    let rRecovered = applyUsageCommandResult(
        parsedResult(recoveredGrokJSON),
        previous: r2.providers,
        previousBroken: r2.broken,
        previousUpdatedAt: r2.updatedAt,
        now: t0.addingTimeInterval(600),
        state: r2.state
    )
    check("usageCommand 유지 중 정상 복귀: 새 한도 값으로 갱신되고 note 가 사라짐",
          rRecovered.providers.count == 2
          && rRecovered.providers[1].meters.first?.leftPct == 60
          && rRecovered.providers[1].billing?.totalPercentUsed == 40
          && rRecovered.providers[1].note == nil
          && rRecovered.state.notes["grok"] == nil)

    // (다) 정상 → 명령 실패 = 이전 목록 그대로(15분이 지나도 유지)
    let rCmdFail = applyUsageCommandResult(
        .failure(Failure("명령이 실패했습니다(코드 1).")),
        previous: r1.providers,
        previousBroken: r1.broken,
        previousUpdatedAt: r1.updatedAt,
        now: t0.addingTimeInterval(300),
        state: r1.state
    )
    let rDecodeFail = applyUsageCommandResult(
        parsedResult("not-json"),
        previous: r1.providers,
        previousBroken: r1.broken,
        previousUpdatedAt: r1.updatedAt,
        now: t0.addingTimeInterval(300),
        state: r1.state
    )
    let rCmdFailAfter15m = applyUsageCommandResult(
        .failure(Failure("명령이 30초 안에 끝나지 않았습니다.")),
        previous: rCmdFail.providers,
        previousBroken: rCmdFail.broken,
        previousUpdatedAt: rCmdFail.updatedAt,
        now: t0.addingTimeInterval(15 * 60 + 60),
        state: rCmdFail.state
    )
    check("usageCommand (다) 정상 → 명령 실패: 이전 목록 그대로 유지(15분 경과 후에도 유지)",
          rCmdFail.providers == r1.providers
          && rCmdFail.updatedAt == t0
          && rCmdFail.error?.contains("코드 1") == true
          && rDecodeFail.providers == r1.providers
          && rDecodeFail.error != nil
          && rCmdFailAfter15m.providers == r1.providers
          && rCmdFailAfter15m.updatedAt == t0
          && rCmdFailAfter15m.error != nil)

    // (라) 15분 지남(공급자별 마지막 정상 조회 시각 기준) = 새 결과 그대로
    // grok 마지막 정상 조회는 t0, claude 마지막 정상 조회는 r2(t0 + 300초)
    let rExpiredEmpty = applyUsageCommandResult(
        parsedResult(emptyGrokJSON),
        previous: r2.providers,
        now: t0.addingTimeInterval(15 * 60 + 1),
        state: r2.state
    )
    let rExpiredMissing = applyUsageCommandResult(
        parsedResult(omittedJSON),
        previous: r2.providers,
        now: t0.addingTimeInterval(15 * 60 + 1),
        state: r2.state
    )
    let rExpiredUnavailable = applyUsageCommandResult(
        parsedResult(unavailableJSON),
        previous: r2.providers,
        now: t0.addingTimeInterval(15 * 60 + 1),
        state: r2.state
    )
    check("usageCommand (라) 공급자별 마지막 정상 조회부터 15분 초과 시 새(빈) 결과 그대로 반영",
          rExpiredEmpty.providers.count == 2
          && rExpiredEmpty.providers[1].meters.isEmpty
          && rExpiredEmpty.providers[1].note == "연결됨 · 한도 조회 실패"
          && rExpiredMissing.providers.map(\.provider) == ["claude"]
          && rExpiredUnavailable.providers.map(\.provider) == ["claude"])

    // (마) 직전 정상값 없음 = 지금 동작 그대로 (명령 실패 시에도 토큰·note 행 그대로 유지)
    let mixedNeverGoodJSON = #"""
    [
      {"provider":"claude","label":"Claude","available":true,"session":{"leftPct":80,"resetsAt":\#(futureMs)},"weekly":{"leftPct":70,"resetsAt":\#(futureMs)}},
      {"provider":"codex","label":"Codex","available":true,"session":null,"weekly":null,"tokens":{"today":2500,"last30d":90000},"note":"최근 기록 없음"}
    ]
    """#
    let rNever1 = applyUsageCommandResult(parsedResult(mixedNeverGoodJSON), previous: [], now: t0, state: UsageState())
    let rNeverMissing = applyUsageCommandResult(parsedResult(omittedJSON), previous: rNever1.providers, now: t0.addingTimeInterval(60), state: rNever1.state)
    let rNeverCmdFail = applyUsageCommandResult(.failure(Failure("실패")), previous: rNever1.providers, previousUpdatedAt: rNever1.updatedAt, now: t0.addingTimeInterval(60), state: rNever1.state)
    check("usageCommand (마) 직전 정상값 없던 공급자: 빠지면 숨기고 명령 실패 시에는 tokens·note 가 그대로 남음",
          rNever1.providers.map(\.provider) == ["claude", "codex"]
          && rNever1.providers[1].meters.isEmpty
          && rNever1.providers[1].tokens?.today == 2500
          && rNever1.providers[1].tokens?.last30d == 90000
          && rNever1.providers[1].note == "최근 기록 없음"
          && rNeverMissing.providers.map(\.provider) == ["claude"]
          && rNeverCmdFail.providers == rNever1.providers
          && rNeverCmdFail.providers[1].tokens?.today == 2500
          && rNeverCmdFail.providers[1].note == "최근 기록 없음")

    // (바) 숨김(hiddenProviders)·Claude 직접 조회 끄기 = 유지 안 함
    let rHiddenMissing = applyUsageCommandResult(
        parsedResult(omittedJSON),
        previous: r1.providers,
        hidden: ["grok"],
        now: t0.addingTimeInterval(60),
        state: r1.state
    )
    let rHiddenEmpty = applyUsageCommandResult(
        parsedResult(emptyGrokJSON),
        previous: r1.providers,
        hidden: ["grok"],
        now: t0.addingTimeInterval(60),
        state: r1.state
    )
    let rUnhiddenAfterDrop = applyUsageCommandResult(
        parsedResult(emptyGrokJSON),
        previous: rHiddenEmpty.providers,
        hidden: [],
        now: t0.addingTimeInterval(120),
        state: rHiddenEmpty.state
    )
    let rHiddenCmdFail = applyUsageCommandResult(
        .failure(Failure("실패")),
        previous: rHiddenEmpty.providers,
        hidden: ["grok"],
        now: t0.addingTimeInterval(90),
        state: rHiddenEmpty.state
    )
    let claudeGoodProvider = Provider(
        provider: "claude", label: "Claude", available: true,
        session: .init(leftPct: 80, resetsAt: Double(futureMs)),
        weekly: .init(leftPct: 70, resetsAt: Double(futureMs)),
        tokens: nil
    )
    var claudeBuiltinState = UsageState()
    claudeBuiltinState.good["claude"] = .init(provider: claudeGoodProvider, at: t0)
    let toggledOff = applyClaudeDirectUsageToggle(
        enabled: false,
        usageCommand: [],
        providers: [claudeGoodProvider],
        state: claudeBuiltinState
    )
    let builtinAfterDisable = collectBuiltinUsage(
        UsageEnv(
            home: "/nonexistent-snikt-test-home",
            environment: [:],
            now: t0.addingTimeInterval(60),
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { _ in false },
            realHome: false
        ),
        state: claudeBuiltinState,
        claudeDirect: false
    )
    check("usageCommand (바) hiddenProviders 숨김 및 setClaudeDirectUsage(false) 경로는 직전 정상값을 유지하지 않음",
          rHiddenMissing.providers.map(\.provider) == ["claude"]
          && rHiddenMissing.state.good["grok"] == nil
          && rHiddenEmpty.providers.first(where: { $0.provider == "grok" })?.meters.isEmpty == true
          && visibleProviders(rHiddenEmpty.providers, hidden: ["grok"]).map(\.provider) == ["claude"]
          && rUnhiddenAfterDrop.providers.first(where: { $0.provider == "grok" })?.meters.isEmpty == true
          && rHiddenCmdFail.providers.map(\.provider) == ["claude", "grok"]
          && rHiddenCmdFail.providers.first(where: { $0.provider == "grok" })?.meters.isEmpty == true
          && rHiddenCmdFail.state.good["grok"] == nil
          && toggledOff.providers.isEmpty
          && toggledOff.state.good["claude"] == nil
          && !builtinAfterDisable.providers.contains(where: { $0.provider == "claude" })
          && builtinAfterDisable.state.good["claude"] == nil)
}

// 내장 사용량 파서 4종
do {
    let claudeNormal = parseClaudeUsageResponse(Data(#"""
    {"five_hour":{"utilization":24.44,"resets_at":"2026-12-30T09:15:25.123456+00:00"},"seven_day":{"utilization":10.0,"resets_at":1798934400}}
    """#.utf8))
    check("Claude 파서: 정상·소수 초 ISO8601·epoch 초",
          claudeNormal?.session?.leftPct == 75.6
          && claudeNormal?.session?.resetsAt == parseISO8601Ms("2026-12-30T09:15:25Z")
          && claudeNormal?.weekly?.leftPct == 90.0
          && claudeNormal?.weekly?.resetsAt == 1_798_934_400_000)

    let claudeNullSession = parseClaudeUsageResponse(Data(#"""
    {"five_hour":null,"seven_day":{"utilization":105.0,"resets_at":"2027-01-03T00:00:00Z"}}
    """#.utf8))
    check("Claude 파서: five_hour null 정상·음수 클램프",
          claudeNullSession?.session == nil && claudeNullSession?.weekly?.leftPct == 0)

    check("Claude 파서: 둘 다 없으면 nil",
          parseClaudeUsageResponse(Data(#"{"five_hour":null,"seven_day":null}"#.utf8)) == nil
          && parseClaudeUsageResponse(Data("{}".utf8)) == nil)

    let nowCodex = Date(timeIntervalSince1970: 1_798_600_000) // 2026-12-30 부근
    let codexLines = [
        #"{"type":"event_msg","timestamp":"2026-12-30T01:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":20,"resets_at":1798620000},"secondary":{"window_minutes":10080,"used_percent":10,"resets_at":1799000000}}}}"#,
        #"{"type":"event_msg","timestamp":"2026-12-30T02:00:00.500Z","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":35.44,"resets_at":1798620000},"secondary":null}}}"#,
        #"{"type":"event_msg","timestamp":"2026-12-30T04:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":99,"resets_at":1798620000}}}}"#, // now(03:06:40Z) 보다 5분 넘게 미래
        #"{"type":"event_msg","timestamp":"2026-12-30T02:30:00Z","payload":{"type":"token_count","rate_limits":{"primary":null,"secondary":{"window_minutes":1440,"used_percent":50,"resets_at":1798500000}}}}"#, // 지난 reset
    ]
    let snaps = codexLines.flatMap(parseCodexRateLimitLine)
    let codexPicked = selectCodexWindows(snaps, now: nowCodex)
    check("Codex 파서: 주/세션 분류·최신 선택·5분 초과 미래 제외·지난 reset 제외·null primary 건너뜀",
          codexPicked.session?.leftPct == 64.6
          && codexPicked.session?.resetsAt == 1_798_620_000_000
          && codexPicked.weekly == nil)

    let agyText = [
        "Gemini Models\tWeekly Limit Remaining\t45%\t2027-01-03T00:11:18Z",
        "Gemini Models\tFive Hour Limit Remaining\t100%\t",
        "Claude and GPT models\tFive Hour Limit Remaining\t10%\t2026-12-30T09:15:25Z",
    ].joined(separator: "\n")
    let agyParsed = parseAgyUsageOutput(agyText)
    check("agy 파서: Gemini Models 만·빈 reset 칸 nil·형식 깨짐 실패",
          agyParsed?.weekly?.leftPct == 45
          && agyParsed?.weekly?.resetsAt == parseISO8601Ms("2027-01-03T00:11:18Z")
          && agyParsed?.session?.leftPct == 100
          && agyParsed?.session?.resetsAt == nil
          && parseAgyUsageOutput("형식 깨짐") == nil
          && parseAgyUsageOutput("Gemini Models\tWeekly Limit Remaining\t150%\t2027-01-03T00:11:18Z") == nil)

    let grokWeekly = parseGrokUsageOutput(Data(#"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":15.7,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8))
    let grokBilling = parseGrokUsageOutput(Data(#"{"status":"ok","plan":"Premium","period":"monthly","usedPercent":42.5,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8))
    check("grok 파서: weekly·다른 period→billing·비정상 status/범위 밖 거절",
          grokWeekly?.weekly?.leftPct == 84.3
          && grokWeekly?.billing == nil
          && grokBilling?.weekly == nil
          && grokBilling?.billing?.totalPercentUsed == 42.5
          && grokBilling?.billing?.cycleEnd == parseISO8601Ms("2027-01-05T01:42:44Z")
          && parseGrokUsageOutput(Data(#"{"status":"error","period":"weekly","usedPercent":10,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8)) == nil
          && parseGrokUsageOutput(Data(#"{"status":"ok","period":"weekly","usedPercent":101,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8)) == nil
          && parseGrokUsageOutput(Data(#"{"status":"ok","period":"weekly","usedPercent":-1,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8)) == nil)
}

// 내장 사용량 수집기: 선택·키체인 차단·백오프·격리 HOME·토큰 비노출
do {
    final class UsageRecorder: @unchecked Sendable {
        var runCalls: [[String]] = []
        var keychainCalls: [[String]] = []
        var httpCalls: [URLRequest] = []
    }
    func withFakeHome(_ body: (URL) throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snikt-usage-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }
    func writeText(_ base: URL, _ rel: String, _ text: String) throws {
        let url = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    let t0 = Date(timeIntervalSince1970: 1_798_600_000)

    // 1) 로그인 표시 없음 → agy 설치 시 로그인 안내 note(미실행), 나머지 공급자 없음·run·http 미호출
    withFakeHome { home in
        let rec = UsageRecorder()
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let grokBin = home.appendingPathComponent(".grok/bin/grok").path
        let env = UsageEnv(
            home: home.path,
            environment: ["PATH": "/usr/bin"],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { args in rec.keychainCalls.append(args); return (44, Data()) },
            http: { req in rec.httpCalls.append(req); return nil },
            isExecutable: { $0 == agyBin || $0 == grokBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("로그인 표시 없으면 agy 는 로그인 안내 note 만 표시(미실행)·나머지 공급자 없음·http 미호출",
              res.providers.map(\.provider) == ["gemini"]
              && res.providers[0].session == nil
              && res.providers[0].weekly == nil
              && res.providers[0].note == "agy 로그인을 찾지 못했습니다 — 터미널에서 agy 로 로그인하세요"
              && rec.runCalls.isEmpty && rec.httpCalls.isEmpty)
    }

    // 2) 파일 토큰 있으면 keychain -w 미호출 + 정상 조회
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 3600) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-file-token","expiresAt":\#(Int64(futureMs))}}"#)
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { args in rec.keychainCalls.append(args); return (0, Data()) },
            http: { req in
                rec.httpCalls.append(req)
                return (200, Data(#"{"five_hour":{"utilization":20,"resets_at":"2026-12-30T09:00:00Z"},"seven_day":{"utilization":5,"resets_at":"2027-01-03T00:00:00Z"}}"#.utf8), nil)
            },
            isExecutable: { _ in false },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("Claude 파일 토큰이 있으면 keychain 미호출·정상 수집",
              res.providers.map(\.provider) == ["claude"]
              && res.providers[0].session?.leftPct == 80
              && res.providers[0].weekly?.leftPct == 95
              && rec.keychainCalls.isEmpty
              && rec.httpCalls.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fake-file-token")
    }

    // 3) keychain -w 거절 → keychainBlocked, 다음 호출에서 -w 미호출
    withFakeHome { home in
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                if args.contains("-w") { return (128, Data()) }
                return (0, Data())
            },
            http: { req in rec.httpCalls.append(req); return nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        let wCalls1 = rec.keychainCalls.filter { $0.contains("-w") }.count
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)
        let wCalls2 = rec.keychainCalls.filter { $0.contains("-w") }.count
        check("keychain -w 거절 시 keychainBlocked 설정·다음 자동 갱신에서 -w 미호출",
              r1.state.keychainBlocked
              && r1.providers.first?.note?.contains("키체인 접근이 허용되지 않았습니다") == true
              && wCalls1 == 1 && wCalls2 == 1 && r2.providers.count == 1 && rec.httpCalls.isEmpty)
    }

    // 4) 429 백오프(Retry-After 전 http 미호출) + 15분 이내 직전 값 유지 + 만료된 창 nil + 15분 초과 nil
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 7200) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-429-token","expiresAt":\#(Int64(futureMs))}}"#)
        let rec = UsageRecorder()
        let sReset = Int64(t0.timeIntervalSince1970 + 600)   // +10분
        let wReset = Int64(t0.timeIntervalSince1970 + 3600)  // +60분
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { req in
                rec.httpCalls.append(req)
                if rec.httpCalls.count == 1 {
                    return (200, Data(#"{"five_hour":{"utilization":30,"resets_at":\#(sReset)},"seven_day":{"utilization":10,"resets_at":\#(wReset)}}"#.utf8), nil)
                }
                return (429, Data(), "420")
            },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        env.now = t0.addingTimeInterval(300) // +5분: 429 발생, Retry-After 420초(nextAt = +720초)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)
        env.now = t0.addingTimeInterval(660) // +11분: Retry-After 전이라 http 미호출, 15분 이내지만 session reset(+10분)은 지남
        let r3 = collectBuiltinUsage(env, state: r2.state, claudeDirect: true)
        env.now = t0.addingTimeInterval(1000) // +16.6분: nextAt(+720) 지났으므로 재시도(429), good 는 15분 초과로 폐기
        let r4 = collectBuiltinUsage(env, state: r3.state, claudeDirect: true)
        check("429 백오프·Retry-After 준수·15분 이내 직전 값 유지·지난 reset 창만 nil·15분 초과 폐기",
              r2.providers.first?.session?.leftPct == 70
              && r2.providers.first?.weekly?.leftPct == 90
              && r2.providers.first?.note == "사용량 API 호출 제한(429)"
              && rec.httpCalls.count == 3 // r1(1), r2(2), r3(미호출=2), r4(3)
              && r3.providers.first?.session == nil
              && r3.providers.first?.weekly?.leftPct == 90
              && r4.providers.first?.session == nil
              && r4.providers.first?.weekly == nil)
    }

    // 5) 401 응답 시 note 에 토큰 문자열이 섞이지 않음
    try withFakeHome { home in
        let secretToken = "sk-ant-fake-secret-9999"
        let futureMs = (t0.timeIntervalSince1970 + 3600) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"\#(secretToken)","expiresAt":\#(Int64(futureMs))}}"#)
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { _ in (401, Data("{\"error\":\"invalid \(secretToken)\"}".utf8), nil) },
            isExecutable: { _ in false },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        let noteText = res.providers.first?.note ?? ""
        check("401 실패 note 에 토큰·응답 본문이 섞이지 않음",
              noteText == "사용량 API 응답 401" && !noteText.contains(secretToken))
    }

    // 6) realHome == false → agy·grok 미실행 + 격리 안내 note
    try withFakeHome { home in
        try writeText(home, ".gemini/antigravity-cli/antigravity-oauth-token", "fake")
        try writeText(home, ".grok/auth.json", "{}")
        let rec = UsageRecorder()
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let grokBin = home.appendingPathComponent(".grok/bin/grok").path
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return Data() },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == agyBin || $0 == grokBin },
            realHome: false
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("realHome == false 면 agy·grok 미실행·격리 note 표시",
              res.providers.map(\.provider) == ["gemini", "grok"]
              && res.providers.allSatisfy { $0.note == "격리 HOME 이라 조회 안 함" }
              && rec.runCalls.isEmpty)
    }

    // 7) Codex 최근 세션 없음 → 안내 note, 전체 4개 순서 확인
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 3600) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-all-token","expiresAt":\#(Int64(futureMs))}}"#)
        try writeText(home, ".codex/auth.json", "{}")
        try writeText(home, ".gemini/antigravity-cli/antigravity-oauth-token", "fake")
        try writeText(home, ".grok/auth.json", "{}")
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let grokBin = home.appendingPathComponent(".grok/bin/grok").path
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in
                if argv.first == agyBin {
                    return Data("Gemini Models\tFive Hour Limit Remaining\t81%\t2026-12-30T09:15:25Z\n".utf8)
                }
                if argv.first == grokBin {
                    return Data(#"{"status":"ok","period":"weekly","usedPercent":15.7,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8)
                }
                return nil
            },
            keychain: { _ in (44, Data()) },
            http: { _ in (200, Data(#"{"five_hour":{"utilization":10,"resets_at":"2026-12-30T09:00:00Z"}}"#.utf8), nil) },
            isExecutable: { $0 == agyBin || $0 == grokBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("공급자 순서 claude·codex·gemini·grok 및 codex 기록 없음 안내",
              res.providers.map(\.provider) == ["claude", "codex", "gemini", "grok"]
              && res.providers.map(\.label) == ["Claude", "Codex", "Gemini", "Grok"]
              && res.providers[1].note == "최근 한도 기록 없음 — codex 를 한 번 쓰면 표시됩니다"
              && res.providers[2].session?.leftPct == 81
              && res.providers[3].weekly?.leftPct == 84.3)
    }

    // 8) grok 다중 후보 판별: ① 앞 후보 다른 CLI + 뒤 후보 유효 JSON → 값 사용
    try withFakeHome { home in
        try writeText(home, ".grok/auth.json", "{}")
        let rec = UsageRecorder()
        let otherBin = "/opt/homebrew/bin/grok"
        let customDir = home.appendingPathComponent("custom-bin").path
        let buildBin = (customDir as NSString).appendingPathComponent("grok")
        let env = UsageEnv(
            home: home.path,
            environment: ["PATH": customDir],
            now: t0,
            run: { argv, _, _, _ in
                rec.runCalls.append(argv)
                if argv.first == otherBin { return nil }
                if argv.first == buildBin {
                    return Data(#"{"status":"ok","period":"weekly","usedPercent":25.0,"resetsAt":"2027-01-05T01:42:44Z"}"#.utf8)
                }
                return nil
            },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == otherBin || $0 == buildBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("grok fixture ①: 첫 후보 실패(다른 CLI) 후 뒤 후보의 유효 JSON 사용",
              res.providers.map(\.provider) == ["grok"]
              && res.providers[0].weekly?.leftPct == 75.0
              && res.providers[0].note == nil
              && rec.runCalls.map(\.first) == [otherBin, buildBin])
    }

    // 9) grok 다중 후보 판별: ② 다른 CLI 만 있음 + auth.json 있음 → 다른 grok CLI 안내
    try withFakeHome { home in
        try writeText(home, ".grok/auth.json", "{}")
        let rec = UsageRecorder()
        let otherBin = "/opt/homebrew/bin/grok"
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == otherBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("grok fixture ②: 다른 CLI 만 + auth.json 있음 → 다른 grok CLI 안내",
              res.providers.map(\.provider) == ["grok"]
              && res.providers[0].weekly == nil
              && res.providers[0].note == "다른 grok CLI 가 설치됨 — Grok Build 필요"
              && rec.runCalls.map(\.first) == [otherBin])
    }

    // 10) grok 다중 후보 판별: ③ 다른 CLI 만 있음 + auth.json 없음 → run 미호출, 같은 안내
    withFakeHome { home in
        let rec = UsageRecorder()
        let otherBin = "/opt/homebrew/bin/grok"
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == otherBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("grok fixture ③: 다른 CLI 만 + auth.json 없음 → run 미호출·다른 grok CLI 안내",
              res.providers.map(\.provider) == ["grok"]
              && res.providers[0].note == "다른 grok CLI 가 설치됨 — Grok Build 필요"
              && rec.runCalls.isEmpty)
    }

    // 11) grok 다중 후보 판별: ④ Grok Build 경로(심링크 포함)만 있고 auth.json 없음 → 숨김
    try withFakeHome { home in
        let agentHost = home.appendingPathComponent(".grok/bin/agent-host")
        try writeText(home, ".grok/bin/agent-host", "#!/bin/sh\n")
        let localBin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        let localGrok = localBin.appendingPathComponent("grok")
        try FileManager.default.createSymbolicLink(at: localGrok, withDestinationURL: agentHost)

        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == localGrok.path },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("grok fixture ④: Grok Build 설치 경로(~/.grok/ 심링크 포함)만 + auth.json 없음 → 숨김",
              res.providers.isEmpty && rec.runCalls.isEmpty)
    }

    // 12) grok 다중 후보 판별: Grok Build 경로 + auth.json 있음 + 실패 → grok 한도 조회 실패
    try withFakeHome { home in
        try writeText(home, ".grok/auth.json", "{}")
        let buildBin = home.appendingPathComponent(".grok/bin/grok").path
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == buildBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("grok fixture ⑤: Grok Build 경로 + auth.json 있음 + 실행 실패 → grok 한도 조회 실패",
              res.providers.map(\.provider) == ["grok"]
              && res.providers[0].note == "grok 한도 조회 실패")
    }

    // 13) S3(a): agy 실패 시 1800초 백오프로 즉시 재호출 차단, 1800초 후 재시도
    try withFakeHome { home in
        try writeText(home, ".gemini/antigravity-cli/antigravity-oauth-token", "fake")
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { $0 == agyBin },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        env.now = t0.addingTimeInterval(1799)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)
        env.now = t0.addingTimeInterval(1800)
        let r3 = collectBuiltinUsage(env, state: r2.state, claudeDirect: true)
        check("agy 실패 시 1800초 백오프로 즉시 재호출 차단 후 만료 시 재시도",
              r1.providers.first?.note == "agy 한도 조회 실패 — 터미널에서 agy 로그인 상태를 확인하세요"
              && r1.state.nextAt["gemini"] == t0.addingTimeInterval(1800)
              && r2.providers.first?.note == r1.providers.first?.note
              && r3.providers.first?.provider == "gemini"
              && rec.runCalls.count == 2)
    }

    // 14) S3(b): Claude 401 시 1800초 백오프로 즉시 재호출 차단, 1800초 후 재시도
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 7200) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-401-backoff","expiresAt":\#(Int64(futureMs))}}"#)
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { req in rec.httpCalls.append(req); return (401, Data(), nil) },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        env.now = t0.addingTimeInterval(1799)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)
        env.now = t0.addingTimeInterval(1800)
        let r3 = collectBuiltinUsage(env, state: r2.state, claudeDirect: true)
        check("Claude 401 시 1800초 백오프로 즉시 재호출 차단 후 만료 시 재시도",
              r1.providers.first?.note == "사용량 API 응답 401"
              && r1.state.nextAt["claude"] == t0.addingTimeInterval(1800)
              && r2.providers.first?.note == "사용량 API 응답 401"
              && r3.providers.first?.provider == "claude"
              && rec.httpCalls.count == 2)
    }

    // 15) S3(c): 키체인 -w 가 만료된 토큰을 돌려줄 때 만료 note·HTTP 미호출·캐시 미저장
    withFakeHome { home in
        let pastMs = Int64((t0.timeIntervalSince1970 - 60) * 1000)
        let expiredJSON = Data(#"{"claudeAiOauth":{"accessToken":"fake-expired-kc","expiresAt":\#(pastMs)}}"#.utf8)
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                return args.contains("-w") ? (0, expiredJSON) : (0, Data())
            },
            http: { req in rec.httpCalls.append(req); return nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("키체인 -w 만료 토큰 반환 시 만료 note·HTTP 미호출·캐시 미저장",
              res.providers.first?.note == "로그인 토큰 만료 — Claude Code 를 한 번 실행하면 갱신됩니다"
              && rec.httpCalls.isEmpty
              && res.state.claudeKeychainToken == nil)
    }

    // 16) S3(d): Codex 세션 .jsonl 실제 파일(1MiB 초과 앞부분 + tail 1MiB 끝) 읽어 session/weekly 채움
    try withFakeHome { home in
        try writeText(home, ".codex/auth.json", "{}")
        let sReset = Int64(t0.timeIntervalSince1970 + 3600)
        let wReset = Int64(t0.timeIntervalSince1970 + 86_400)
        let isoNow = ISO8601DateFormatter().string(from: t0.addingTimeInterval(-60))
        // 앞 1.1MiB 는 더미 줄로 채워 tail 1MiB 경계 읽기까지 함께 검증
        let padLine = #"{"type":"other","pad":""# + String(repeating: "x", count: 1000) + "\"}\n"
        let padding = String(repeating: padLine, count: 1120)
        let freshLine = #"{"type":"event_msg","timestamp":"\#(isoNow)","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":22.5,"window_minutes":300,"resets_at":\#(sReset)},"secondary":{"used_percent":14.0,"window_minutes":10080,"resets_at":\#(wReset)}}}}"# + "\n"
        try writeText(home, ".codex/sessions/2026/12/30/rollout-test.jsonl", padding + freshLine)
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("Codex 세션 .jsonl tail 1MiB 파일 읽기로 session·weekly 창 채움",
              res.providers.map(\.provider) == ["codex"]
              && res.providers[0].session?.leftPct == 77.5
              && res.providers[0].weekly?.leftPct == 86.0
              && res.providers[0].note == nil)
    }

    // 17) S1+R1(성공): 키체인 토큰 메모리 캐시(2회차 -w 미호출, 캐시 401 시 같은 회차 -w 1회 재조회 → 200 무백오프, 만료 시 -w 재호출)
    withFakeHome { home in
        let exp1 = Int64((t0.timeIntervalSince1970 + 1000) * 1000)
        let exp2 = Int64((t0.timeIntervalSince1970 + 5000) * 1000)
        let kcJSON1 = Data(#"{"claudeAiOauth":{"accessToken":"fake-kc-tok-1","expiresAt":\#(exp1)}}"#.utf8)
        let kcJSON2 = Data(#"{"claudeAiOauth":{"accessToken":"fake-kc-tok-2","expiresAt":\#(exp2)}}"#.utf8)
        let okBody = Data(#"{"five_hour":{"utilization":20,"resets_at":"2026-12-30T09:00:00Z"}}"#.utf8)
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                guard args.contains("-w") else { return (0, Data()) }
                let wCount = rec.keychainCalls.filter { $0.contains("-w") }.count
                return (0, wCount == 1 ? kcJSON1 : kcJSON2)
            },
            http: { req in
                rec.httpCalls.append(req)
                if rec.httpCalls.count == 3 { return (401, Data(), nil) }
                return (200, okBody, nil)
            },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        env.now = t0.addingTimeInterval(300)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)
        let wAfter2 = rec.keychainCalls.filter { $0.contains("-w") }.count
        env.now = t0.addingTimeInterval(600)
        let r3 = collectBuiltinUsage(env, state: r2.state, claudeDirect: true)  // 캐시 401 → 같은 회차 -w 재조회 → tok-2 로 200
        let wAfter3 = rec.keychainCalls.filter { $0.contains("-w") }.count
        env.now = t0.addingTimeInterval(5100)  // exp2 만료 → -w 재호출
        let _ = collectBuiltinUsage(env, state: r3.state, claudeDirect: true)
        let wAfterExp = rec.keychainCalls.filter { $0.contains("-w") }.count
        check("S1+R1 키체인 캐시: 2회차 -w 미호출·캐시 401 시 같은 회차 -w 재조회→200 무백오프·만료 시 재호출",
              r1.providers.first?.session?.leftPct == 80
              && r2.providers.first?.session?.leftPct == 80
              && wAfter2 == 1
              && r3.providers.first?.session?.leftPct == 80
              && r3.state.nextAt["claude"] == nil
              && r3.state.claudeKeychainToken?.token == "fake-kc-tok-2"
              && wAfter3 == 2
              && rec.httpCalls[3].value(forHTTPHeaderField: "Authorization") == "Bearer fake-kc-tok-2"
              && wAfterExp == 3)
    }

    // 18) S2: 수동 갱신(prepareManualRefresh)은 keychainBlocked·비-429 백오프 해제, 429 백오프는 유지
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 7200) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-s2-tok","expiresAt":\#(Int64(futureMs))}}"#)
        try writeText(home, ".gemini/antigravity-cli/antigravity-oauth-token", "fake")
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { _ in (44, Data()) },
            http: { req in rec.httpCalls.append(req); return (429, Data(), "600") },
            isExecutable: { $0 == agyBin },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        var manualState = r1.state
        manualState.keychainBlocked = true
        manualState.prepareManualRefresh()
        env.now = t0.addingTimeInterval(10)
        let r2 = collectBuiltinUsage(env, state: manualState, claudeDirect: true)
        check("S2 수동 갱신 시 keychainBlocked·비-429(agy) 백오프 해제, 429(claude) 백오프 유지",
              !manualState.keychainBlocked
              && manualState.nextAt["gemini"] == nil
              && manualState.nextAt["claude"] != nil
              && rec.runCalls.count == 2
              && rec.httpCalls.count == 1
              && r2.providers.first(where: { $0.provider == "claude" })?.note == "사용량 API 호출 제한(429)")
    }

    // 18-b) 429(Retry-After 3600) → Claude 직접 조회 끔 → 켬 → 조회 시 http 호출 0회
    try withFakeHome { home in
        let futureMs = (t0.timeIntervalSince1970 + 7200) * 1000
        try writeText(home, ".claude/.credentials.json",
                      #"{"claudeAiOauth":{"accessToken":"fake-429-toggle-tok","expiresAt":\#(Int64(futureMs))}}"#)
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { req in rec.httpCalls.append(req); return (429, Data(), "3600") },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        let callsAfter429 = rec.httpCalls.count
        env.now = t0.addingTimeInterval(10)
        let toggledOff = applyClaudeDirectUsageToggle(
            enabled: false,
            usageCommand: [],
            providers: r1.providers,
            state: r1.state
        )
        let rOff = collectBuiltinUsage(env, state: toggledOff.state, claudeDirect: false)
        env.now = t0.addingTimeInterval(20)
        var reenabledState = rOff.state
        reenabledState.prepareManualRefresh()
        let rOn = collectBuiltinUsage(env, state: reenabledState, claudeDirect: true)
        let additionalCalls = rec.httpCalls.count - callsAfter429
        check("429(Retry-After 3600) 후 Claude 직접 조회 끔 → 켬 → 조회 시 http 추가 호출 0회 및 429 note 유지",
              callsAfter429 == 1
              && additionalCalls == 0
              && rOff.providers.isEmpty
              && rOn.state.nextAt["claude"] == t0.addingTimeInterval(3600)
              && rOn.state.rateLimited.contains("claude")
              && rOn.providers.first(where: { $0.provider == "claude" })?.note == "사용량 API 호출 제한(429)")
    }

    // 19) R1(재시도도 401): 캐시 토큰 401 → 같은 회차 -w 재조회 → 새 토큰도 401 이면 1800초 백오프
    withFakeHome { home in
        let exp = Int64((t0.timeIntervalSince1970 + 7200) * 1000)
        let kcJSON1 = Data(#"{"claudeAiOauth":{"accessToken":"fake-r1-old","expiresAt":\#(exp)}}"#.utf8)
        let kcJSON2 = Data(#"{"claudeAiOauth":{"accessToken":"fake-r1-new","expiresAt":\#(exp)}}"#.utf8)
        let okBody = Data(#"{"five_hour":{"utilization":10,"resets_at":"2026-12-30T09:00:00Z"}}"#.utf8)
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                guard args.contains("-w") else { return (0, Data()) }
                let wCount = rec.keychainCalls.filter { $0.contains("-w") }.count
                return (0, wCount == 1 ? kcJSON1 : kcJSON2)
            },
            http: { req in
                rec.httpCalls.append(req)
                if rec.httpCalls.count == 1 { return (200, okBody, nil) }
                return (401, Data(), nil)
            },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        env.now = t0.addingTimeInterval(300)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)  // 캐시 401 → -w 재조회 → 새 토큰도 401 → 1800초 백오프
        let wAfter2 = rec.keychainCalls.filter { $0.contains("-w") }.count
        check("R1 캐시 토큰 401 후 재조회한 새 토큰도 401 이면 1800초 백오프·캐시 비움",
              wAfter2 == 2
              && rec.httpCalls.count == 3
              && r2.state.claudeKeychainToken == nil
              && r2.state.nextAt["claude"] == t0.addingTimeInterval(300 + 1800)
              && r2.providers.first?.note == "사용량 API 응답 401")
    }

    // 20) R2: 만료 토큰 + mdat 불변 시 여러 회 갱신해도 -w 미재호출, mdat 변경 또는 수동 갱신 뒤 재조회
    withFakeHome { home in
        let pastMs = Int64((t0.timeIntervalSince1970 - 60) * 1000)
        let futureMs = Int64((t0.timeIntervalSince1970 + 7200) * 1000)
        let expiredJSON = Data(#"{"claudeAiOauth":{"accessToken":"fake-exp-r2","expiresAt":\#(pastMs)}}"#.utf8)
        let freshJSON = Data(#"{"claudeAiOauth":{"accessToken":"fake-fresh-r2","expiresAt":\#(futureMs)}}"#.utf8)
        let okBody = Data(#"{"five_hour":{"utilization":25,"resets_at":"2026-12-30T09:00:00Z"}}"#.utf8)
        let mdat1 = Data("    \"mdat\"<timedate>=0x01 \"20261230070000Z\\000\"\n".utf8)
        let mdat2 = Data("    \"mdat\"<timedate>=0x02 \"20261230073000Z\\000\"\n".utf8)
        final class Box: @unchecked Sendable {
            var mdat: Data
            var secret: Data
            init(mdat: Data, secret: Data) { self.mdat = mdat; self.secret = secret }
        }
        let kc = Box(mdat: mdat1, secret: expiredJSON)
        let rec = UsageRecorder()
        var env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                return args.contains("-w") ? (0, kc.secret) : (0, kc.mdat)
            },
            http: { req in rec.httpCalls.append(req); return (200, okBody, nil) },
            isExecutable: { _ in false },
            realHome: true
        )
        let r1 = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)  // -w #1 (만료)
        env.now = t0.addingTimeInterval(300)
        let r2 = collectBuiltinUsage(env, state: r1.state, claudeDirect: true)      // mdat 동일 → -w 미호출
        env.now = t0.addingTimeInterval(600)
        let r3 = collectBuiltinUsage(env, state: r2.state, claudeDirect: true)      // mdat 동일 → -w 미호출
        let wBeforeChange = rec.keychainCalls.filter { $0.contains("-w") }.count
        // 수동 갱신 시 mdat 동일해도 -w 재조회
        var manual = r3.state
        manual.prepareManualRefresh()
        env.now = t0.addingTimeInterval(610)
        let r4 = collectBuiltinUsage(env, state: manual, claudeDirect: true)        // -w #2 (여전히 만료)
        let wAfterManual = rec.keychainCalls.filter { $0.contains("-w") }.count
        // mdat 변경 + 새 토큰 → 즉시 -w 재조회 후 200
        kc.mdat = mdat2
        kc.secret = freshJSON
        env.now = t0.addingTimeInterval(620)
        let r5 = collectBuiltinUsage(env, state: r4.state, claudeDirect: true)      // -w #3 → 200
        let wAfterMdat = rec.keychainCalls.filter { $0.contains("-w") }.count
        check("R2 만료 토큰 mdat 불변 시 -w 재호출 차단, 수동 갱신·mdat 변경 시 재조회",
              wBeforeChange == 1
              && wAfterManual == 2
              && wAfterMdat == 3
              && r3.providers.first?.note == "로그인 토큰 만료 — Claude Code 를 한 번 실행하면 갱신됩니다"
              && r5.providers.first?.session?.leftPct == 75
              && r5.state.claudeExpiredKeychainMdat == nil)
    }

    // 21) R3: 키체인 항목 조회가 시간초과(nil)면 캐시 유지, status 44(항목 없음)일 때만 캐시 제거
    withFakeHome { home in
        let exp = Int64((t0.timeIntervalSince1970 + 7200) * 1000)
        var initial = UsageState()
        initial.claudeKeychainToken = UsageState.CachedToken(token: "fake-keep-tok", expiresAtMs: Double(exp))
        let envTimeout = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in nil },
            http: { _ in nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let rTimeout = collectBuiltinUsage(envTimeout, state: initial, claudeDirect: true)
        let envNotFound = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { _, _, _, _ in nil },
            keychain: { _ in (44, Data()) },
            http: { _ in nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let rNotFound = collectBuiltinUsage(envNotFound, state: rTimeout.state, claudeDirect: true)
        check("R3 키체인 조회 시간초과(nil)는 캐시 유지, status 44 일 때만 캐시 제거",
              rTimeout.state.claudeKeychainToken?.token == "fake-keep-tok"
              && rNotFound.state.claudeKeychainToken == nil)
    }

    // 22) G3(a): Gemini 키체인 account=antigravity 만 있을 때 unified 먼저, 없을 때 antigravity 조회 후 agy 실행
    withFakeHome { home in
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in
                rec.runCalls.append(argv)
                return Data("Gemini Models\tFive Hour Limit Remaining\t77%\t2026-12-30T09:15:25Z\n".utf8)
            },
            keychain: { args in
                rec.keychainCalls.append(args)
                if args == ["find-generic-password", "-s", "gemini", "-a", "antigravity"] {
                    return (0, Data())
                }
                return (44, Data())
            },
            http: { _ in nil },
            isExecutable: { $0 == agyBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        let geminiCalls = rec.keychainCalls.filter { $0.contains("gemini") }
        check("G3(a) account=antigravity 만 있을 때 unified→antigravity 순 조회 후 agy 실행·값 채움",
              res.providers.map(\.provider) == ["gemini"]
              && res.providers[0].session?.leftPct == 77
              && res.providers[0].note == nil
              && rec.runCalls.count == 1
              && geminiCalls == [
                  ["find-generic-password", "-s", "gemini", "-a", "antigravity-unified"],
                  ["find-generic-password", "-s", "gemini", "-a", "antigravity"],
              ])
    }

    // 23) G3(b): Gemini 키체인 account=antigravity-unified 만 있을 때 두 번째 조회 없이 agy 실행
    withFakeHome { home in
        let agyBin = home.appendingPathComponent(".local/bin/agy").path
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in
                rec.runCalls.append(argv)
                return Data("Gemini Models\tWeekly Limit Remaining\t64%\t2027-01-03T00:00:00Z\n".utf8)
            },
            keychain: { args in
                rec.keychainCalls.append(args)
                if args == ["find-generic-password", "-s", "gemini", "-a", "antigravity-unified"] {
                    return (0, Data())
                }
                return (44, Data())
            },
            http: { _ in nil },
            isExecutable: { $0 == agyBin },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        let geminiCalls = rec.keychainCalls.filter { $0.contains("gemini") }
        check("G3(b) account=antigravity-unified 만 있을 때 두 번째 조회 없이 agy 실행·값 채움",
              res.providers.map(\.provider) == ["gemini"]
              && res.providers[0].weekly?.leftPct == 64
              && res.providers[0].note == nil
              && rec.runCalls.count == 1
              && geminiCalls == [["find-generic-password", "-s", "gemini", "-a", "antigravity-unified"]])
    }

    // 24) G3(d): agy 실행 파일이 없으면 Gemini 없음
    withFakeHome { home in
        let rec = UsageRecorder()
        let env = UsageEnv(
            home: home.path,
            environment: [:],
            now: t0,
            run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
            keychain: { args in
                rec.keychainCalls.append(args)
                if args.contains("gemini") { return (0, Data()) }
                return (44, Data())
            },
            http: { _ in nil },
            isExecutable: { _ in false },
            realHome: true
        )
        let res = collectBuiltinUsage(env, state: UsageState(), claudeDirect: true)
        check("G3(d) agy 실행 파일이 없으면 Gemini 없음·run 미호출",
              res.providers.isEmpty && rec.runCalls.isEmpty)
    }

    // 25) claudeDirectUsageEnabled: 끄면 자격 증명 파일·키체인·요청 함수를 한 번도 안 부르고, 켜면 기존대로 조회
    try withFakeHome { home in
        let futureMs = Int64((t0.timeIntervalSince1970 + 3600) * 1000)
        let credential = Data(#"{"claudeAiOauth":{"accessToken":"fake-toggle-token","expiresAt":\#(futureMs)}}"#.utf8)
        final class Reads: @unchecked Sendable { var paths: [String] = [] }
        for source in ["file", "keychain"] {
            let rec = UsageRecorder()
            let reads = Reads()
            let env = UsageEnv(
                home: home.path,
                environment: [:],
                now: t0,
                run: { argv, _, _, _ in rec.runCalls.append(argv); return nil },
                keychain: { args in rec.keychainCalls.append(args); return (0, args.contains("-w") ? credential : Data()) },
                http: { req in
                    rec.httpCalls.append(req)
                    return (200, Data(#"{"five_hour":{"utilization":20},"seven_day":{"utilization":5}}"#.utf8), nil)
                },
                isExecutable: { _ in false },
                realHome: true,
                readFile: { path in reads.paths.append(path); return source == "file" ? credential : nil }
            )
            var initial = UsageState()
            initial.claudeKeychainToken = UsageState.CachedToken(token: "old", expiresAtMs: nil)
            let off = collectBuiltinUsage(env, state: initial, claudeDirect: false)
            check("Claude 직접 조회 끔(\(source)): 파일 읽기·키체인·http 0회, Claude 숨김, 캐시 토큰 폐기",
                  off.providers.isEmpty && off.state.claudeKeychainToken == nil
                  && reads.paths.isEmpty && rec.keychainCalls.isEmpty && rec.httpCalls.isEmpty && rec.runCalls.isEmpty)
            let on = collectBuiltinUsage(env, state: off.state, claudeDirect: true)
            check("Claude 직접 조회 켬(\(source)): 기존대로 토큰을 읽어 조회",
                  on.providers.map(\.provider) == ["claude"]
                  && on.providers[0].session?.leftPct == 80 && on.providers[0].weekly?.leftPct == 95
                  && reads.paths == [home.appendingPathComponent(".claude/.credentials.json").path]
                  && rec.keychainCalls.count == (source == "file" ? 0 : 2)
                  && rec.httpCalls.count == 1
                  && rec.httpCalls[0].url?.absoluteString == "https://api.anthropic.com/api/oauth/usage"
                  && rec.httpCalls[0].value(forHTTPHeaderField: "Authorization") == "Bearer fake-toggle-token")
        }

        let url = home.appendingPathComponent("config.json")
        let created = try Config.load(from: url)
        try Config.update(at: url, .claudeDirectUsageEnabled(true))
        let enabled = try Config.load(from: url)
        try Data(#"{"custom":1}"#.utf8).write(to: url)
        let oldFile = try Config.load(from: url)
        check("claudeDirectUsageEnabled: 새 설정·키 없는 옛 설정은 꺼짐, 토글하면 저장됨",
              !created.claudeDirectUsageEnabled && enabled.claudeDirectUsageEnabled && !oldFile.claudeDirectUsageEnabled)
        let mainSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "main.swift"), encoding: .utf8)) ?? ""
        check("앱의 내장 조회 호출은 모두 설정값을 넘김",
              mainSource.components(separatedBy: "collectBuiltinUsage(").count - 1 == 2
              && mainSource.components(separatedBy: "claudeDirect: claudeDirect)").count - 1 == 2
              && mainSource.contains("let claudeDirect = config.claudeDirectUsageEnabled"))
    }
}

// 사용량 조회를 띄울지
func runs(running: Bool = false, configBroken: Bool = false, shown: [Block.Kind] = [.apps, .usage]) -> Bool {
    shouldRunUsage(running: running, configBroken: configBroken, shown: shown.map { ShownBlock(type: $0) })
}
check("명령이 비어도 내장 조회 실행", runs())
check("실행 중이면 건너뜀", !runs(running: true))
check("설정 오류·usage 블록 없음이면 실행 안 함", !runs(configBroken: true) && !runs(shown: [.apps]))

// 공급자 걸러내기 (hiddenProviders)
let allProviders = ["claude", "codex", "gemini"].map {
    Provider(provider: $0, label: $0.capitalized, available: true, session: nil, weekly: nil, tokens: nil)
}
check("끈 공급자 제외, 새 공급자는 기본 표시", visibleProviders(allProviders, hidden: ["codex"]).map(\.provider) == ["claude", "gemini"])
check("옛 설정(빈 hidden)은 전부 표시", visibleProviders(allProviders, hidden: []).map(\.provider) == ["claude", "codex", "gemini"])
check("전부 끄면 빈 목록 + 작은 안내, 로그인 AI 없으면 안내 문구",
      visibleProviders(allProviders, hidden: ["claude", "codex", "gemini"]).isEmpty
      && usageNotice(configBroken: false, totalProviders: 3, visibleProviders: 0, updated: true, failed: false) == "표시할 에이전트 없음"
      && usageNotice(configBroken: false, totalProviders: 3, visibleProviders: 1, updated: true, failed: false) == nil
      && usageNotice(configBroken: false, totalProviders: 0, visibleProviders: 0, updated: true, failed: false) == "— 로그인한 AI 없음"
      && usageNotice(configBroken: false, totalProviders: 0, visibleProviders: 0, updated: false, failed: false) == "— 읽는 중")
check("토글·명시 지정 시 목록에 없는 기존 id 유지",
      togglingHiddenProvider("codex", in: ["stale"]) == ["stale", "codex"]
      && togglingHiddenProvider("codex", in: ["stale", "codex"]) == ["stale"]
      && settingHiddenProvider("codex", hidden: true, in: ["stale", "codex"]) == ["stale", "codex"]
      && settingHiddenProvider("codex", hidden: false, in: ["stale", "codex"]) == ["stale"])

// 공급자 아이콘
func icon(_ id: String, _ label: String = "x", icons: [String: String] = [:], installed: Bool = true, bundled: Bool = true) -> IconSource {
    iconSource(for: Provider(provider: id, label: label, available: true, session: nil, weekly: nil, tokens: nil),
               icons: icons, badgeColors: 4, readable: { $0 == "/ok.png" }, installed: { _ in installed },
               bundledReadable: { _ in bundled })
}
check("아이콘 1순위 설정 파일", icon("claude", icons: ["claude": "/ok.png"]) == .file("/ok.png")
    && icon("cursor", "Grok", icons: ["cursor": "/ok.png"]) == .file("/ok.png"))
check("못 읽는 파일이면 설치된 앱", icon("claude", icons: ["claude": "/bad.png"]) == .app("com.anthropic.claudefordesktop"))
check("Grok 아이콘 우선순위: 설정 파일 > 번들 로고 > 글자 배지",
      icon("cursor", "Grok", icons: ["cursor": "/ok.png"], bundled: true) == .file("/ok.png")
      && icon("cursor", "Grok", icons: ["cursor": "/bad.png"], bundled: true) == .bundled("grok.svg")
      && icon("cursor", "Grok", bundled: true) == .bundled("grok.svg")
      && icon("cursor", "Grok", bundled: false) == .badge(letter: "G", color: "cursor".utf8.reduce(0) { $0 + Int($1) } % 4))
check("Claude·Codex·Gemini 아이콘 우선순위: 설정 파일 > 설치된 앱 > 번들 로고 > 글자 배지",
      icon("claude", "Claude", icons: ["claude": "/ok.png"], installed: true, bundled: true) == .file("/ok.png")
      && icon("claude", "Claude", icons: ["claude": "/bad.png"], installed: true, bundled: true) == .app("com.anthropic.claudefordesktop")
      && icon("claude", "Claude", installed: false, bundled: true) == .bundled("claude.svg")
      && icon("claude", "Claude", installed: false, bundled: false) == .badge(letter: "C", color: "claude".utf8.reduce(0) { $0 + Int($1) } % 4)
      && icon("codex", "Codex", installed: true, bundled: true) == .app("com.openai.codex")
      && icon("codex", "Codex", installed: false, bundled: true) == .bundled("codex.svg")
      && icon("codex", "Codex", installed: false, bundled: false) == .badge(letter: "C", color: "codex".utf8.reduce(0) { $0 + Int($1) } % 4)
      && icon("gemini", "Gemini", installed: true, bundled: true) == .app("com.google.GeminiMacOS")
      && icon("gemini", "Gemini", installed: false, bundled: true) == .bundled("gemini.svg")
      && icon("gemini", "Gemini", installed: false, bundled: false) == .badge(letter: "G", color: "gemini".utf8.reduce(0) { $0 + Int($1) } % 4))
let repoIconsDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("assets/icons")
check("번들용 공급자 SVG 4종 파일 존재 및 이미지 로드 가능",
      ["claude.svg", "codex.svg", "gemini.svg", "grok.svg"].allSatisfy { name in
          let path = repoIconsDir.appendingPathComponent(name).path
          return FileManager.default.fileExists(atPath: path) && NSImage(contentsOfFile: path) != nil
      })
check("앱이 없거나 모르는 공급자는 글자 배지", icon("ab", " grok") == .badge(letter: "G", color: (97 + 98) % 4)
    && icon("claude", "", installed: false, bundled: false) == .badge(letter: "?", color: 2))

// 표기
check("퍼센트", percentText(nil) == "—" && percentText(0) == "0%" && percentText(0.4) == "1% 미만" && percentText(99.9) == "99%")
check("토큰", [nil, 0, 9999, 66170118, 8763291367].map(tokenText) == ["—", "0", "9999", "6617만", "87.6억"])
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let day = Date(timeIntervalSince1970: 1_798_416_000)  // 2026-12-28 00:00 UTC
check("시각", timeText(nil) == "—" && timeText(day.addingTimeInterval(3600), now: day, calendar: utc) == "01:00"
    && timeText(day.addingTimeInterval(86400), now: day, calendar: utc) == "12월 29일 (화) 00:00")

// 실제 usageCommand 출력 모양(개인 정보 제거): billing 만 있음 / session·weekly 있음 / 셋 다 없음
let usageCommandFixture = try parse("""
[
  {
    "provider": "claude",
    "label": "Claude",
    "available": true,
    "plan": "max",
    "session": null,
    "weekly": {"leftPct": 89, "resetsAt": 1798966800000},
    "scoped": [{"id": "team", "label": "주간", "leftPct": 91, "resetsAt": 1798966800000}],
    "tokens": {"today": 1200000, "last30d": 350000000},
    "costUSD": {"today": 10.0, "yesterday": 20.0, "last30d": 300.0},
    "basis": {"session": "unknown", "weekly": "measured"}
  },
  {
    "provider": "codex",
    "label": "Codex",
    "available": true,
    "plan": null,
    "session": null,
    "weekly": null,
    "basis": {"session": "unknown", "weekly": "unknown"},
    "source": {},
    "tokens": {"today": 0, "last30d": 0},
    "costUSD": null,
    "note": "연결됨 · 최근 31일 토큰 기록 없음"
  },
  {
    "provider": "cursor",
    "label": "Grok",
    "available": true,
    "plan": "Premium",
    "session": null,
    "weekly": null,
    "tokens": {"today": 50000, "last30d": 1200000},
    "costUSD": null,
    "version": "2.0.25",
    "lastUsedAt": 1797648306544.0,
    "billing": {
      "cycleStart": 0,
      "cycleEnd": 1799113364000,
      "totalSpendUSD": 0,
      "includedSpendUSD": 0,
      "includedLimitUSD": 0,
      "includedRemainingUSD": 0,
      "bonusSpendUSD": 0,
      "bonusAvailable": false,
      "autoPercentUsed": 4.85373781148429,
      "apiPercentUsed": 4.85373781148429,
      "totalPercentUsed": 4.85373781148429,
      "limitReached": false,
      "source": "grok-cli"
    },
    "basis": {"session": "unknown", "weekly": "unknown"}
  },
  {
    "provider": "gemini",
    "label": "Gemini (agy)",
    "available": true,
    "plan": null,
    "session": {"leftPct": 92, "resetsAt": 1798532125000},
    "weekly": {"leftPct": 93, "resetsAt": 1798935078000},
    "billing": {"totalPercentUsed": 50, "cycleEnd": 1799113364000},
    "tokens": {"today": 100000, "last30d": 5000000},
    "costUSD": null,
    "version": "1.6.4",
    "credits": 0,
    "basis": {"session": "measured", "weekly": "measured"}
  },
  {
    "provider": "opencode-go",
    "label": "OpenCode Go",
    "available": false,
    "plan": null,
    "session": null,
    "weekly": null
  }
]
""")
check("실제 usageCommand 출력 모양: available 공급자 4개만 남음",
      usageCommandFixture.map(\.provider) == ["claude", "codex", "cursor", "gemini"])
check("billing 만 있음(Grok): 한도 100−totalPercentUsed 및 cycleEnd 초기화 시각",
      usageCommandFixture[2].meters.count == 1
      && usageCommandFixture[2].meters[0].name == "한도"
      && abs(usageCommandFixture[2].meters[0].leftPct - (100 - 4.85373781148429)) < 1e-9
      && percentText(usageCommandFixture[2].meters[0].leftPct) == "95%"
      && billingResetText(usageCommandFixture[2], now: day, calendar: utc) == "1월 5일 (화) 01:42")
check("session·weekly 있음: billing 이 같이 있어도 세션·주간만 쓰고 한도는 안 보임",
      usageCommandFixture[0].meters.map(\.name) == ["주간"]
      && billingResetText(usageCommandFixture[0], now: day, calendar: utc) == "—"
      && usageCommandFixture[3].meters.map(\.name) == ["세션", "주간"]
      && billingResetText(usageCommandFixture[3], now: day, calendar: utc) == "—")
check("셋 다 없음(Codex): 빈 meters 및 초기화 시각 —",
      usageCommandFixture[1].meters.isEmpty
      && resetText(usageCommandFixture[1].session, now: day, calendar: utc) == "—"
      && resetText(usageCommandFixture[1].weekly, now: day, calendar: utc) == "—"
      && billingResetText(usageCommandFixture[1], now: day, calendar: utc) == "—")
let clampedBilling = try parse("""
[{"provider":"x","label":"X","available":true,"billing":{"totalPercentUsed":125,"cycleEnd":0}},
 {"provider":"y","label":"Y","available":true,"billing":{"totalPercentUsed":-15,"cycleEnd":null}}]
""")
check("billing 범위 밖 % 는 0~100 으로 자르고 cycleEnd<=0 은 — 처리",
      clampedBilling[0].meters.map(\.leftPct) == [0]
      && billingResetText(clampedBilling[0], now: day, calendar: utc) == "—"
      && clampedBilling[1].meters.map(\.leftPct) == [100]
      && billingResetText(clampedBilling[1], now: day, calendar: utc) == "—")

// 설정
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dock-test-\(UUID().uuidString)")
let file = folder.appendingPathComponent("Snikt/config.json")
check("없으면 기본값으로 만듦", try Config.load(from: file) == Config() && FileManager.default.fileExists(atPath: file.path))
check("만든 파일을 다시 읽음", try Config.load(from: file) == Config())
try Data(#"{"usageCommand":["/bin/x","--json"],"icons":{"a":"/a.png"},"unknown":1}"#.utf8).write(to: file)
let partial = try Config.load(from: file)
check("빠진 키는 기본값", partial.blocks == Config().blocks && partial.usageCommand == ["/bin/x", "--json"] && partial.icons == ["a": "/a.png"]
    && partial.replaceSystemDock == false && partial.hiddenProviders.isEmpty)
try Data(#"{"blocks":"#.utf8).write(to: file)
check("깨진 파일은 오류, 덮어쓰지 않음", try message { _ = try Config.load(from: file) } != nil
    && Data(contentsOf: file) == Data(#"{"blocks":"#.utf8))
try Data(#"{"blocks":[{"type":"usage"},{"type":"apps","title":"일","apps":["a"],"color":1},{"type":"running"},{"type":"trash"}],"usageCommand":["/old"],"replaceSystemDock":true,"hiddenProviders":["codex","old"],"customExtra":42}"#.utf8).write(to: file)
let loadedRich = try Config.load(from: file)
check("blocks·replaceSystemDock·hiddenProviders 해석 (레거시 trash 자동 정리 포함)", loadedRich.blocks == [Block(type: .usage), Block(type: .apps, title: "일", apps: ["a"]), Block(type: .running)]
    && loadedRich.replaceSystemDock == true && loadedRich.hiddenProviders == ["codex", "old"])

// must 1 회귀 (1): 앱이 읽은 뒤 디스크를 손으로 고쳤을 때, 다시 읽기 전 부분 저장해도 디스크 최신 내용 유지
try Data(#"{"blocks":[{"type":"usage"},{"type":"apps","title":"일","apps":["a","diskAdded"],"color":1},{"type":"running"},{"type":"trash"}],"usageCommand":["/new"],"icons":{"claude":"/c.png"},"replaceSystemDock":true,"hiddenProviders":["codex","old"],"customExtra":42}"#.utf8).write(to: file)
let afterToggle = try Config.update(at: file, .hiddenProviders { togglingHiddenProvider("gemini", in: $0) })
let reloadedAfterToggle = try Config.load(from: file)
let rawAfterToggle = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
let rawBlocksAfterToggle = rawAfterToggle?["blocks"] as? [[String: Any]]
check("must 1 회귀(디스크 최신 유지): 에이전트 토글이 usageCommand·icons·blocks·모르는 키를 덮어쓰지 않음",
      afterToggle.hiddenProviders == ["codex", "old", "gemini"]
      && reloadedAfterToggle.usageCommand == ["/new"]
      && reloadedAfterToggle.icons == ["claude": "/c.png"]
      && reloadedAfterToggle.blocks[1].apps == ["a", "diskAdded"]
      && (rawAfterToggle?["customExtra"] as? Int) == 42
      && (rawBlocksAfterToggle?[1]["color"] as? Int) == 1)

// must 1 회귀 (2): blocks 편집은 디스크 최신 blocks 에 적용되고 블록 안 모르는 키("color":1)도 남김
let afterBlocksEdit = try Config.update(at: file, .blocks { pinApp("com.new.app", into: $0, blockIndex: 1, before: nil) })
let rawAfterBlocks = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
let rawBlocksAfterEdit = rawAfterBlocks?["blocks"] as? [[String: Any]]
check("must 1 회귀(블록 편집 + 블록 내 모르는 키 보존): 디스크의 diskAdded 유지 + 새 앱 추가 + color 보존",
      afterBlocksEdit.blocks[1].apps == ["a", "diskAdded", "com.new.app"]
      && (rawBlocksAfterEdit?[1]["color"] as? Int) == 1
      && (rawAfterBlocks?["usageCommand"] as? [String]) == ["/new"])

// should 2: 앱이 떠 있는 동안 config.json 이 사라져도 다음 편집은 메모리의 설정(fallback)을 바탕으로 저장
try FileManager.default.removeItem(at: file)
let memoryConfig = afterBlocksEdit
let afterMissingEdit = try Config.update(at: file, fallback: memoryConfig, .hiddenProviders {
    settingHiddenProvider("claude", hidden: true, in: $0)
})
let reloadedAfterMissing = try Config.load(from: file)
check("should 2: config.json 이 없어진 뒤 편집해도 기본값이 아니라 메모리 설정을 바탕으로 저장",
      FileManager.default.fileExists(atPath: file.path)
      && afterMissingEdit.usageCommand == ["/new"]
      && afterMissingEdit.icons == ["claude": "/c.png"]
      && afterMissingEdit.replaceSystemDock == true
      && afterMissingEdit.blocks == memoryConfig.blocks
      && afterMissingEdit.hiddenProviders == ["codex", "old", "gemini", "claude"]
      && reloadedAfterMissing == afterMissingEdit)

// must 1 회귀 (3): 문법 오류뿐 아니라 잘못된 type·자료형 파일에도 저장 중단 및 비덮어쓰기
for badJSON in [#"{"blocks":"#, #"{"blocks":[{"type":"clock"}]}"#, #"{"usageCommand":"/not-array"}"#] {
    let rawBad = Data(badJSON.utf8)
    try rawBad.write(to: file)
    check("must 1 회귀(잘못된 설정 비덮어쓰기): \(badJSON)",
          try message { _ = try Config.update(at: file, fallback: loadedRich, .replaceSystemDock(false)) } != nil
          && Data(contentsOf: file) == rawBad)
}

// must 3 회귀: 복구 파일 원자적 저장 + 기존 정상 파일 비덮어쓰기 + 0바이트·깨진 복구 파일 시 숨김 중단 및 파일 보존
let restoreFile = folder.appendingPathComponent("Snikt/dock-restore.json")
let firstSaved = DockDefaults(autohide: false, autohideDelay: nil)
check("복구 파일 첫 저장(임시 파일 정리 포함)",
      try saveDockRestore(firstSaved, to: restoreFile) == true
      && loadDockRestore(from: restoreFile) == firstSaved
      && (try FileManager.default.contentsOfDirectory(atPath: restoreFile.deletingLastPathComponent().path).filter { $0.hasPrefix(".dock-restore-") }.isEmpty))
check("복구 파일이 이미 있으면 덮어쓰지 않음", try saveDockRestore(DockDefaults(autohide: true, autohideDelay: 1000), to: restoreFile) == false
    && loadDockRestore(from: restoreFile) == firstSaved)
let validPlan = try prepareDockHide(current: DockDefaults(autohide: true, autohideDelay: 1000), restoreURL: restoreFile)
check("must 3 회귀: 정상 기존 복구 파일은 유지하며 숨김 계획 진행", try validPlan.snapshotToSave == nil && validPlan.commands.isEmpty
    && loadDockRestore(from: restoreFile) == firstSaved)
try Data().write(to: restoreFile)
check("must 3 회귀: 0바이트 복구 파일이면 숨김 중단하고 파일을 지우지 않음",
      try message { _ = try prepareDockHide(current: firstSaved, restoreURL: restoreFile) } != nil
      && FileManager.default.fileExists(atPath: restoreFile.path)
      && Data(contentsOf: restoreFile).isEmpty)
let corruptRestore = Data("{bad".utf8)
try corruptRestore.write(to: restoreFile)
check("must 3 회귀: 깨진 JSON 복구 파일이면 숨김 중단하고 원본 보존",
      try message { _ = try prepareDockHide(current: firstSaved, restoreURL: restoreFile) } != nil
      && Data(contentsOf: restoreFile) == corruptRestore)

// nit 4: 복구 결과에서 파일 없음(.noFile)과 실패(.failed)를 구분
var ranRestoreCommands: [[String]] = []
let failedCorruptOutcome = performDockRestore(restoreURL: restoreFile, hasPreferenceKey: { _ in true }, execute: { ranRestoreCommands.append($0) })
let isFailedCorrupt: Bool = if case .failed = failedCorruptOutcome { true } else { false }
check("nit 4: 깨진 복구 파일은 .failed 를 돌려주고 파일을 남김",
      isFailedCorrupt && ranRestoreCommands.isEmpty && FileManager.default.fileExists(atPath: restoreFile.path))
try FileManager.default.removeItem(at: restoreFile)
let noFileOutcome = performDockRestore(restoreURL: restoreFile, hasPreferenceKey: { _ in true }, execute: { ranRestoreCommands.append($0) })
let isNoFile: Bool = if case .noFile = noFileOutcome { true } else { false }
check("nit 4: 복구 파일이 없으면 .noFile", isNoFile && ranRestoreCommands.isEmpty)
_ = try saveDockRestore(DockDefaults(autohide: false, autohideDelay: nil), to: restoreFile)
let restoredOutcome = performDockRestore(restoreURL: restoreFile, hasPreferenceKey: { _ in false }, execute: { ranRestoreCommands.append($0) })
let isRestored: Bool = if case .restored = restoredOutcome { true } else { false }
check("nit 4: 정상 복구 시 없는 키 delete 는 건너뛰고 파일을 지운 뒤 .restored",
      isRestored
      && !FileManager.default.fileExists(atPath: restoreFile.path)
      && ranRestoreCommands == [
          ["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "false"],
          ["/usr/bin/killall", "Dock"],
      ])
try Data(#"{"blocks":[{"type":"clock"}]}"#.utf8).write(to: file)
check("모르는 블록 종류는 오류", message { _ = try Config.load(from: file) } != nil)

// appearance 파싱·클램프·오류·부분 저장 검증
try Data(#"{"usageCommand":["/bin/x"]}"#.utf8).write(to: file)
check("appearance 생략 시 기본값(44, 1.0, bottom)", try Config.load(from: file).appearance == Appearance(iconSize: 44, opacity: 1.0, position: .bottom))
try Data(#"{"appearance":{"iconSize":12,"opacity":5.0,"position":"left","extraKey":"keep"},"topExtra":7}"#.utf8).write(to: file)
let clampedLoaded = try Config.load(from: file)
check("appearance 범위 밖 수는 끝값(32~96, 0.2~1.0)으로 맞춤",
      clampedLoaded.appearance == Appearance(iconSize: 32, opacity: 1.0, position: .left))
try Data(#"{"appearance":{"iconSize":200,"opacity":-1,"position":"top"}}"#.utf8).write(to: file)
check("appearance 상한·하한 반대쪽 클램프",
      try Config.load(from: file).appearance == Appearance(iconSize: 96, opacity: 0.2, position: .top))
try Data(#"{"appearance":{"position":"center"}}"#.utf8).write(to: file)
check("모르는 position 은 설정 오류", message { _ = try Config.load(from: file) } != nil)
try Data(#"{"appearance":{"iconSize":48,"opacity":0.8,"position":"right","extraKey":"keep"},"topExtra":7}"#.utf8).write(to: file)
let updatedAppearance = try Config.update(at: file, .appearance { var a = $0; a.opacity = 0.5; return a })
let rawAfterAppearance = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
let rawAppearanceObj = rawAfterAppearance?["appearance"] as? [String: Any]
check("Config.update(.appearance) 저장 및 최상위·appearance 내부 모르는 키 보존",
      updatedAppearance.appearance == Appearance(iconSize: 48, opacity: 0.5, position: .right)
      && (rawAfterAppearance?["topExtra"] as? Int) == 7
      && (rawAppearanceObj?["extraKey"] as? String) == "keep")
check("위치를 바꿔도 대체 모드 숨김 판정은 그대로 유지",
      DockPosition.allCases.allSatisfy { _ in dockSyncAction(replaceSystemDock: true, hasRestoreFile: true) == .hide })

// 앱 폴더: 혼합 JSON·폴더 안 폴더 오류·모르는 키 보존·중심 50% 위/사이 판정·2×2 미리보기·1개 해제/0개 삭제(미설치 포함)·유일성·Finder 금지·running 제외·펼친 판 5열/60% 스크롤/동작 줄이기
try Data(#"{"blocks":[{"type":"apps","apps":["com.apple.finder",{"folder":"도구","apps":["com.a","com.b","missing"],"customColor":"mint","rank":3}]},{"type":"running"}]}"#.utf8).write(to: file)
let folderLoaded = try Config.load(from: file)
check("앱 폴더 JSON 해석 및 기본값 이름",
      folderLoaded.blocks[0].apps == [
          .app("com.apple.finder"),
          .folder(AppFolder(name: "도구", apps: ["com.a", "com.b", "missing"],
                            extraFields: ["customColor": .string("mint"), "rank": .int(3)])),
      ])

// 폴더 안 폴더는 설정 오류
try Data(#"{"blocks":[{"type":"apps","apps":[{"folder":"바깥","apps":[{"folder":"안쪽","apps":["com.a"]}]}]}]}"#.utf8).write(to: file)
check("폴더 안 폴더는 설정 오류", message { _ = try Config.load(from: file) } != nil)

// 폴더 객체 안 모르는 키 보존 (이름 변경·앱 추가 뒤에도 유지)
try Data(#"{"blocks":[{"type":"apps","apps":["com.apple.finder",{"folder":"도구","apps":["com.a","com.b"],"customColor":"mint","nested":{"ok":true}}]}]}"#.utf8).write(to: file)
_ = try Config.update(at: file, .blocks {
    let renamed = renameFolder(to: "개발 도구", in: $0, blockIndex: 0, target: .folder(index: 1, firstAppID: "com.a"))
    return putAppInFolder("com.c", into: renamed, blockIndex: 0, target: .folder(index: 1, firstAppID: "com.a"))
})
let rawAfterFolderUpdate = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
let rawFolderBlocks = rawAfterFolderUpdate?["blocks"] as? [[String: Any]]
let rawFolderItems = rawFolderBlocks?[0]["apps"] as? [Any]
let rawFolderDict = rawFolderItems?[1] as? [String: Any]
check("폴더 편집·이름 변경 후 폴더 객체 내 모르는 키(customColor·nested) 보존",
      (rawFolderDict?["folder"] as? String) == "개발 도구"
      && (rawFolderDict?["apps"] as? [String]) == ["com.a", "com.b", "com.c"]
      && (rawFolderDict?["customColor"] as? String) == "mint"
      && ((rawFolderDict?["nested"] as? [String: Any])?["ok"] as? Bool) == true)

// 같은 이름 폴더 두 개 허용 + 개별 이름 변경
let twinFolders: [Block] = [Block(type: .apps, apps: [
    .folder(AppFolder(name: "폴더", apps: ["a1", "a2"])),
    .folder(AppFolder(name: "폴더", apps: ["b1", "b2"])),
])]
let renamedSecondTwin = renameFolder(to: "둘째", in: twinFolders, blockIndex: 0, target: .folder(index: 1, firstAppID: "b1"))
check("같은 이름('폴더') 허용 및 특정 폴더만 이름 변경, 빈 이름은 기본값 '폴더'",
      renamedSecondTwin[0].apps == [
          .folder(AppFolder(name: "폴더", apps: ["a1", "a2"])),
          .folder(AppFolder(name: "둘째", apps: ["b1", "b2"])),
      ]
      && renameFolder(to: "   ", in: renamedSecondTwin, blockIndex: 0, target: .folder(index: 1, firstAppID: "b1"))[0].apps?[1]
         == .folder(AppFolder(name: "폴더", apps: ["b1", "b2"])))

// 놓기 판정: 대상 아이콘 가운데 50% 안이면 .onto("위"), 그 밖(가장자리 25%)은 .move("사이"), Finder 는 "위" 불가
let folderDropAreas = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 8, width: 220, height: 64), icons: [
    .init(appID: "com.apple.finder", midX: 130, midY: 40, length: 40),
    .init(appID: "com.apple.Safari", midX: 190, midY: 40, length: 40),
    .init(target: .folder(index: 2, firstAppID: "com.a"), midX: 250, midY: 40, length: 40, acceptsFolderDrop: true),
])]
check("놓기 판정: 가운데 50%(±10pt)는 위(.onto), 바깥 25%는 사이(.move), Finder 위/Finder 끌기는 폴더 불가",
      classifyDrop(point: CGPoint(x: 190, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .onto(blockIndex: 0, target: .app("com.apple.Safari"))
      && classifyDrop(point: CGPoint(x: 180, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .onto(blockIndex: 0, target: .app("com.apple.Safari"))
      && classifyDrop(point: CGPoint(x: 200, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .onto(blockIndex: 0, target: .app("com.apple.Safari"))
      && classifyDrop(point: CGPoint(x: 179, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .move(blockIndex: 0, beforeAppID: "com.apple.Safari")
      && classifyDrop(point: CGPoint(x: 201, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .moveBeforeTarget(blockIndex: 0, before: .folder(index: 2, firstAppID: "com.a"))
      && classifyDrop(point: CGPoint(x: 250, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .onto(blockIndex: 0, target: .folder(index: 2, firstAppID: "com.a"))
      && classifyDrop(point: CGPoint(x: 130, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: true) == .move(blockIndex: 0, beforeAppID: "com.apple.finder")
      && classifyDrop(point: CGPoint(x: 190, y: 40), barFrame: barRect, appsBlocks: folderDropAreas, removable: false, canFolderDrop: false) == .move(blockIndex: 0, beforeAppID: "com.apple.Safari"))

// 유일성(폴더에 넣으면 바깥/다른 폴더에서 빠짐) + Finder 금지 + 1개 남으면 해제(미설치 앱도 개수에 포함) + 0개면 폴더 삭제
let folderEditStart: [Block] = [
    Block(type: .apps, apps: [
        "com.apple.finder", "com.apple.Safari", "com.apple.Terminal",
        "com.dev.a", .folder(AppFolder(name: "기존", apps: ["com.dev.b", "missing"])),
    ]),
    Block(type: .running),
]
let madeFolder = putAppInFolder("com.dev.a", into: folderEditStart, blockIndex: 0, target: .app("com.apple.Safari"))
check("앱을 Safari 위에 놓으면 기본 이름 '폴더' 생성 + 기존 자리에서 빠져 한 곳에만 존재",
      madeFolder[0].apps == [
          .app("com.apple.finder"),
          .folder(AppFolder(name: "폴더", apps: ["com.apple.Safari", "com.dev.a"])),
          .app("com.apple.Terminal"),
          .folder(AppFolder(name: "기존", apps: ["com.dev.b", "missing"])),
      ]
      && putAppInFolder("com.apple.finder", into: folderEditStart, blockIndex: 0, target: .app("com.apple.Safari")) == folderEditStart
      && putAppInFolder("com.apple.Safari", into: folderEditStart, blockIndex: 0, target: .app("com.apple.finder")) == folderEditStart
      && createNewFolder(with: "com.apple.finder", in: folderEditStart) == folderEditStart)

// 미설치 앱 포함 폴더("com.dev.b", "missing")는 설정에 2개이므로 유지되고, com.dev.b 를 다른 폴더로 옮기면 1개("missing")만 남아 폴더가 풀림
let movedFromWithMissing = putAppInFolder("com.dev.b", into: madeFolder, blockIndex: 0, target: .folder(index: 1, firstAppID: "com.apple.Safari"))
check("미설치 앱도 설정 개수로 세며, 앱이 빠져 1개만 남으면 폴더를 풀어 제자리에 둠",
      movedFromWithMissing[0].apps == [
          .app("com.apple.finder"),
          .folder(AppFolder(name: "폴더", apps: ["com.apple.Safari", "com.dev.a", "com.dev.b"])),
          .app("com.apple.Terminal"),
          .app("missing"),
      ])

// 폴더에서 빼기 및 1개 남을 때 해제, 0개 남을 때 폴더 삭제
let afterExtractOne = extractAppFromFolder("com.dev.b", in: movedFromWithMissing)
let afterExtractTwo = extractAppFromFolder("com.dev.a", in: afterExtractOne)
check("폴더에서 빼기: 2개 남으면 폴더 유지+뒤에 배치, 1개 남으면 폴더 해제+제자리 배치",
      afterExtractOne[0].apps == [
          .app("com.apple.finder"),
          .folder(AppFolder(name: "폴더", apps: ["com.apple.Safari", "com.dev.a"])),
          .app("com.dev.b"),
          .app("com.apple.Terminal"),
          .app("missing"),
      ]
      && afterExtractTwo[0].apps == [
          .app("com.apple.finder"),
          .app("com.apple.Safari"),
          .app("com.dev.a"),
          .app("com.dev.b"),
          .app("com.apple.Terminal"),
          .app("missing"),
      ])
let singleFolder = createNewFolder(with: "com.apple.Safari", in: [Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari"])])
check("새 폴더에 넣기 뒤 유일한 앱을 삭제하면 0개 폴더는 사라짐",
      singleFolder[0].apps == [.app("com.apple.finder"), .folder(AppFolder(name: "폴더", apps: ["com.apple.Safari"]))]
      && removePinnedApp("com.apple.Safari", from: singleFolder)[0].apps == [.app("com.apple.finder")])

// 2×2 미리보기(앞에서부터 설치된 앱 4개) 및 running 블록에서 폴더 안 앱 제외
let previewFolder = AppFolder(name: "많음", apps: ["missing1", "p1", "p2", "missing2", "p3", "p4", "p5"])
check("폴더 겉모양은 앞에서부터 설치된 앱 4개만 순서대로 선택",
      previewFolderApps(in: previewFolder, installed: { !$0.hasPrefix("missing") }) == ["p1", "p2", "p3", "p4"])
let shownWithFolder = blocksToShow(
    [Block(type: .apps, apps: ["top", .folder(previewFolder)]), Block(type: .running)],
    running: ["p2", "unpinnedRun"],
    installed: { !$0.hasPrefix("missing") }
)
check("실행 중 앱 목록(running)은 폴더 안 앱(p2)도 고정된 앱으로 쳐서 제외",
      shownWithFolder.first(where: { $0.type == .running })?.apps == [AppEntry(id: "unpinnedRun", running: true)])

// 펼친 판 5열, 화면 높이 60% 초과 스크롤, 동작 줄이기 효과 시간
let compactLayout = folderPanelLayout(itemCount: 7, screen: screen, visible: visibleWithMenuAndBottomDock,
                                      anchorRect: CGRect(x: 200, y: 80, width: 44, height: 44),
                                      barFrame: CGRect(x: 100, y: 78, width: 400, height: 64), position: .bottom)
let hugeLayout = folderPanelLayout(itemCount: 45, screen: screen, visible: visibleWithMenuAndBottomDock,
                                   anchorRect: CGRect(x: 200, y: 80, width: 44, height: 44),
                                   barFrame: CGRect(x: 100, y: 78, width: 400, height: 64), position: .bottom)
check("펼친 판 5열 배치, 화면 높이 60%(480pt) 초과 시 스크롤 전환, 동작 줄이기 애니메이션 시간",
      compactLayout.columns == 5 && compactLayout.rows == 2 && !compactLayout.isScrollable && compactLayout.frame.height < 480
      && hugeLayout.columns == 5 && hugeLayout.rows == 9 && hugeLayout.isScrollable && hugeLayout.frame.height == 480
      && visibleWithMenuAndBottomDock.contains(hugeLayout.frame)
      && DockMotion(reduceMotion: false).popupOpenDuration == 0.18
      && DockMotion(reduceMotion: true).popupOpenDuration == 0)

let motionOn = DockMotion(reduceMotion: false)
let motionOff = DockMotion(reduceMotion: true)
check("Dock 모션: 동작 줄이기 시 모든 전환·튕김·개폐·서랍 애니메이션 생략 및 4방향 안쪽 튕김 벡터",
      motionOn.isEnabled && !motionOff.isEnabled
      && motionOff.dragShiftDuration == 0 && motionOff.popupOpenDuration == 0 && motionOff.popupCloseDuration == 0
      && motionOff.coldLaunchBounceDuration == 0 && motionOff.runningBounceDuration == 0
      && motionOff.positionExitDuration == 0 && motionOff.positionEnterDuration == 0 && motionOff.sizeTransitionDuration == 0
      && motionOff.drawerOpenCloseDuration == 0 && motionOff.drawerPageSlideDuration == 0 && motionOff.drawerDragShiftDuration == 0
      && motionOn.drawerOpenCloseDuration == 0.20 && motionOn.drawerPageSlideDuration > 0 && motionOn.drawerDragShiftDuration > 0
      && motionOn.dragShiftDuration > 0 && motionOn.popupOpenDuration > motionOn.popupCloseDuration
      && motionOn.coldLaunchBounceDuration > motionOn.runningBounceDuration
      && inwardBounceVector(for: .bottom, amplitude: 12, isFlipped: false) == CGVector(dx: 0, dy: 12)
      && inwardBounceVector(for: .top, amplitude: 12, isFlipped: false) == CGVector(dx: 0, dy: -12)
      && inwardBounceVector(for: .left, amplitude: 12, isFlipped: false) == CGVector(dx: 12, dy: 0)
      && inwardBounceVector(for: .right, amplitude: 12, isFlipped: false) == CGVector(dx: -12, dy: 0)
      && edgeOffsetRect(CGRect(x: 100, y: 100, width: 50, height: 50), toward: .bottom, distance: 10).origin == CGPoint(x: 100, y: 90)
      && edgeOffsetRect(CGRect(x: 100, y: 100, width: 50, height: 50), toward: .right, distance: 10).origin == CGPoint(x: 110, y: 100))

let verticalFolderAreas = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 8, y: 300, width: 64, height: 180), icons: [
    .init(appID: "com.apple.finder", midX: 40, midY: 450, length: 40),
    .init(appID: "com.apple.Safari", midX: 40, midY: 390, length: 40),
])]
let topFolderLayout = folderPanelLayout(itemCount: 3, screen: screen, visible: visibleWithMenuAndBottomDock,
                                        anchorRect: CGRect(x: 300, y: 710, width: 44, height: 44),
                                        barFrame: CGRect(x: 100, y: 702, width: 400, height: 64), position: .top)
let leftFolderLayout = folderPanelLayout(itemCount: 3, screen: screen, visible: visibleWithMenuAndBottomDock,
                                         anchorRect: CGRect(x: 18, y: 390, width: 44, height: 44),
                                         barFrame: CGRect(x: 8, y: 270, width: 64, height: 300), position: .left)
let rightFolderLayout = folderPanelLayout(itemCount: 3, screen: screen, visible: visibleWithMenuAndBottomDock,
                                          anchorRect: CGRect(x: 938, y: 390, width: 44, height: 44),
                                          barFrame: CGRect(x: 928, y: 270, width: 64, height: 300), position: .right)
check("세로 배치 중심 50% 폴더 놓기(.onto) 및 상·좌·우 펼친 판 화면 안쪽 배치",
      classifyDrop(point: CGPoint(x: 40, y: 390), barFrame: leftBarRect, appsBlocks: verticalFolderAreas, removable: true, position: .left)
          == .onto(blockIndex: 0, target: .app("com.apple.Safari"))
      && classifyDrop(point: CGPoint(x: 40, y: 405), barFrame: leftBarRect, appsBlocks: verticalFolderAreas, removable: true, position: .left)
          == .move(blockIndex: 0, beforeAppID: "com.apple.Safari")
      && topFolderLayout.frame.maxY <= 702 - 10 && visibleWithMenuAndBottomDock.contains(topFolderLayout.frame)
      && leftFolderLayout.frame.minX >= 72 + 10 && visibleWithMenuAndBottomDock.contains(leftFolderLayout.frame)
      && rightFolderLayout.frame.maxX <= 928 - 10 && visibleWithMenuAndBottomDock.contains(rightFolderLayout.frame))

// 앱 서랍: 루트+1단계 하위 폴더 수집·중복 번들ID 제거, 7×5 및 작은 화면 축소, 검색 부분 일치, 순서/폴더/1개 해제/쪽 끝 이동, drawer.json 저장·새 앱 끝 추가·깨진 파일 비덮어쓰기
let drawerScanTemp = FileManager.default.temporaryDirectory.appendingPathComponent("drawer-scan-\(UUID().uuidString)")
let rootA = drawerScanTemp.appendingPathComponent("AppsA")
let rootB = drawerScanTemp.appendingPathComponent("AppsB")
try FileManager.default.createDirectory(at: rootA.appendingPathComponent("Safari.app"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: rootA.appendingPathComponent("Utilities/Terminal.app"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: rootA.appendingPathComponent("Utilities/Deep/TooDeep.app"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: rootB.appendingPathComponent("DuplicateSafari.app"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: rootB.appendingPathComponent("Calculator.app"), withIntermediateDirectories: true)
let fakeBundles: [String: (bundleID: String, name: String, rawName: String)] = [
    "Safari.app": ("com.apple.Safari", "사파리", "Safari"),
    "Terminal.app": ("com.apple.Terminal", "터미널", "Terminal"),
    "TooDeep.app": ("com.deep.App", "깊은앱", "TooDeep"),
    "DuplicateSafari.app": ("com.apple.Safari", "중복사파리", "DuplicateSafari"),
    "Calculator.app": ("com.apple.calculator", "계산기", "Calculator"),
]
let scannedApps = discoverDrawerApps(roots: [rootA, rootB]) { fakeBundles[$0.lastPathComponent] }
try FileManager.default.removeItem(at: drawerScanTemp)
check("앱 서랍 수집: 루트와 바로 아래 하위 폴더만 포함(2단계 하위 제외) + 같은 번들 ID 는 한 번만",
      scannedApps.map(\.bundleID) == ["com.apple.calculator", "com.apple.Safari", "com.apple.Terminal"]
      && scannedApps.first(where: { $0.bundleID == "com.apple.Safari" })?.name == "사파리")

let desktopMetrics = drawerGridMetrics(screenSize: CGSize(width: 1512, height: 982))
let smallMetrics = drawerGridMetrics(screenSize: CGSize(width: 800, height: 520))
check("앱 서랍 격자: 표준 화면 7열×5행(35칸), 작은 화면은 열·행 수 자동 축소",
      desktopMetrics.columns == 7 && desktopMetrics.rows == 5 && desktopMetrics.pageCapacity == 35
      && smallMetrics.columns < 7 && smallMetrics.rows < 5
      && smallMetrics.columns >= 3 && smallMetrics.rows >= 2)

let paged40 = paginateDrawerItems(Array(0..<40), pageCapacity: desktopMetrics.pageCapacity)
check("앱 서랍 쪽 분할: 35개 + 5개 및 빈 목록 안전 처리",
      paged40.count == 2 && paged40[0].count == 35 && paged40[1].count == 5
      && paginateDrawerItems([Int](), pageCapacity: 35) == [[]])

let drawerCatalog = Dictionary(uniqueKeysWithValues: scannedApps.map { ($0.bundleID, $0) })
let sampleDrawerItems: [PinnedItem] = [
    .folder(AppFolder(name: "도구", apps: ["com.apple.Terminal", "com.apple.calculator"])),
    .app("com.apple.Safari"),
]
check("앱 서랍 검색: 이름·영문 번들명 부분 일치 및 첫 결과 순서 유지",
      filterDrawerApps(items: sampleDrawerItems, catalog: drawerCatalog, query: "터미").map(\.bundleID) == ["com.apple.Terminal"]
      && filterDrawerApps(items: sampleDrawerItems, catalog: drawerCatalog, query: "calc").map(\.bundleID) == ["com.apple.calculator"]
      && filterDrawerApps(items: sampleDrawerItems, catalog: drawerCatalog, query: "a").first?.bundleID == "com.apple.Terminal"
      && filterDrawerApps(items: sampleDrawerItems, catalog: drawerCatalog, query: "   ").isEmpty)

let reconciled = reconciledDrawerItems(
    saved: [
        .app("com.apple.Safari"),
        .folder(AppFolder(name: "유틸", apps: ["com.apple.Terminal", "com.removed.App"])),
    ],
    discoveredIDs: ["com.apple.calculator", "com.apple.Safari", "com.apple.Terminal", "com.brand.New"]
)
check("앱 서랍 배치 정합성: 삭제된 앱 제거로 1개 남은 폴더 자동 해제 + 새로 설치된 앱은 끝에 추가",
      reconciled == [.app("com.apple.Safari"), .app("com.apple.Terminal"), .app("com.apple.calculator"), .app("com.brand.New")])

let afterDrawerFolder = applyDrawerFolderDrop(items: reconciled, draggedIndex: 3, onto: 0)
let afterDrawerExtract = extractAppFromDrawerFolder(appID: "com.brand.New", folderIndex: 0, in: afterDrawerFolder)
let afterDrawerReorder = applyDrawerReorder(items: afterDrawerExtract, from: 3, to: 1)
let cell0 = drawerCellFrame(slotIndex: 0, metrics: desktopMetrics)
let cell1 = drawerCellFrame(slotIndex: 1, metrics: desktopMetrics)
check("앱 서랍 끌기 판정(위=폴더·사이=순서 이동)·폴더 1개 남을 때 해제·쪽 끝 넘김",
      afterDrawerFolder.first == .folder(AppFolder(name: "폴더", apps: ["com.apple.Safari", "com.brand.New"]))
      && afterDrawerExtract == [.app("com.apple.Safari"), .app("com.brand.New"), .app("com.apple.Terminal"), .app("com.apple.calculator")]
      && afterDrawerReorder == [.app("com.apple.Safari"), .app("com.apple.calculator"), .app("com.brand.New"), .app("com.apple.Terminal")]
      && classifyDrawerDrop(flippedPoint: CGPoint(x: cell1.midX, y: cell1.minY + 44), pageIndex: 0, pageItemCount: 4, totalItemCount: 4,
                            metrics: desktopMetrics, draggedGlobalIndex: 0, canAcceptFolderDrop: { _ in true }) == .intoFolder(targetGlobalIndex: 1)
      && classifyDrawerDrop(flippedPoint: CGPoint(x: cell0.minX + 4, y: cell0.minY + 44), pageIndex: 0, pageItemCount: 4, totalItemCount: 4,
                            metrics: desktopMetrics, draggedGlobalIndex: 2, canAcceptFolderDrop: { _ in true }) == .reorder(toGlobalIndex: 0)
      && drawerEdgePageTurn(x: 20, screenWidth: 1440, currentPage: 1, pageCount: 3) == 0
      && drawerEdgePageTurn(x: 1420, screenWidth: 1440, currentPage: 1, pageCount: 3) == 2
      && drawerEdgePageTurn(x: 700, screenWidth: 1440, currentPage: 1, pageCount: 3) == nil)

let drawerTempDir = FileManager.default.temporaryDirectory.appendingPathComponent("drawer-json-\(UUID().uuidString)")
let drawerFile = drawerTempDir.appendingPathComponent("Snikt/drawer.json")
check("drawer.json 이 없으면 nil 반환", try DrawerConfig.load(from: drawerFile) == nil)
try DrawerConfig.save(items: sampleDrawerItems, to: drawerFile)
check("drawer.json 저장 및 재읽기", try DrawerConfig.load(from: drawerFile)?.items == sampleDrawerItems)
let brokenDrawerRaw = Data(#"{"items":[{"folder":"중첩","apps":[{"folder":"안쪽","apps":["x"]}]}]}"#.utf8)
try brokenDrawerRaw.write(to: drawerFile)
check("깨진 drawer.json(중첩 폴더 포함)은 읽기 오류이며 저장 시 덮어쓰지 않음",
      try message { _ = try DrawerConfig.load(from: drawerFile) } != nil
      && message { try DrawerConfig.save(items: sampleDrawerItems, to: drawerFile) } != nil
      && Data(contentsOf: drawerFile) == brokenDrawerRaw)
try FileManager.default.removeItem(at: drawerTempDir)
try FileManager.default.removeItem(at: folder)

// 명령 실행
// 리뷰 #4198 회귀 시험 (must 2, should 3, should 4)
do {
    let f1 = AppFolder(name: "F1", apps: ["com.a", "com.b"])
    let f2 = AppFolder(name: "F2", apps: ["com.c", "com.d"])
    let singleBlockTwoFolders = [
        Block(type: .apps, apps: [.app("com.x"), .folder(f1), .app("com.y"), .folder(f2), .app("com.z")]),
    ]
    let movedF2 = movePinnedItem(.folder(index: 3, firstAppID: "com.c"), in: singleBlockTwoFolders, toBlock: 0, before: .app("com.y"))
    check("리뷰 must 2: 여러 폴더가 있는 단일 앱 블록에서 지정 폴더만 정확히 이동",
          movedF2[0].apps == [.app("com.x"), .folder(f1), .folder(f2), .app("com.y"), .app("com.z")])

    let dissolvingBlocks = [
        Block(type: .apps, apps: [.app("com.x"), .folder(f1), .app("com.y"), .app("com.z")]),
    ]
    let extractedABefore = movePinnedItem(.app("com.a"), in: dissolvingBlocks, toBlock: 0, before: .folder(index: 1, firstAppID: "com.a"))
    let extractedBBefore = movePinnedItem(.app("com.b"), in: dissolvingBlocks, toBlock: 0, before: .folder(index: 1, firstAppID: "com.a"))
    check("리뷰 should 3: 2개짜리 폴더에서 앱을 꺼내 그 폴더 바로 앞에 놓으면 끝이 아닌 원래 자리에 놓임",
          extractedABefore[0].apps == [.app("com.x"), .app("com.a"), .app("com.b"), .app("com.y"), .app("com.z")]
          && extractedBBefore[0].apps == [.app("com.x"), .app("com.b"), .app("com.a"), .app("com.y"), .app("com.z")])

    check("리뷰 should 4: 32pt 아래로 줄어든 표시 크기에서 추가 축소 시 32pt 로 되커지지 않고 계속 축소(하한 24pt)",
          iconSize(base: 26, count: 10, overflow: 10) == 25
          && iconSize(base: 26, count: 10, overflow: 50) == 24)

    // 리뷰 must 1: 빈칸이 열려 대상이 25pt 밀려도(원래 중심 멈춤 / 밀린 보이는 중심 추적) 네 방향 모두 "위(.onto)" 로 안정 판정
    let baseH = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 10, width: 220, height: 60), icons: [
        .init(appID: "com.apple.Notes", midX: 190, midY: 40, length: 44),
        .init(appID: "com.apple.Photos", midX: 240, midY: 40, length: 44),
    ])]
    let shiftedH = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 75, y: 10, width: 270, height: 60), icons: [
        .init(appID: "com.apple.Notes", midX: 215, midY: 40, length: 44),
        .init(appID: "com.apple.Photos", midX: 265, midY: 40, length: 44),
    ])]
    let hBar = CGRect(x: 75, y: 10, width: 270, height: 60)
    // 경로 A: 가장자리에서 빈칸 생성 → 원래 중심(190) 이동 → 놓기
    let stepA1 = classifyDropWithBaseline(point: CGPoint(x: 170, y: 40), barFrame: hBar, baselineBlocks: baseH, liveBlocks: shiftedH, stickyOnto: nil, removable: true, position: .bottom)
    let stepA2 = classifyDropWithBaseline(point: CGPoint(x: 190, y: 40), barFrame: hBar, baselineBlocks: baseH, liveBlocks: shiftedH, stickyOnto: stepA1.stickyOnto, removable: true, position: .bottom)
    let stepA3 = classifyDropWithBaseline(point: CGPoint(x: 190, y: 40), barFrame: hBar, baselineBlocks: baseH, liveBlocks: nil, stickyOnto: stepA2.stickyOnto, removable: true, position: .bottom)
    // 경로 B: 빈칸 생성 → 밀려난 보이는 중심(215) 추적 → 빈칸 닫힌 뒤 같은 자리 놓기
    let stepB1 = classifyDropWithBaseline(point: CGPoint(x: 215, y: 40), barFrame: hBar, baselineBlocks: baseH, liveBlocks: shiftedH, stickyOnto: stepA1.stickyOnto, removable: true, position: .bottom)
    let stepB2 = classifyDropWithBaseline(point: CGPoint(x: 215, y: 40), barFrame: hBar, baselineBlocks: baseH, liveBlocks: nil, stickyOnto: stepB1.stickyOnto, removable: true, position: .bottom)

    // 세로 배치(left)에서도 동일 확인
    let baseV = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 10, y: 200, width: 60, height: 220), icons: [
        .init(appID: "com.apple.Notes", midX: 40, midY: 320, length: 44),
        .init(appID: "com.apple.Photos", midX: 40, midY: 270, length: 44),
    ])]
    let shiftedV = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 10, y: 175, width: 60, height: 270), icons: [
        .init(appID: "com.apple.Notes", midX: 40, midY: 295, length: 44),
        .init(appID: "com.apple.Photos", midX: 40, midY: 245, length: 44),
    ])]
    let vBar = CGRect(x: 10, y: 175, width: 60, height: 270)
    let vStep1 = classifyDropWithBaseline(point: CGPoint(x: 40, y: 320), barFrame: vBar, baselineBlocks: baseV, liveBlocks: shiftedV, stickyOnto: nil, removable: true, position: .left)
    let vStep2 = classifyDropWithBaseline(point: CGPoint(x: 40, y: 295), barFrame: vBar, baselineBlocks: baseV, liveBlocks: shiftedV, stickyOnto: nil, removable: true, position: .left)
    let vStep3 = classifyDropWithBaseline(point: CGPoint(x: 40, y: 295), barFrame: vBar, baselineBlocks: baseV, liveBlocks: nil, stickyOnto: vStep2.stickyOnto, removable: true, position: .left)

    check("리뷰 must 1: 빈칸이 열린 상태에서 대상 원래 중심·밀린 보이는 중심 모두 폴더 놓기(.onto)로 안정 판정",
          stepA1.result == .move(blockIndex: 0, beforeAppID: "com.apple.Notes")
          && stepA2.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && stepA3.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && stepB1.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && stepB2.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && vStep1.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && vStep2.result == .onto(blockIndex: 0, target: .app("com.apple.Notes"))
          && vStep3.result == .onto(blockIndex: 0, target: .app("com.apple.Notes")))

    // 리뷰 must 2 (fromBlock 지정)
    let movedF2Explicit = movePinnedItem(.folder(index: 3, firstAppID: "com.c"), in: singleBlockTwoFolders, fromBlock: 0, toBlock: 0, before: .app("com.y"))
    check("리뷰 must 2: fromBlock 명시 시 해당 폴더만 이동",
          movedF2Explicit == movedF2)

    // 기본 Dock 우클릭 메뉴(종료·강제 종료·가리기/보기·옵션) 검증
    let runningSpec = appContextMenuSpec(appID: "com.apple.Safari", isPinned: true, inFolder: false, isRunning: true, isHidden: false, hasURL: true, configEditable: true)
    let hiddenSpec = appContextMenuSpec(appID: "com.apple.Safari", isPinned: false, inFolder: false, isRunning: true, isHidden: true, hasURL: true, configEditable: true)
    let stoppedSpec = appContextMenuSpec(appID: "com.apple.Safari", isPinned: true, inFolder: false, isRunning: false, isHidden: false, hasURL: true, configEditable: true)
    let finderSpec = appContextMenuSpec(appID: finderBundleID, isPinned: true, inFolder: false, isRunning: true, isHidden: false, hasURL: true, configEditable: true)
    check("실행 중 앱 우클릭: 종료·⌥강제 종료·가리기/보기·⌥기타 가리기·모든 윈도우·옵션(Dock 에서 제거·로그인 시 열기·Finder 에서 보기)",
          runningSpec.actions.map(\.action) == [.showAllWindows, .hide, .hideOthers, .quit, .forceQuit]
          && runningSpec.actions.first(where: { $0.action == .hide })?.title == "가리기"
          && runningSpec.actions.first(where: { $0.action == .forceQuit })?.isAlternate == true
          && runningSpec.actions.first(where: { $0.action == .hideOthers })?.isAlternate == true
          && runningSpec.options.map(\.action).contains(.toggleKeepInDock)
          && runningSpec.options.map(\.action).contains(.toggleLoginItem)
          && runningSpec.options.map(\.action).contains(.showInFinder)
          && hiddenSpec.actions.map(\.action).contains(.unhide)
          && hiddenSpec.actions.first(where: { $0.action == .unhide })?.title == "보기"
          && stoppedSpec.actions.map(\.action) == [.open]
          && !finderSpec.actions.map(\.action).contains(.quit)
          && finderSpec.options.first(where: { $0.action == .toggleKeepInDock })?.isEnabled == false)

    // 휴지통 비어 있음/참 판정 및 비우기 + 이름 풍선 4방향 좌표 검증
    let fakeTrash = FileManager.default.temporaryDirectory.appendingPathComponent("dock-trash-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
    try Data().write(to: fakeTrash.appendingPathComponent(".DS_Store"))
    let emptyAtStart = !trashIsNonEmpty(at: fakeTrash)
    try Data("hi".utf8).write(to: fakeTrash.appendingPathComponent("sample.txt"))
    let fullAfterAdd = trashIsNonEmpty(at: fakeTrash)
    let emptyAfterClearErrors = emptyDirectoryContents(at: fakeTrash)
    let emptyAfterClear = emptyAfterClearErrors.isEmpty && !trashIsNonEmpty(at: fakeTrash)
    try FileManager.default.removeItem(at: fakeTrash)

    let screenRect = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let bSize = CGSize(width: 80, height: 26)
    let bBottom = nameBalloonOrigin(anchorRect: CGRect(x: 500, y: 10, width: 44, height: 44), balloonSize: bSize, position: .bottom, screen: screenRect)
    let bTop = nameBalloonOrigin(anchorRect: CGRect(x: 500, y: 820, width: 44, height: 44), balloonSize: bSize, position: .top, screen: screenRect)
    let bLeft = nameBalloonOrigin(anchorRect: CGRect(x: 10, y: 400, width: 44, height: 44), balloonSize: bSize, position: .left, screen: screenRect)
    let bRight = nameBalloonOrigin(anchorRect: CGRect(x: 1380, y: 400, width: 44, height: 44), balloonSize: bSize, position: .right, screen: screenRect)
    check("휴지통 상태·비우기 및 이름 풍선 4방향 배치",
          emptyAtStart && fullAfterAdd && emptyAfterClear
          && bBottom.y == 64 && bTop.y == 784 && bLeft.x == 64 && bRight.x == 1290)

    // 확대·자동 가리기·최근 앱·폴더 스택 정렬 검증
    check("확대 배율·자동 가리기 가장자리 판정 및 숨김 원점",
          abs(magnifiedScale(distance: 0, radius: 100, maxScale: 1.45) - 1.45) < 0.001
          && magnifiedScale(distance: 100, radius: 100, maxScale: 1.45) == 1.0
          && magnifiedScale(distance: 50, radius: 100, maxScale: 1.45) > 1.2
          && isInAutoHideTriggerZone(point: CGPoint(x: 500, y: 2), screen: screenRect, position: .bottom)
          && !isInAutoHideTriggerZone(point: CGPoint(x: 500, y: 40), screen: screenRect, position: .bottom)
          && isInAutoHideTriggerZone(point: CGPoint(x: 1438, y: 400), screen: screenRect, position: .right)
          && hiddenBarOrigin(visibleOrigin: CGPoint(x: 500, y: 8), size: CGSize(width: 400, height: 60), screen: screenRect, position: .bottom).y < 0)

    var recent: [String] = []
    recent = updateRecentApps(recent, terminatedID: "com.a", pinnedIDs: ["com.pinned"])
    recent = updateRecentApps(recent, terminatedID: "com.pinned", pinnedIDs: ["com.pinned"])
    recent = updateRecentApps(recent, terminatedID: "com.b", pinnedIDs: ["com.pinned"])
    recent = updateRecentApps(recent, terminatedID: "com.c", pinnedIDs: ["com.pinned"])
    recent = updateRecentApps(recent, terminatedID: "com.d", pinnedIDs: ["com.pinned"])
    let visRecent = visibleRecentApps(recent, running: ["com.d"], pinnedIDs: ["com.pinned"], installed: { $0 != "com.b" })
    check("최근 사용 앱: 고정 앱 제외·최대 3개 유지·실행/미설치 제외",
          recent == ["com.d", "com.c", "com.b"] && visRecent == ["com.c"])

    let stackDir = FileManager.default.temporaryDirectory.appendingPathComponent("dock-stack-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: stackDir, withIntermediateDirectories: true)
    try Data("a".utf8).write(to: stackDir.appendingPathComponent("b.txt"))
    try Data("b".utf8).write(to: stackDir.appendingPathComponent("a.md"))
    try Data("h".utf8).write(to: stackDir.appendingPathComponent(".hidden"))
    let byName = listStackEntries(at: stackDir, sortBy: .name)
    try FileManager.default.removeItem(at: stackDir)
    check("폴더 스택: 숨김 파일 제외 및 이름 정렬",
          byName.map(\.lastPathComponent) == ["a.md", "b.txt"])

    // 재리뷰 must 1 + 마지막 재리뷰 should 3: 앱이 실제로 부르는 makeStackScrollView 를 직접 검증(격자·목록 높이 > 0 + 뒤집힌 문서 뷰)
    let gridViewport = stackScrollViewportSize(entryCount: 30, viewMode: .grid)
    let listViewport = stackScrollViewportSize(entryCount: 30, viewMode: .list)
    let gridDocContent = NSStackView(views: (0..<8).map { NSTextField(labelWithString: "row \($0)") })
    gridDocContent.orientation = .vertical
    let gridScroll = makeStackScrollView(documentContent: gridDocContent, viewportSize: gridViewport)
    let gridRoot = NSStackView(views: [gridScroll, NSButton(title: "Finder 에서 열기", target: nil, action: nil)])
    gridRoot.orientation = .vertical
    gridRoot.layoutSubtreeIfNeeded()
    let listDocContent = NSStackView(views: (0..<30).map { NSTextField(labelWithString: "item \($0)") })
    listDocContent.orientation = .vertical
    let listScroll = makeStackScrollView(documentContent: listDocContent, viewportSize: listViewport)
    let listRoot = NSStackView(views: [listScroll, NSButton(title: "Finder 에서 열기", target: nil, action: nil)])
    listRoot.orientation = .vertical
    listRoot.layoutSubtreeIfNeeded()
    check("재리뷰 must 1·should 3: 공용 makeStackScrollView 격자·목록 높이 > 0 및 뒤집힌 문서 뷰",
          gridViewport.height > 0 && listViewport.height > 0
          && gridScroll.documentView?.isFlipped == true
          && listScroll.documentView?.isFlipped == true
          && gridScroll.fittingSize.height >= gridViewport.height
          && listScroll.fittingSize.height >= listViewport.height
          && gridRoot.fittingSize.height > gridViewport.height
          && listRoot.fittingSize.height > listViewport.height)

    // 재리뷰 must 2: 앱 서랍 끌어 묶기(앞→뒤 A→D/A→C, 뒤→앞 G→D/F→B 모두 화면에 보이는 대상 앱과 묶임)
    let orderAto3 = drawerPreviewOrder(totalCount: 7, from: 0, to: 3) // [1(B), 2(C), 3(D), 0(A), 4(E), 5(F), 6(G)]
    let cellSlot2 = drawerCellFrame(slotIndex: 2, metrics: desktopMetrics) // D 가 보이는 자리
    let cellSlot1 = drawerCellFrame(slotIndex: 1, metrics: desktopMetrics) // C 가 보이는 자리
    let dropAonD = classifyDrawerDrop(flippedPoint: CGPoint(x: cellSlot2.midX, y: cellSlot2.minY + 44),
                                      pageIndex: 0, pageItemCount: 7, totalItemCount: 7,
                                      metrics: desktopMetrics, draggedGlobalIndex: 0,
                                      visualOrder: orderAto3, canAcceptFolderDrop: { _ in true })
    let dropAonC = classifyDrawerDrop(flippedPoint: CGPoint(x: cellSlot1.midX, y: cellSlot1.minY + 44),
                                      pageIndex: 0, pageItemCount: 7, totalItemCount: 7,
                                      metrics: desktopMetrics, draggedGlobalIndex: 0,
                                      visualOrder: orderAto3, canAcceptFolderDrop: { _ in true })
    let orderGto3 = drawerPreviewOrder(totalCount: 7, from: 6, to: 3) // [0(A), 1(B), 2(C), 6(G), 3(D), 4(E), 5(F)]
    let cellSlot4 = drawerCellFrame(slotIndex: 4, metrics: desktopMetrics) // D 가 보이는 자리
    let dropGonD = classifyDrawerDrop(flippedPoint: CGPoint(x: cellSlot4.midX, y: cellSlot4.minY + 44),
                                      pageIndex: 0, pageItemCount: 7, totalItemCount: 7,
                                      metrics: desktopMetrics, draggedGlobalIndex: 6,
                                      visualOrder: orderGto3, canAcceptFolderDrop: { _ in true })
    let orderFto1 = drawerPreviewOrder(totalCount: 7, from: 5, to: 1) // [0(A), 5(F), 1(B), 2(C), 3(D), 4(E), 6(G)]
    let dropFonB = classifyDrawerDrop(flippedPoint: CGPoint(x: cellSlot2.midX, y: cellSlot2.minY + 44),
                                      pageIndex: 0, pageItemCount: 7, totalItemCount: 7,
                                      metrics: desktopMetrics, draggedGlobalIndex: 5,
                                      visualOrder: orderFto1, canAcceptFolderDrop: { _ in true })
    check("재리뷰 must 2: 앱 서랍 끌어 묶기 앞→뒤(A→D, A→C)·뒤→앞(G→D, F→B) 모두 보이는 앱과 일치",
          dropAonD == .intoFolder(targetGlobalIndex: 3)
          && dropAonC == .intoFolder(targetGlobalIndex: 2)
          && dropGonD == .intoFolder(targetGlobalIndex: 3)
          && dropFonB == .intoFolder(targetGlobalIndex: 1))

    // 재리뷰 should 3: PID 일치·번들 ID 불일치·종료된 PID 검증
    let runningSnapshot = [
        RunningAppTarget(pid: 101, bundleID: "com.example.App", isTerminated: false),
        RunningAppTarget(pid: 202, bundleID: "com.example.App", isTerminated: false),
        RunningAppTarget(pid: 303, bundleID: "com.other.App", isTerminated: false),
        RunningAppTarget(pid: 404, bundleID: "com.example.App", isTerminated: true),
    ]
    check("재리뷰 should 3: PID+번들 ID 일치 시에만 종료 허용, 불일치·종료됨·Finder 거부",
          validatedTerminationPID(targetPID: 202, expectedBundleID: "com.example.App", runningApps: runningSnapshot) == 202
          && validatedTerminationPID(targetPID: 303, expectedBundleID: "com.example.App", runningApps: runningSnapshot) == nil
          && validatedTerminationPID(targetPID: 404, expectedBundleID: "com.example.App", runningApps: runningSnapshot) == nil
          && validatedTerminationPID(targetPID: 999, expectedBundleID: "com.example.App", runningApps: runningSnapshot) == nil
          && validatedTerminationPID(targetPID: 101, expectedBundleID: finderBundleID, runningApps: [
              RunningAppTarget(pid: 101, bundleID: finderBundleID, isTerminated: false)
          ]) == nil)

    // 마지막 재리뷰 should 1: 로그인 시 열기 상태 미확인 시 이미 켜진 항목은 삭제하지 않고 유지
    check("마지막 재리뷰 should 1: 로그인 시 열기 판정(미확인+켜짐=유지, 미확인+꺼짐=추가, 확인+켜짐=삭제, 확인+꺼짐=추가)",
          planLoginItemAction(wasStateKnown: false, isCurrentlyEnabled: true) == .keepExisting
          && planLoginItemAction(wasStateKnown: false, isCurrentlyEnabled: false) == .add
          && planLoginItemAction(wasStateKnown: true, isCurrentlyEnabled: true) == .remove
          && planLoginItemAction(wasStateKnown: true, isCurrentlyEnabled: false) == .add)

    // 마지막 재리뷰 should 2: AX 창 선택 시 순번+제목 일치 우선, 어긋나면 유일 제목만 허용(중복·부재 시 nil)
    check("마지막 재리뷰 should 2: AX 창 순번·제목 안전 일치(순번 어긋남·중복 제목·부재 처리)",
          resolveAXWindowIndex(savedIndex: 1, savedTitle: "문서 B", currentTitles: ["문서 A", "문서 B", "문서 C"]) == 1
          && resolveAXWindowIndex(savedIndex: 1, savedTitle: "문서 B", currentTitles: ["문서 B", "문서 A"]) == 0
          && resolveAXWindowIndex(savedIndex: 5, savedTitle: "문서 C", currentTitles: ["문서 A", "문서 C"]) == 1
          && resolveAXWindowIndex(savedIndex: 1, savedTitle: "제목 없음", currentTitles: ["제목 없음", "다른 창", "제목 없음"]) == nil
          && resolveAXWindowIndex(savedIndex: 1, savedTitle: "사라진 창", currentTitles: ["문서 A", "문서 B"]) == nil)

    // 재리뷰 should 4: 휴지통 읽기 실패를 빈 상태와 구분
    let unreadableTrash = FileManager.default.temporaryDirectory.appendingPathComponent("dock-no-such-trash-\(UUID().uuidString)")
    check("재리뷰 should 4: 휴지통 읽기 실패(.unreadable)와 빈 상태(.empty) 구분",
          trashState(at: unreadableTrash) == .unreadable)

    // 재리뷰 should 7: 맞붙은 모니터(아래쪽·왼쪽·오른쪽·위쪽 바깥 좌표)는 불러내기 영역에서 배제
    check("재리뷰 should 7: 맞붙은 인접 모니터 좌표는 자동 가리기 불러내기 판정 제외",
          !isInAutoHideTriggerZone(point: CGPoint(x: 500, y: -50), screen: screenRect, position: .bottom)
          && !isInAutoHideTriggerZone(point: CGPoint(x: -100, y: 400), screen: screenRect, position: .left)
          && !isInAutoHideTriggerZone(point: CGPoint(x: 1500, y: 400), screen: screenRect, position: .right)
          && !isInAutoHideTriggerZone(point: CGPoint(x: 500, y: 950), screen: screenRect, position: .top)
          && isInAutoHideTriggerZone(point: CGPoint(x: 500, y: 2), screen: screenRect, position: .bottom)
          && isInAutoHideTriggerZone(point: CGPoint(x: 2, y: 400), screen: screenRect, position: .left))

    // 재리뷰 nit 18: 고정 앱 옵션 메뉴 제목은 "Dock 에 유지" + 체크
    check("재리뷰 nit 18: 고정 앱 옵션 항목은 'Dock 에 유지' 체크 상태",
          runningSpec.options.first(where: { $0.action == .toggleKeepInDock })?.title == "Dock 에 유지"
          && runningSpec.options.first(where: { $0.action == .toggleKeepInDock })?.isChecked == true)

    // 0.3 유리 덮임 결함 회귀 시험: 아이콘 층 상위에 유리 컨테이너·유리 뷰가 없고 알파 1 유지
    let dropRoot = DockDropView(frame: .zero)
    let testBar = NSStackView()
    let iconRow = NSStackView(views: [NSButton(title: "A", target: nil, action: nil)])
    let plate = BlockPlateView(content: iconRow, isVertical: false, opacity: 0.2)
    testBar.addArrangedSubview(plate)
    dropRoot.attachBar(testBar)
    var hasGlassAncestor = false
    var cursor: NSView? = iconRow.superview
    while let v = cursor {
        if v is NSGlassEffectContainerView || v is NSGlassEffectView {
            hasGlassAncestor = true
            break
        }
        cursor = v.superview
    }
    let glassIdx = plate.subviews.firstIndex(of: plate.glass) ?? -1
    let bodyIdx = plate.subviews.firstIndex(of: plate.bodyView) ?? -1
    check("유리 층 분리: 아이콘 층 상위에 유리 컨테이너·유리 뷰 없음, 유리 뒤·아이콘 앞 배치, 아이콘 알파 1.0 유지",
          !hasGlassAncestor
          && glassIdx >= 0 && bodyIdx > glassIdx
          && iconRow.alphaValue == 1.0
          && plate.bodyView.alphaValue == 1.0
          && abs(plate.glass.alphaValue - 0.2) < 0.001)

    // 투명도 표시값(0%~80%, 올릴수록 투명) ↔ 저장값 opacity(1.0~0.2) 변환 검증
    check("투명도 표시↔저장 변환: 0%=1.0(불투명), 40%=0.6, 80%=0.2(가장 투명) 및 경계 클램프",
          Appearance.transparencyPercent(fromOpacity: 1.0) == 0
          && Appearance.transparencyPercent(fromOpacity: 0.6) == 40
          && Appearance.transparencyPercent(fromOpacity: 0.2) == 80
          && Appearance.opacity(fromTransparencyPercent: 0) == 1.0
          && Appearance.opacity(fromTransparencyPercent: 40) == 0.6
          && Appearance.opacity(fromTransparencyPercent: 80) == 0.2
          && Appearance.opacity(fromTransparencyPercent: 100) == 0.2
          && Appearance.opacity(fromTransparencyPercent: -10) == 1.0)

    // 0.5 대비·실행 표시 원형(5x5pt) 회귀 시험
    let visibleMark = makeRunningMarkView(visible: true)
    let hiddenMark = makeRunningMarkView(visible: false)
    visibleMark.layoutSubtreeIfNeeded()
    let sampleText = NSTextField(labelWithString: "Claude 84%")
    sampleText.textColor = BarContrastStyle.primaryTextColor
    let backedBox = wrapWithContrastBacking(sampleText)
    let scrimAlpha = BarContrastStyle.scrimColor.usingColorSpace(.sRGB)?.alphaComponent ?? 0
    let fgLum = BarContrastStyle.primaryTextColor.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
    check("실행 표시 5pt 원형 및 대비(최소 어두운 바탕 + 흰 전경)",
          visibleMark.fittingSize == CGSize(width: 5, height: 5)
          && visibleMark.cornerRadius == 2.5
          && visibleMark.fillColor == BarContrastStyle.runningDotColor
          && visibleMark.borderColor == BarContrastStyle.scrimColor
          && visibleMark.borderWidth == 1.0
          && hiddenMark.fillColor == .clear && hiddenMark.borderWidth == 0
          && backedBox.fillColor == BarContrastStyle.scrimColor
          && scrimAlpha >= 0.65 && fgLum >= 0.95)

    // 0.5 앱별 CPU·RAM % 계산(합산·분모)·도우미 귀속(WebKit 책임 PID·중첩 번들·pid -1 방어)·표기 규칙 검증
    let calcNormal = computeAppResourcePercents(
        deltaCPUNs: 480_000_000,
        elapsedNs: 3_000_000_000,
        coreCount: 8,
        totalFootprintBytes: 858_993_459,
        physicalMemoryBytes: 17_179_869_184
    )
    let calcTiny = computeAppResourcePercents(
        deltaCPUNs: 10_000_000,
        elapsedNs: 3_000_000_000,
        coreCount: 8,
        totalFootprintBytes: 50_000_000,
        physicalMemoryBytes: 17_179_869_184
    )
    let roots = [
        RunningAppProcessRoot(appID: "com.google.Chrome", mainPID: 100, bundlePathPrefix: "/Applications/Google Chrome.app"),
        RunningAppProcessRoot(appID: "com.apple.Safari", mainPID: 200, bundlePathPrefix: "/Applications/Safari.app"),
        RunningAppProcessRoot(appID: "com.apple.dt.Xcode", mainPID: 400, bundlePathPrefix: "/Applications/Xcode.app"),
        RunningAppProcessRoot(appID: "com.apple.iphonesimulator", mainPID: 401, bundlePathPrefix: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"),
        RunningAppProcessRoot(appID: "com.invalid.a", mainPID: -1, bundlePathPrefix: ""),
        RunningAppProcessRoot(appID: "com.invalid.b", mainPID: -1, bundlePathPrefix: ""),
    ]
    let parentMap: [Int32: Int32] = [101: 1, 102: 100, 103: 102, 205: 1, 300: 1]
    let pathMap: [Int32: String] = [
        101: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
        102: "/usr/bin/helper-child",
        103: "/usr/bin/grandchild",
        205: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
        402: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/SimulatorHelper",
        300: "/usr/bin/unrelated",
    ]
    check("앱별 CPU·RAM % 계산·표기·귀속(WebKit 책임 PID·중첩 번들 최장 경로·pid -1 중복 방어·최소 수집 간격)",
          formatResourceNumber(nil) == "-"
          && formatResourceNumber(0.0) == "0"
          && formatResourceNumber(0.4) == "0"
          && formatResourceNumber(2.4) == "2"
          && formatResourceNumber(2.6) == "3"
          && formatResourceInlinePair(calcNormal).combined == "2 · 5"
          && formatResourceInlinePair(calcTiny).combined == "0 · 0"
          && formatResourceInlinePair(nil).combined == "- · -"
          && formatTileBalloonTitle(baseTitle: "Safari", isRunningApp: true, style: .gauge, usage: AppResourceUsage(cpuPct: 4.0, ramPct: 19.0)) == "Safari — CPU 4% · 메모리 19%"
          && formatTileBalloonTitle(baseTitle: "Safari", isRunningApp: true, style: .number, usage: AppResourceUsage(cpuPct: 4.0, ramPct: 19.0)) == "Safari"
          && formatTileBalloonTitle(baseTitle: "Safari", isRunningApp: false, style: .gauge, usage: AppResourceUsage(cpuPct: 4.0, ramPct: 19.0)) == "Safari"
          && resourceAlertLevel(for: 19.0) == .normal
          && resourceAlertLevel(for: 49.4) == .normal
          && resourceAlertLevel(for: 50.0) == .warning
          && resourceAlertLevel(for: 79.4) == .warning
          && resourceAlertLevel(for: 80.0) == .critical
          && ResourceStyle.defaultStyle == .number
          && resolveResourceStyle(envValue: nil, defaultsValue: nil) == .number
          && resolveResourceStyle(envValue: nil, defaultsValue: "") == .number
          && resolveResourceStyle(envValue: nil, defaultsValue: "unknown") == .number
          && resolveResourceStyle(envValue: "invalid", defaultsValue: nil) == .number
          && resolveResourceStyle(envValue: "invalid", defaultsValue: "unknown") == .number
          && resolveResourceStyle(envValue: nil, defaultsValue: "gauge") == .gauge
          && resolveResourceStyle(envValue: nil, defaultsValue: "number") == .number
          && resolveResourceStyle(envValue: "hybrid", defaultsValue: "number") == .hybrid
          && matchProcessToApp(pid: 100, path: "", appRoots: roots, parentMap: parentMap, pathMap: pathMap) == "com.google.Chrome"
          && matchProcessToApp(pid: 101, path: pathMap[101]!, appRoots: roots, parentMap: parentMap, pathMap: pathMap) == "com.google.Chrome"
          && matchProcessToApp(pid: 103, path: pathMap[103]!, appRoots: roots, parentMap: parentMap, pathMap: pathMap) == "com.google.Chrome"
          && matchProcessToApp(pid: 205, path: pathMap[205]!, appRoots: roots, parentMap: parentMap, pathMap: pathMap, responsiblePID: 200) == "com.apple.Safari"
          && matchProcessToApp(pid: 402, path: pathMap[402]!, appRoots: roots, parentMap: parentMap, pathMap: pathMap) == "com.apple.iphonesimulator"
          && matchProcessToApp(pid: 300, path: pathMap[300]!, appRoots: roots, parentMap: parentMap, pathMap: pathMap) == nil
          && shouldSkipResourceSample(now: 10.5, lastSample: 10.0) == true
          && shouldSkipResourceSample(now: 10.0 + resourceFollowUpDelay, lastSample: 10.0) == false
          && shouldSkipResourceSample(now: 12.0, lastSample: 10.0) == false
          && shouldSkipResourceSample(now: 10.0, lastSample: nil) == false)

    // 0.6 시안 3종(gauge·number·hybrid) × 네 위치 × 24/32/44pt 검증:
    // 바탕 상자(NSBox) 없음, 자리 높이 구버전(24pt) 미만, SF Rounded+monospacedDigit, 가로 기준선·판 높이 일치
    var allTileContainersOK = true
    var alignmentOK = true
    var noBackdropBoxOK = true
    let testRoundedFont = resourceRoundedMonospacedFont(ofSize: 9, weight: .medium)
    let w11 = ("11" as NSString).size(withAttributes: [.font: testRoundedFont]).width
    let w88 = ("88" as NSString).size(withAttributes: [.font: testRoundedFont]).width
    let fontOK = abs(w11 - w88) < 0.01 && testRoundedFont.fontName.lowercased().contains("rounded")

    for style in ResourceStyle.allCases {
        for pos in DockPosition.allCases {
            for sz in [CGFloat(24), CGFloat(32), CGFloat(44)] {
                let slotH = resourceSlotHeight(forIconSize: sz, style: style)
                if slotH >= 24 { allTileContainersOK = false }
                let btnRun = NSButton(title: "", target: nil, action: nil)
                btnRun.translatesAutoresizingMaskIntoConstraints = false
                btnRun.widthAnchor.constraint(equalToConstant: sz).isActive = true
                btnRun.heightAnchor.constraint(equalToConstant: sz).isActive = true
                let builtRun = buildTileContainerView(
                    button: btnRun,
                    running: true,
                    position: pos,
                    iconSize: sz,
                    showResources: true,
                    usage: AppResourceUsage(cpuPct: 0.4, ramPct: 19.0),
                    resourceStyle: style
                )
                builtRun.container.layoutSubtreeIfNeeded()
                guard let resView = builtRun.resourceView else {
                    allTileContainersOK = false
                    continue
                }
                if resView.numberView.summaryText != "0 · 19"
                    || abs(resView.gaugeView.barWidth - resourceGaugeWidth(forIconSize: sz)) > 0.01
                    || builtRun.container.fittingSize.width > sz + 0.5 {
                    allTileContainersOK = false
                }
                if resView.subviews.contains(where: { $0 is NSBox }) {
                    noBackdropBoxOK = false
                }

                if !pos.isVertical {
                    let btnStop = NSButton(title: "", target: nil, action: nil)
                    btnStop.translatesAutoresizingMaskIntoConstraints = false
                    btnStop.widthAnchor.constraint(equalToConstant: sz).isActive = true
                    btnStop.heightAnchor.constraint(equalToConstant: sz).isActive = true
                    let builtStop = buildTileContainerView(
                        button: btnStop,
                        running: false,
                        position: pos,
                        iconSize: sz,
                        showResources: false,
                        usage: nil,
                        resourceStyle: style
                    )
                    builtStop.container.layoutSubtreeIfNeeded()
                    let rowRun = NSStackView(views: [builtRun.container])
                    let rowStop = NSStackView(views: [builtStop.container])
                    let plateRun = BlockPlateView(content: rowRun, isVertical: false, opacity: 0.2, resourceStyle: style)
                    let plateStop = BlockPlateView(content: rowStop, isVertical: false, opacity: 0.2, resourceStyle: style)
                    plateRun.applyMetrics(iconSize: sz, opacity: 0.2, resourceStyle: style)
                    plateStop.applyMetrics(iconSize: sz, opacity: 0.2, resourceStyle: style)
                    plateRun.layoutSubtreeIfNeeded()
                    plateStop.layoutSubtreeIfNeeded()
                    if abs(builtRun.container.fittingSize.height - builtStop.container.fittingSize.height) > 0.5
                        || abs(plateRun.fittingSize.height - plateStop.fittingSize.height) > 0.5 {
                        alignmentOK = false
                    }
                }
            }
        }
    }
    let hybridSlot = ResourceSlotView(iconSize: 44, style: .hybrid, usage: AppResourceUsage(cpuPct: 4, ramPct: 19))
    let hybridIdleOK = hybridSlot.gaugeView.alphaValue == 1 && hybridSlot.numberView.alphaValue == 0
    hybridSlot.setHybridShowingNumber(true, animated: false)
    let hybridHoverOK = hybridSlot.gaugeView.alphaValue == 0 && hybridSlot.numberView.alphaValue == 1
    let revealedMid = hybridNumberRevealedIndices(pointerCoordinate: 200, tileCenters: [100, 150, 200, 250, 300], maxSnapDistance: 50)
    let revealedFar = hybridNumberRevealedIndices(pointerCoordinate: 420, tileCenters: [100, 150, 200, 250, 300], maxSnapDistance: 50)
    let parsedInjected = parseInjectedAppResources(Data(#"{"com.apple.Safari":{"cpu":4,"ram":19}}"#.utf8))

    check("0.6 CPU·RAM 시안 3종(gauge/number/hybrid): 바탕 상자 없음, SF Rounded+monospacedDigit, 24/32/44pt 폭 수납, hybrid 양옆 전환",
          allTileContainersOK && noBackdropBoxOK && fontOK
          && hybridIdleOK && hybridHoverOK
          && revealedMid == [1, 2, 3] && revealedFar.isEmpty
          && parsedInjected?["com.apple.Safari"] == AppResourceUsage(cpuPct: 4, ramPct: 19))
    check("리뷰 5 must 2: 시안 3종 모두 가로 배치 실행 중·미실행 타일 높이 및 판 높이 완전 일치",
          alignmentOK)

    // 0.6 가리기 회귀 시험 (가): 앱 타일 보조키 클릭(기본·⌘·⌥ 활성 앱 가리기·⌥ 비활성 앱 전환 후 이전 앱 가리기·⌥⌘ 기타 가리기)
    check("0.6 앱 가리기 보조키 클릭: ⌥ 클릭(활성 앱=가리기, 비활성/가려짐=열고 이전 앱 가리기), ⌥⌘ 클릭(열고 기타 가리기), ⌘ 클릭(Finder 보기)",
          classifyAppTileClick(hasCommand: false, hasOption: false, isTargetActiveAndVisible: true) == .openOrActivate
          && classifyAppTileClick(hasCommand: false, hasOption: false, isTargetActiveAndVisible: false) == .openOrActivate
          && classifyAppTileClick(hasCommand: true, hasOption: false, isTargetActiveAndVisible: true) == .revealInFinder
          && classifyAppTileClick(hasCommand: false, hasOption: true, isTargetActiveAndVisible: true) == .hideTarget
          && classifyAppTileClick(hasCommand: false, hasOption: true, isTargetActiveAndVisible: false) == .openAndHidePrevious
          && classifyAppTileClick(hasCommand: true, hasOption: true, isTargetActiveAndVisible: true) == .openAndHideOthers
          && classifyAppTileClick(hasCommand: true, hasOption: true, isTargetActiveAndVisible: false) == .openAndHideOthers)

    // 0.6 가리기 회귀 시험 (나): 자동 가리기 네 위치 열린 유지 영역(메뉴 막대·시스템 Dock 예약 여백 연결 및 인접 모니터 배제)
    let fullScreen = CGRect(x: 0, y: 0, width: 1920, height: 1200)
    let topBarWithMenuGap = CGRect(x: 600, y: 1080, width: 720, height: 82)   // 메뉴 막대(1170~1200) 아래 배치
    let rightBarWithDockGap = CGRect(x: 1750, y: 450, width: 64, height: 300) // 오른쪽 시스템 Dock 예약(98pt) 안쪽 배치
    let bottomBarWithGap = CGRect(x: 600, y: 106, width: 720, height: 82)
    let leftBarWithGap = CGRect(x: 106, y: 450, width: 64, height: 300)
    check("0.6 자동 가리기 열린 유지 영역: 상·하·좌·우 가장자리~막대 사이 빈 구간 제거, 막대 밖 숨김, 인접 모니터 배제",
          isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 1200), visibleBarFrame: topBarWithMenuGap, screen: fullScreen, position: .top)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 1185), visibleBarFrame: topBarWithMenuGap, screen: fullScreen, position: .top)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 1120), visibleBarFrame: topBarWithMenuGap, screen: fullScreen, position: .top)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 1040), visibleBarFrame: topBarWithMenuGap, screen: fullScreen, position: .top)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 1210), visibleBarFrame: topBarWithMenuGap, screen: fullScreen, position: .top)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 1920, y: 600), visibleBarFrame: rightBarWithDockGap, screen: fullScreen, position: .right)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 1880, y: 600), visibleBarFrame: rightBarWithDockGap, screen: fullScreen, position: .right)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 1780, y: 600), visibleBarFrame: rightBarWithDockGap, screen: fullScreen, position: .right)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 1700, y: 600), visibleBarFrame: rightBarWithDockGap, screen: fullScreen, position: .right)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 1930, y: 600), visibleBarFrame: rightBarWithDockGap, screen: fullScreen, position: .right)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 40), visibleBarFrame: bottomBarWithGap, screen: fullScreen, position: .bottom)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: 220), visibleBarFrame: bottomBarWithGap, screen: fullScreen, position: .bottom)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 960, y: -10), visibleBarFrame: bottomBarWithGap, screen: fullScreen, position: .bottom)
          && isInAutoHideKeepOpenZone(point: CGPoint(x: 40, y: 600), visibleBarFrame: leftBarWithGap, screen: fullScreen, position: .left)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: 200, y: 600), visibleBarFrame: leftBarWithGap, screen: fullScreen, position: .left)
          && !isInAutoHideKeepOpenZone(point: CGPoint(x: -5, y: 600), visibleBarFrame: leftBarWithGap, screen: fullScreen, position: .left))

    // 0.6 자동 가리기 순수 판정(2pt 가장자리 감지 띠·0.25s/0.30s 슬라이드·0.4s 이탈 지연·팝업/이름풍선/끌기 유지) 검증
    let bottomVisibleBar = CGRect(x: 560, y: 8, width: 800, height: 73)
    let balloonRect = CGRect(x: 700, y: 92, width: 180, height: 28)
    let baseHiddenCtx = AutoHideContext(
        autoHideEnabled: true,
        isCurrentlyHidden: true,
        pointer: CGPoint(x: 960, y: 400),
        screen: fullScreen,
        position: .bottom,
        visibleBarFrame: bottomVisibleBar
    )
    var edgeTouchCtx = baseHiddenCtx
    edgeTouchCtx.pointer = CGPoint(x: 960, y: 1.5) // 2pt 감지 띠 안
    var outsideTwoPtCtx = baseHiddenCtx
    outsideTwoPtCtx.pointer = CGPoint(x: 960, y: 3.0) // 2pt 감지 띠 밖

    let baseShownCtx = AutoHideContext(
        autoHideEnabled: true,
        isCurrentlyHidden: false,
        pointer: CGPoint(x: 960, y: 40),
        screen: fullScreen,
        position: .bottom,
        visibleBarFrame: bottomVisibleBar,
        popupFrames: [balloonRect]
    )
    var overBalloonCtx = baseShownCtx
    overBalloonCtx.pointer = CGPoint(x: 760, y: 105) // 막대 밖이지만 이름 풍선 위
    var menuOpenAwayCtx = baseShownCtx
    menuOpenAwayCtx.pointer = CGPoint(x: 960, y: 500)
    menuOpenAwayCtx.hasOpenPopup = true // 우클릭 메뉴·폴더·스택 열림
    var draggingAwayCtx = baseShownCtx
    draggingAwayCtx.pointer = CGPoint(x: 960, y: 500)
    draggingAwayCtx.isDragging = true // 끌어 놓기 중
    var leftAllCtx = baseShownCtx
    leftAllCtx.pointer = CGPoint(x: 960, y: 500) // 모두 떠남 → 0.4s 뒤 숨김 예약
    var disabledWhileHiddenCtx = baseHiddenCtx
    disabledWhileHiddenCtx.autoHideEnabled = false

    check("0.6 자동 가리기 순수 판정: 2pt 감지 띠, 0.25s/0.30s 슬라이드 시간, 0.4s 지연, 팝업·이름풍선·끌기 중 유지",
          DockMotion(reduceMotion: false).autoHideShowDuration == 0.25
          && DockMotion(reduceMotion: false).autoHideHideDuration == 0.30
          && DockMotion(reduceMotion: true).autoHideShowDuration == 0
          && DockMotion(reduceMotion: true).autoHideHideDuration == 0
          && autoHideEdgeStripFrame(screen: fullScreen, position: .bottom) == CGRect(x: 0, y: 0, width: 1920, height: 2)
          && autoHideEdgeStripFrame(screen: fullScreen, position: .top) == CGRect(x: 0, y: 1198, width: 1920, height: 2)
          && autoHideEdgeStripFrame(screen: fullScreen, position: .left) == CGRect(x: 0, y: 0, width: 2, height: 1200)
          && autoHideEdgeStripFrame(screen: fullScreen, position: .right) == CGRect(x: 1918, y: 0, width: 2, height: 1200)
          && evaluateAutoHideDecision(baseHiddenCtx) == .stayHidden
          && evaluateAutoHideDecision(outsideTwoPtCtx) == .stayHidden
          && evaluateAutoHideDecision(edgeTouchCtx) == .showImmediately
          && evaluateAutoHideDecision(baseShownCtx) == .keepShown
          && evaluateAutoHideDecision(overBalloonCtx) == .keepShown
          && evaluateAutoHideDecision(menuOpenAwayCtx) == .keepShown
          && evaluateAutoHideDecision(draggingAwayCtx) == .keepShown
          && evaluateAutoHideDecision(leftAllCtx) == .scheduleHide(delay: 0.40)
          && evaluateAutoHideDecision(disabledWhileHiddenCtx) == .showImmediately)

    // 0.6 다중 apps 블록 단일 판 병합 + 백업 폴더에 날짜 1회 백업 + 두 번째 apps 블록 생성 방지 검증
    let mergeTempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dock-merge-\(UUID().uuidString)")
    let mergeConfigURL = mergeTempRoot.appendingPathComponent("Snikt/config.json")
    let mergeBackupDir = mergeTempRoot.appendingPathComponent("backup")
    try FileManager.default.createDirectory(at: mergeConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let multiAppsRawJSON = #"""
    {
      "blocks": [
        {"type": "usage", "uExtra": 9},
        {"type": "apps", "apps": ["com.apple.finder", {"folder": "도구", "apps": ["com.apple.Terminal", "com.apple.ActivityMonitor"], "fExtra": "ok"}, "com.apple.Safari"], "color": 1},
        {"type": "running", "rExtra": 7},
        {"type": "apps", "title": "개발", "apps": ["com.apple.Safari", "com.apple.ActivityMonitor", "com.example.desktop", {"folder": "작업", "apps": ["com.apple.finder", "com.dev.one", "com.dev.two"]}, {"folder": "단일해제", "apps": ["com.apple.Safari", "com.dev.solo"]}]},
        {"type": "trash"}
      ],
      "customTop": "keep"
    }
    """#
    let originalMultiData = Data(multiAppsRawJSON.utf8)
    try originalMultiData.write(to: mergeConfigURL)
    let fixedNow = Date(timeIntervalSince1970: 1_798_500_000) // 2026-12-28/29
    let mergedLoaded = try Config.load(from: mergeConfigURL, backupDirectory: mergeBackupDir, now: fixedNow)
    let backupFiles1 = (try? FileManager.default.contentsOfDirectory(at: mergeBackupDir, includingPropertiesForKeys: nil)) ?? []
    let diskAfterMergeData = try Data(contentsOf: mergeConfigURL)
    let diskAfterMergeRaw = try JSONSerialization.jsonObject(with: diskAfterMergeData) as? [String: Any]
    let diskBlocksAfterMerge = diskAfterMergeRaw?["blocks"] as? [[String: Any]]

    // 두 번째 Config.load 호출 시 이미 단일 apps 이므로 추가 백업이 생기지 않아야 함(1회 백업)
    let reloadedMerged = try Config.load(from: mergeConfigURL, backupDirectory: mergeBackupDir, now: fixedNow.addingTimeInterval(60))
    let backupFiles2 = (try? FileManager.default.contentsOfDirectory(at: mergeBackupDir, includingPropertiesForKeys: nil)) ?? []
    let savedBackupData = backupFiles1.first.flatMap { try? Data(contentsOf: $0) }
    try? FileManager.default.removeItem(at: mergeTempRoot)

    let expectedMergedApps: [PinnedItem] = [
        .app("com.apple.finder"),
        .folder(AppFolder(name: "도구", apps: ["com.apple.Terminal", "com.apple.ActivityMonitor"], extraFields: ["fExtra": .string("ok")])),
        .app("com.apple.Safari"),
        .app("com.example.desktop"),
        .folder(AppFolder(name: "작업", apps: ["com.dev.one", "com.dev.two"])),
        .folder(AppFolder(name: "단일해제", apps: ["com.dev.solo"])),
    ]
    check("0.6 다중 apps 블록 병합 + 레거시 trash 통합: 첫 apps 자리 순서·폴더 유지 병합, 중복 제거, 별도 trash 제거, 날짜 1회 백업 후 저장",
          mergedLoaded.blocks.map(\.type) == [.usage, .apps, .running]
          && mergedLoaded.blocks.filter { $0.type == .apps }.count == 1
          && !mergedLoaded.blocks.contains { $0.type == .trash }
          && mergedLoaded.blocks[1].title == "개발"
          && mergedLoaded.blocks[1].apps == expectedMergedApps
          && reloadedMerged == mergedLoaded
          && backupFiles1.count == 1
          && backupFiles2.count == 1
          && backupFiles1[0].lastPathComponent.hasPrefix("snikt-config-2026-12-")
          && savedBackupData == originalMultiData
          && (diskAfterMergeRaw?["customTop"] as? String) == "keep"
          && diskBlocksAfterMerge?.count == 3
          && (diskBlocksAfterMerge?[0]["uExtra"] as? Int) == 9
          && (diskBlocksAfterMerge?[1]["color"] as? Int) == 1
          && (diskBlocksAfterMerge?[2]["rExtra"] as? Int) == 7
          && Config().blocks.filter { $0.type == .apps }.count == 1)

    // 0.6 단일 apps + 별도 trash 레거시 설정 마이그레이션(백업 1회) 및 [앱 서랍] → 고정 앱들 → [휴지통] 가로·세로/드래그 경계 검증
    let singleTrashRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dock-single-trash-\(UUID().uuidString)")
    let singleTrashConfigURL = singleTrashRoot.appendingPathComponent("Snikt/config.json")
    let singleTrashBackupDir = singleTrashRoot.appendingPathComponent("backup")
    try FileManager.default.createDirectory(at: singleTrashConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let legacySingleWithTrash = Data(#"{"blocks":[{"type":"apps","title":"고정","apps":["com.apple.finder","com.apple.Safari"]},{"type":"running"},{"type":"usage"},{"type":"trash"}]}"#.utf8)
    try legacySingleWithTrash.write(to: singleTrashConfigURL)
    let migratedSingle = try Config.load(from: singleTrashConfigURL, backupDirectory: singleTrashBackupDir, now: fixedNow)
    let singleBackups1 = (try? FileManager.default.contentsOfDirectory(at: singleTrashBackupDir, includingPropertiesForKeys: nil)) ?? []
    let migratedSingleAgain = try Config.load(from: singleTrashConfigURL, backupDirectory: singleTrashBackupDir, now: fixedNow.addingTimeInterval(30))
    let singleBackups2 = (try? FileManager.default.contentsOfDirectory(at: singleTrashBackupDir, includingPropertiesForKeys: nil)) ?? []
    let singleSavedBackup = singleBackups1.first.flatMap { try? Data(contentsOf: $0) }
    try? FileManager.default.removeItem(at: singleTrashRoot)

    check("0.6 레거시 단일 apps + trash 설정도 읽을 때 별도 trash 제거 후 단일 날짜 백업 1회만 남김",
          migratedSingle.blocks == [
              Block(type: .apps, title: "고정", apps: ["com.apple.finder", "com.apple.Safari"]),
              Block(type: .running),
              Block(type: .usage),
          ]
          && migratedSingleAgain == migratedSingle
          && singleBackups1.count == 1
          && singleBackups2.count == 1
          && singleSavedBackup == legacySingleWithTrash)

    let sampleItems: [ShownItem] = [
        .app(AppEntry(id: "com.apple.finder", running: true)),
        .app(AppEntry(id: "com.apple.Safari", running: false)),
    ]
    let entriesWithPins = appsPlateEntries(for: sampleItems)
    let entriesEmpty = appsPlateEntries(for: [])

    // 실제 NSStackView 가로(bottom/top)·세로(left/right) 배치 좌표 검증
    func measurePlateOrder(position: DockPosition) -> [CGRect] {
        let buttons: [NSButton] = (0..<4).map { _ in
            let b = NSButton(frame: .zero)
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            return b
        }
        let containers = buttons.map {
            buildTileContainerView(button: $0, running: false, position: position, iconSize: 44, showResources: false, usage: nil, resourceStyle: .gauge).container
        }
        let stackView = NSStackView(views: containers)
        stackView.orientation = position.isVertical ? .vertical : .horizontal
        stackView.spacing = 6
        let plate = BlockPlateView(content: stackView, isVertical: position.isVertical, opacity: 0.2, resourceStyle: .gauge)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        host.contentView?.addSubview(plate)
        plate.layoutSubtreeIfNeeded()
        return buttons.map { $0.convert($0.bounds, to: nil) }
    }
    let hRectsBottom = measurePlateOrder(position: .bottom)
    let hRectsTop = measurePlateOrder(position: .top)
    let vRectsLeft = measurePlateOrder(position: .left)
    let vRectsRight = measurePlateOrder(position: .right)

    // 드래그 빈칸(placeholder) 및 순서 변경 시에도 앱 서랍=맨 앞, 휴지통=맨 끝 고정 검증
    let plateSlots: [AppsPlateSlotKind] = [
        .drawer,
        .pinned(.app("com.apple.finder")),
        .pinned(.app("com.apple.Safari")),
        .trash,
    ]
    let titledSlots: [AppsPlateSlotKind] = [.title] + plateSlots
    let emptySlots: [AppsPlateSlotKind] = [.drawer, .trash]

    let hDropPlate = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 100, y: 8, width: 260, height: 64), icons: [
        .init(appID: "com.apple.finder", midX: 185),
        .init(appID: "com.apple.Safari", midX: 245),
    ])]
    let vDropPlate = [AppsBlockDropArea(blockIndex: 0, frame: CGRect(x: 8, y: 200, width: 64, height: 260), icons: [
        .init(appID: "com.apple.finder", midX: 40, midY: 375),
        .init(appID: "com.apple.Safari", midX: 40, midY: 315),
    ])]
    // 서랍 위(맨 앞 바깥쪽)로 끌었을 때와 휴지통 위(맨 끝 바깥쪽)로 끌었을 때
    let dropOverDrawerH = classifyDrop(point: CGPoint(x: 120, y: 40), barFrame: CGRect(x: 100, y: 8, width: 400, height: 64), appsBlocks: hDropPlate, removable: true, position: .bottom, canFolderDrop: false)
    let dropOverTrashH = classifyDrop(point: CGPoint(x: 340, y: 40), barFrame: CGRect(x: 100, y: 8, width: 400, height: 64), appsBlocks: hDropPlate, removable: true, position: .bottom, canFolderDrop: false)
    let dropOverDrawerV = classifyDrop(point: CGPoint(x: 40, y: 440), barFrame: CGRect(x: 8, y: 200, width: 64, height: 400), appsBlocks: vDropPlate, removable: true, position: .left, canFolderDrop: false)
    let dropOverTrashV = classifyDrop(point: CGPoint(x: 40, y: 220), barFrame: CGRect(x: 8, y: 200, width: 64, height: 400), appsBlocks: vDropPlate, removable: true, position: .left, canFolderDrop: false)

    let reorderedFront = movePinnedApp("com.apple.Safari", in: [Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari"])], toBlock: 0, before: "com.apple.finder")
    let reorderedEnd = movePinnedApp("com.apple.finder", in: [Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari"])], toBlock: 0, before: nil)
    let shownFrontEntries = appsPlateEntries(for: show(reorderedFront, [])[0].items)
    let shownEndEntries = appsPlateEntries(for: show(reorderedEnd, [])[0].items)

    check("0.6 고정 앱 영역 [앱 서랍] → 고정 앱들 → [휴지통] 가로·세로 순서 및 드래그 경계 고정",
          entriesWithPins == [.drawer, .pinned(sampleItems[0]), .pinned(sampleItems[1]), .trash]
          && entriesEmpty == [.drawer, .trash]
          && hRectsBottom[0].minX < hRectsBottom[1].minX && hRectsBottom[1].minX < hRectsBottom[2].minX && hRectsBottom[2].minX < hRectsBottom[3].minX
          && hRectsTop[0].minX < hRectsTop[1].minX && hRectsTop[1].minX < hRectsTop[2].minX && hRectsTop[2].minX < hRectsTop[3].minX
          && vRectsLeft[0].midY > vRectsLeft[1].midY && vRectsLeft[1].midY > vRectsLeft[2].midY && vRectsLeft[2].midY > vRectsLeft[3].midY
          && vRectsRight[0].midY > vRectsRight[1].midY && vRectsRight[1].midY > vRectsRight[2].midY && vRectsRight[2].midY > vRectsRight[3].midY
          && appsPlatePlaceholderIndex(in: plateSlots, before: .app("com.apple.finder")) == 1
          && appsPlatePlaceholderIndex(in: plateSlots, before: .app("com.apple.Safari")) == 2
          && appsPlatePlaceholderIndex(in: plateSlots, before: nil) == 3
          && appsPlatePlaceholderIndex(in: titledSlots, before: .app("com.apple.finder")) == 2
          && appsPlatePlaceholderIndex(in: titledSlots, before: nil) == 4
          && appsPlatePlaceholderIndex(in: emptySlots, before: nil) == 1
          && dropOverDrawerH == .move(blockIndex: 0, beforeAppID: "com.apple.finder")
          && dropOverTrashH == .move(blockIndex: 0, beforeAppID: nil)
          && dropOverDrawerV == .move(blockIndex: 0, beforeAppID: "com.apple.finder")
          && dropOverTrashV == .move(blockIndex: 0, beforeAppID: nil)
          && shownFrontEntries.first == .drawer && shownFrontEntries.last == .trash
          && shownEndEntries.first == .drawer && shownEndEntries.last == .trash)

    // 리뷰 1 must 1 회귀: 다중 apps 병합 시 중복 제거 뒤 1개 남은 폴더(이름·추가 키), 원래 빈 폴더, 첫 블록 제목, 두 번째 블록의 비중복 추가 키 보존
    let r1Root = FileManager.default.temporaryDirectory.appendingPathComponent("dock-r1-must1-\(UUID().uuidString)")
    let r1ConfigURL = r1Root.appendingPathComponent("Snikt/config.json")
    let r1BackupDir = r1Root.appendingPathComponent("backup")
    try FileManager.default.createDirectory(at: r1ConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let r1RawJSON = #"""
    {
      "blocks": [
        {"type": "apps", "title": "First", "apps": ["a"], "color": 1},
        {"type": "apps", "title": "Second", "apps": [{"folder": "Work", "apps": ["a", "b"], "color": "red"}, {"folder": "Keep", "apps": []}, "c"], "color": 2, "note": "from-second", "tint": "blue"}
      ]
    }
    """#
    try Data(r1RawJSON.utf8).write(to: r1ConfigURL)
    let r1Loaded = try Config.load(from: r1ConfigURL, backupDirectory: r1BackupDir, now: fixedNow)
    let r1DiskRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: r1ConfigURL)) as? [String: Any]
    let r1DiskBlocks = r1DiskRaw?["blocks"] as? [[String: Any]]
    try? FileManager.default.removeItem(at: r1Root)

    let fallbackTitleMerged = coalesceAppsBlocks([
        Block(type: .apps, title: nil, apps: ["a"]),
        Block(type: .apps, title: "FromSecond", apps: ["b"]),
    ])
    check("리뷰 1 must 1: 다중 apps 병합 시 1개 남은 폴더 이름·추가 키, 빈 폴더, 첫/후속 블록 제목, 뒤 블록 모르는 키 보존",
          r1Loaded.blocks.count == 1
          && r1Loaded.blocks[0].title == "First"
          && fallbackTitleMerged.blocks.first?.title == "FromSecond"
          && r1Loaded.blocks[0].apps == [
              .app("a"),
              .folder(AppFolder(name: "Work", apps: ["b"], extraFields: ["color": .string("red")])),
              .folder(AppFolder(name: "Keep", apps: [])),
              .app("c"),
          ]
          && (r1DiskBlocks?[0]["color"] as? Int) == 1
          && (r1DiskBlocks?[0]["note"] as? String) == "from-second"
          && (r1DiskBlocks?[0]["tint"] as? String) == "blue")

    // 리뷰 1 should 1 회귀: 앱 열기가 실패하거나 URL 없는 타일의 PID 활성화 실패 시 ⌥ / ⌥⌘ 후속 가리기 차단
    check("리뷰 1 should 1: 앱 열기 오류 또는 URL 부재+미활성화 시 다른 앱을 숨기지 않음",
          shouldPerformPostOpenHide(hasAppURL: true, activatedFallbackPIDApp: false, openErrorPresent: false) == true
          && shouldPerformPostOpenHide(hasAppURL: true, activatedFallbackPIDApp: false, openErrorPresent: true) == false
          && shouldPerformPostOpenHide(hasAppURL: false, activatedFallbackPIDApp: true, openErrorPresent: false) == true
          && shouldPerformPostOpenHide(hasAppURL: false, activatedFallbackPIDApp: false, openErrorPresent: false) == false)

    // 리뷰 1 should 2 회귀: 외부 .app 끌기 시 빈칸 개폐로 휴지통이 25pt 밀려도 기준 자리(baseline) 판정으로 진동 없음
    let baselineTrash = CGRect(x: 575, y: 12, width: 48, height: 48)
    let shiftedTrash = CGRect(x: 600, y: 12, width: 48, height: 48)
    let steadyRightPoint = CGPoint(x: 632, y: 30) // 밀린 휴지통 안이지만 기준 휴지통 밖
    var placeholderOpen = true
    var verdictsRight: [Bool] = []
    for _ in 0..<8 {
        let liveRect = placeholderOpen ? shiftedTrash : baselineTrash
        let overTrash = isExternalDragOverTrash(point: steadyRightPoint, liveTrashRect: liveRect, baselineTrashRect: baselineTrash, isAppBundleDrag: true)
        verdictsRight.append(overTrash)
        placeholderOpen = !overTrash
    }
    let steadyInsidePoint = CGPoint(x: 590, y: 30) // 기준 휴지통 안
    var verdictsInside: [Bool] = []
    for _ in 0..<8 {
        let liveRect = placeholderOpen ? shiftedTrash : baselineTrash
        let overTrash = isExternalDragOverTrash(point: steadyInsidePoint, liveTrashRect: liveRect, baselineTrashRect: baselineTrash, isAppBundleDrag: true)
        verdictsInside.append(overTrash)
        placeholderOpen = !overTrash
    }
    let normalFileOnShifted = isExternalDragOverTrash(point: steadyRightPoint, liveTrashRect: shiftedTrash, baselineTrashRect: baselineTrash, isAppBundleDrag: false)
    check("리뷰 1 should 2: .app 끌기 중 포인터 정지 시 8회 연속 평가해도 휴지통/고정 판정이 진동하지 않음",
          verdictsRight == Array(repeating: false, count: 8)
          && verdictsInside == Array(repeating: true, count: 8)
          && normalFileOnShifted == true)

    // 리뷰 1 should 3 회귀: 백업이나 저장이 실패해도 원본 파일은 보존하고 병합된 설정을 메모리에 돌려주며 migrationError 보고
    let r1FailRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dock-r1-should3-\(UUID().uuidString)")
    let r1FailConfigURL = r1FailRoot.appendingPathComponent("Snikt/config.json")
    let r1BlockedBackupFile = r1FailRoot.appendingPathComponent("not-a-directory")
    try FileManager.default.createDirectory(at: r1FailConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("block".utf8).write(to: r1BlockedBackupFile) // 파일이 가로막아 백업 폴더 생성 실패 유도
    let validNeedsMergeData = Data(#"{"blocks":[{"type":"apps","apps":["com.apple.finder"]},{"type":"apps","apps":["com.apple.Safari"]},{"type":"trash"}]}"#.utf8)
    try validNeedsMergeData.write(to: r1FailConfigURL)
    let fallbackLoaded = try Config.loadWithMigrationWarning(from: r1FailConfigURL, backupDirectory: r1BlockedBackupFile, now: fixedNow)
    let diskStillOriginal = (try? Data(contentsOf: r1FailConfigURL)) == validNeedsMergeData
    try? FileManager.default.removeItem(at: r1FailRoot)

    check("리뷰 1 should 3: 백업/저장 실패 시 원본 보존 + 예외 대신 병합된 설정을 메모리에 반환 + migrationError 전달",
          fallbackLoaded.config.blocks == [Block(type: .apps, apps: ["com.apple.finder", "com.apple.Safari"])]
          && fallbackLoaded.migrationError != nil
          && diskStillOriginal)

    // 리뷰 1 nit 4 회귀: SNIKT_SUPPORT_DIR 만 지정한 격리 실행은 실제 백업 폴더 대신 지원 폴더 아래 backup 사용
    let defaultHomeBackup = URL.applicationSupportDirectory.appending(path: "Snikt/backup")
    check("리뷰 1 nit 4: SNIKT_SUPPORT_DIR 지정 시 백업 경로가 지원 폴더 하위 backup 으로 자동 격리됨",
          Config.resolvedBackupDirectory(explicit: nil, env: ["SNIKT_SUPPORT_DIR": "/tmp/iso-dock"]) == URL(fileURLWithPath: "/tmp/iso-dock/backup")
          && Config.resolvedBackupDirectory(explicit: nil, env: ["SNIKT_SUPPORT_DIR": "/tmp/iso-dock", "SNIKT_BACKUP_DIR": "/tmp/custom-bak"]) == URL(fileURLWithPath: "/tmp/custom-bak")
          && Config.resolvedBackupDirectory(explicit: URL(fileURLWithPath: "/tmp/exp"), env: ["SNIKT_BACKUP_DIR": "/tmp/custom-bak"]) == URL(fileURLWithPath: "/tmp/exp")
          && Config.resolvedBackupDirectory(explicit: nil, env: [:]) == defaultHomeBackup)

    // 0.7 회귀 A: 앱 서랍 페이지 넘김(고무줄·끌기 거리/속도·가로/세로 트랙패드·관성 차단·마우스 휠)
    check("서랍 첫·끝 쪽 고무줄 감쇠 및 중간 쪽 1:1 이동",
          abs(drawerRubberBandOffset(100, currentPage: 0, pageCount: 3) - 28) < 0.001
          && drawerRubberBandOffset(-100, currentPage: 0, pageCount: 3) == -100
          && abs(drawerRubberBandOffset(-100, currentPage: 2, pageCount: 3) - (-28)) < 0.001
          && drawerRubberBandOffset(100, currentPage: 2, pageCount: 3) == 100
          && drawerRubberBandOffset(100, currentPage: 1, pageCount: 3) == 100
          && abs(drawerRubberBandOffset(100, currentPage: 0, pageCount: 1) - 28) < 0.001
          && abs(drawerRubberBandOffset(-100, currentPage: 0, pageCount: 1) - (-28)) < 0.001
          && drawerPageStripOriginX(currentPage: 1, pageCount: 3, pageWidth: 1000, dragOffset: -120) == -1120)

    check("서랍 마우스 끌기 거리·속도 판정(1회 최대 1쪽·미세 흔들림·반대 방향 빠른 되튕김 제자리)",
          drawerPageTurnTarget(currentPage: 0, pageCount: 3, translationX: -200, velocityX: 0, pageWidth: 1000) == 1
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: 200, velocityX: 0, pageWidth: 1000) == 0
          && drawerPageTurnTarget(currentPage: 0, pageCount: 3, translationX: -200, velocityX: 900, pageWidth: 1000) == 0
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: 200, velocityX: -900, pageWidth: 1000) == 1
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: -40, velocityX: -500, pageWidth: 1000) == 2
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: 40, velocityX: 500, pageWidth: 1000) == 0
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: -5, velocityX: -600, pageWidth: 1000) == 1
          && drawerPageTurnTarget(currentPage: 1, pageCount: 3, translationX: -50, velocityX: -100, pageWidth: 1000) == 1
          && drawerPageTurnTarget(currentPage: 2, pageCount: 3, translationX: -300, velocityX: -800, pageWidth: 1000) == 2
          && drawerPageTurnTarget(currentPage: 0, pageCount: 1, translationX: -300, velocityX: -800, pageWidth: 1000) == 0)

    // 리뷰 1 should 5 회귀: 대각선 쓸기 중 초반 잠긴 축 유지(-30,+28 -> -50,+52 에서 방향 반전 없음)
    let locked1 = lockedDrawerScrollAxis(current: nil, deltaX: -30, deltaY: 28)
    let locked2 = lockedDrawerScrollAxis(current: locked1, deltaX: -50, deltaY: 52)
    check("서랍 트랙패드 가로·세로 스크롤 1회 1쪽·관성 차단·초반 주축 잠금",
          locked1 == .horizontal
          && locked2 == .horizontal
          && drawerScrollDelta(for: locked2, deltaX: -50, deltaY: 52) == -50
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: -50, totalDeltaY: 52, pageWidth: 1000, isMomentum: false, lockedAxis: locked2) == 0
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: -100, totalDeltaY: 120, pageWidth: 1000, isMomentum: false, lockedAxis: locked2) == 1
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: -120, totalDeltaY: 10, pageWidth: 1000, isMomentum: false) == 1
          && drawerScrollTurnTarget(currentPage: 1, pageCount: 3, totalDeltaX: 120, totalDeltaY: -5, pageWidth: 1000, isMomentum: false) == 0
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: 5, totalDeltaY: -120, pageWidth: 1000, isMomentum: false) == 1
          && drawerScrollTurnTarget(currentPage: 1, pageCount: 3, totalDeltaX: -5, totalDeltaY: 120, pageWidth: 1000, isMomentum: false) == 0
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: -300, totalDeltaY: 0, pageWidth: 1000, isMomentum: true) == 0
          && drawerScrollTurnTarget(currentPage: 0, pageCount: 3, totalDeltaX: -30, totalDeltaY: 0, pageWidth: 1000, isMomentum: false) == 0)

    // 리뷰 1 should 4 회귀: 비정밀 휠의 작은 1칸(-0.1)도 1쪽 이동(0.25초 쿨다운 유지)
    check("서랍 마우스 휠(비정밀 -0.1 포함)·관성 차단·연속 쿨다운",
          drawerDiscreteWheelStep(deltaX: 0, deltaY: -0.1, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.5) == 1
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: 0.1, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.5) == -1
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: 0, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.5) == 0
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: -1, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.5) == 1
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: 1, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.5) == -1
          && drawerDiscreteWheelStep(deltaX: -20, deltaY: 0, hasPreciseDeltas: true, isMomentum: false, elapsedSinceLastTurn: 0.5) == 1
          && drawerDiscreteWheelStep(deltaX: -8, deltaY: 0, hasPreciseDeltas: true, isMomentum: false, elapsedSinceLastTurn: 0.5) == 0
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: -3, hasPreciseDeltas: false, isMomentum: true, elapsedSinceLastTurn: 0.5) == 0
          && drawerDiscreteWheelStep(deltaX: 0, deltaY: -3, hasPreciseDeltas: false, isMomentum: false, elapsedSinceLastTurn: 0.1) == 0)

    // 리뷰 1 must 1·2 회귀: 타일 교체 후 재부착 이어가기·고정 해제 시 즉시 중단·튀는 중 확대 해제
    check("콜드 실행 튐 반복 판정(최소 1회·완료 종료·8초 상한·타일 소실/동작줄이기 즉시 정지)",
          nextLaunchBounceStep(completedCycles: 0, elapsed: 0.2, isFinishedLaunching: true, hasTargetTile: true) == .keepBouncing
          && nextLaunchBounceStep(completedCycles: 1, elapsed: 0.6, isFinishedLaunching: true, hasTargetTile: true) == .stopAfterCurrentCycle
          && nextLaunchBounceStep(completedCycles: 1, elapsed: 0.6, isFinishedLaunching: false, hasTargetTile: true) == .keepBouncing
          && nextLaunchBounceStep(completedCycles: 5, elapsed: 7.9, isFinishedLaunching: false, hasTargetTile: true) == .keepBouncing
          && nextLaunchBounceStep(completedCycles: 14, elapsed: 8.0, isFinishedLaunching: false, hasTargetTile: true) == .stopAfterCurrentCycle
          && nextLaunchBounceStep(completedCycles: 1, elapsed: 0.5, isFinishedLaunching: false, hasTargetTile: false) == .stopImmediately
          && nextLaunchBounceStep(completedCycles: 0, elapsed: 0.1, isFinishedLaunching: false, hasTargetTile: true, reduceMotion: true) == .stopImmediately
          && effectiveMagnificationScale(baseScale: 1.45, isBouncing: true) == 1.0
          && effectiveMagnificationScale(baseScale: 1.45, isBouncing: false) == 1.45)

    // 리뷰 1 must 2·should 3 회귀: 4방향 패널 여유 공간(하단 확대 시 여유 불변, 상단 확대 시 위쪽 0.48배 유지)
    let bottomHeadroom = barHeadroomInsets(iconSize: 44, position: .bottom, magnification: false, reduceMotion: false)
    let topHeadroom = barHeadroomInsets(iconSize: 44, position: .top, magnification: false, reduceMotion: false)
    let topMag32 = barHeadroomInsets(iconSize: 32, position: .top, magnification: true, reduceMotion: false)
    let bottomMag32 = barHeadroomInsets(iconSize: 32, position: .bottom, magnification: true, reduceMotion: false)
    let leftHeadroom = barHeadroomInsets(iconSize: 44, position: .left, magnification: false, reduceMotion: false)
    let rightHeadroom = barHeadroomInsets(iconSize: 44, position: .right, magnification: false, reduceMotion: false)
    let magHeadroom = barHeadroomInsets(iconSize: 44, position: .bottom, magnification: true, reduceMotion: false)
    let reducedHeadroom = barHeadroomInsets(iconSize: 44, position: .bottom, magnification: true, reduceMotion: true)
    check("4방향 실행 튐·확대 패널 여유 공간(상단 확대 위쪽 여유 유지·하단 여유 불변·동작 줄이기)",
          bottomHeadroom.top == 22 && bottomHeadroom.bottom == 0 && bottomHeadroom.left == 0 && bottomHeadroom.right == 0
          && topHeadroom.bottom == 22 && topHeadroom.top == 0
          && topMag32.top == 16 && topMag32.bottom == 16 && topMag32.left == 8 && topMag32.right == 8
          && bottomMag32.top == 16 && bottomMag32.bottom == 0
          && leftHeadroom.right == 22 && leftHeadroom.left == 0
          && rightHeadroom.left == 22 && rightHeadroom.right == 0
          && magHeadroom.top == 22 && magHeadroom.left == 11 && magHeadroom.right == 11
          && reducedHeadroom.top == 0 && reducedHeadroom.left == 0 && reducedHeadroom.bottom == 0 && reducedHeadroom.right == 0)

    // 0.8 A: 로그인 시 자동 시작 (config 기본값·/Applications+격리 경계·동기화 판정·메뉴 표시)
    do {
        let tmp08 = FileManager.default.temporaryDirectory.appending(path: "snikt-08-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp08, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp08) }
        let loginCfgURL = tmp08.appending(path: "login-config.json")
        try #"{"blocks": []}"#.write(to: loginCfgURL, atomically: true, encoding: .utf8)
        let loadedDefault = try Config.load(from: loginCfgURL)
        let updatedOff = try Config.update(at: loginCfgURL, .startAtLogin(false))
        let reloadedOff = try Config.load(from: loginCfgURL)
        check("0.8 A: startAtLogin 기본값 true 및 저장·읽기",
              loadedDefault.startAtLogin == true
              && updatedOff.startAtLogin == false
              && reloadedOff.startAtLogin == false)

        check("0.8 A: /Applications + SNIKT_SUPPORT_DIR 격리 경계",
              canManageStartAtLogin(bundlePath: "/Applications/Snikt.app", env: [:]) == true
              && canManageStartAtLogin(bundlePath: "/Applications/Snikt.app", env: ["SNIKT_SUPPORT_DIR": "/tmp/test"]) == false
              && canManageStartAtLogin(bundlePath: "/Users/example/build/Snikt.app", env: [:]) == false
              && canManageStartAtLogin(bundlePath: "/tmp/Snikt.app", env: [:]) == false)

        check("0.8 A: 로그인 자동 시작 동기화 판정(첫 등록·notFound 포함·사용자 해제 존중·승인 필요 재요청 금지)",
              evaluateStartAtLoginSync(canManage: false, configEnabled: true, status: .notRegistered, alreadyAttempted: false) == .noOp
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .notRegistered, alreadyAttempted: false) == .register
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .notRegistered, alreadyAttempted: true) == .noOp
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .notFound, alreadyAttempted: false) == .register
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .notFound, alreadyAttempted: true) == .noOp
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .requiresApproval, alreadyAttempted: false) == .noOp
              && evaluateStartAtLoginSync(canManage: true, configEnabled: true, status: .enabled, alreadyAttempted: true) == .noOp
              && evaluateStartAtLoginSync(canManage: true, configEnabled: false, status: .enabled, alreadyAttempted: true) == .unregister
              && evaluateStartAtLoginSync(canManage: true, configEnabled: false, status: .notRegistered, alreadyAttempted: true) == .noOp)

        let mDisabled = startAtLoginMenuDisplay(canManage: false, status: .enabled, lastError: nil)
        let mEnabled = startAtLoginMenuDisplay(canManage: true, status: .enabled, lastError: nil)
        let mApproval = startAtLoginMenuDisplay(canManage: true, status: .requiresApproval, lastError: nil)
        let mError = startAtLoginMenuDisplay(canManage: true, status: .notRegistered, lastError: "권한 오류")
        let mErrorNotFound = startAtLoginMenuDisplay(canManage: true, status: .notFound, lastError: "등록 거부")
        check("0.8 A: 우클릭 메뉴 표시(실제 등록 상태 체크·승인 필요·재실행 후 유지된 오류 사유)",
              !mDisabled.enabled && !mDisabled.checked && mDisabled.title.contains("/Applications")
              && mEnabled.enabled && mEnabled.checked && mEnabled.title == "로그인 시 자동 시작"
              && mApproval.enabled && !mApproval.checked && mApproval.title.contains("승인 필요")
              && mError.enabled && !mError.checked && mError.title.contains("등록 실패")
              && mErrorNotFound.enabled && !mErrorNotFound.checked && mErrorNotFound.title.contains("등록 실패"))

        let suiteName = "io.github.lokihost.snikt.test.startAtLogin.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        let initiallyNil = loadPersistedStartAtLoginError(defaults: isolatedDefaults) == nil
        savePersistedStartAtLoginError("SMAppService 등록 거부", defaults: isolatedDefaults)
        let reloaded = loadPersistedStartAtLoginError(defaults: isolatedDefaults)
        let displayReloaded = startAtLoginMenuDisplay(canManage: true, status: .notFound, lastError: reloaded)
        savePersistedStartAtLoginError("", defaults: isolatedDefaults)
        let clearedEmpty = loadPersistedStartAtLoginError(defaults: isolatedDefaults) == nil
        savePersistedStartAtLoginError("다시 실패", defaults: isolatedDefaults)
        savePersistedStartAtLoginError(nil, defaults: isolatedDefaults)
        let clearedNil = loadPersistedStartAtLoginError(defaults: isolatedDefaults) == nil
        check("0.8 A: 등록 실패 사유 UserDefaults 영속 저장·재조회·초기화",
              initiallyNil
              && reloaded == "SMAppService 등록 거부"
              && displayReloaded.title.contains("SMAppService 등록 거부")
              && clearedEmpty
              && clearedNil)
    } catch {
        check("0.8 A: 로그인 자동 시작 설정 파일 테스트", false)
    }

    // 0.8 B: 스마트 가리기 (hideMode 호환·좌표 변환·4방향 겹침/살짝 닿음/제외/전체화면·유지 시간 판정)
    do {
        let tmp08b = FileManager.default.temporaryDirectory.appending(path: "snikt-08b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp08b, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp08b) }
        let hideCfgURL = tmp08b.appending(path: "hidemode-config.json")
        try #"{"appearance": {"autoHide": true}}"#.write(to: hideCfgURL, atomically: true, encoding: .utf8)
        let legacyTrue = try Config.load(from: hideCfgURL)
        try #"{"appearance": {"autoHide": false}}"#.write(to: hideCfgURL, atomically: true, encoding: .utf8)
        let legacyFalse = try Config.load(from: hideCfgURL)
        try #"{"appearance": {"autoHide": true, "hideMode": "smart"}}"#.write(to: hideCfgURL, atomically: true, encoding: .utf8)
        let explicitSmart = try Config.load(from: hideCfgURL)
        let updatedAlways = try Config.update(at: hideCfgURL, .appearance({ var a = $0; a.hideMode = .always; return a }))
        check("0.8 B: hideMode 역호환(autoHide true→always, false→never, hideMode 우선)",
              legacyTrue.appearance.hideMode == .always && legacyTrue.appearance.autoHide == true
              && legacyFalse.appearance.hideMode == .never && legacyFalse.appearance.autoHide == false
              && explicitSmart.appearance.hideMode == .smart
              && updatedAlways.appearance.hideMode == .always && updatedAlways.appearance.autoHide == true)

        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1200)
        let dockBottom = CGRect(x: 560, y: 8, width: 800, height: 73)    // y: 8..81
        let dockTop = CGRect(x: 560, y: 1119, width: 800, height: 73)    // y: 1119..1192
        let dockLeft = CGRect(x: 8, y: 200, width: 73, height: 800)      // x: 8..81
        let dockRight = CGRect(x: 1839, y: 200, width: 73, height: 800)  // x: 1839..1912
        let dockPID: pid_t = 999

        func win(_ rect: CGRect, layer: Int = 0, pid: pid_t = 100, min: Bool = false, hid: Bool = false, reg: Bool = true, on: Bool = true) -> SmartHideWindowInfo {
            SmartHideWindowInfo(bounds: rect, layer: layer, ownerPID: pid, isMinimized: min, isHiddenApp: hid, isRegularApp: reg, isOnScreen: on)
        }

        check("0.8 B: Quartz→AppKit 좌표 변환",
              quartzRectToAppKit(CGRect(x: 100, y: 50, width: 400, height: 300), primaryScreenHeight: 1200)
              == CGRect(x: 100, y: 850, width: 400, height: 300))

        // 리뷰 1 should 1 회귀: 튐·확대 투명 여유(bar.edgeInsets)는 스마트 가리기 겹침 판정에서 제외
        let bottomWithHeadroom = CGRect(x: 549, y: 8, width: 822, height: 95) // 보이는 판 y: 8..81, 위쪽 여유 22pt, 좌우 11pt
        let bottomHeadroomInsets = barHeadroomInsets(iconSize: 44, position: .bottom, magnification: true, reduceMotion: false)
        let visibleDockOnly = smartHideDockRect(visibleBarFrame: bottomWithHeadroom, headroom: bottomHeadroomInsets)
        check("0.8 B: 스마트 가리기 투명 여유 제외(y=85 창 미겹침·y=80 창 겹침)",
              visibleDockOnly == CGRect(x: 560, y: 8, width: 800, height: 73)
              && !smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 85, width: 500, height: 400))], dockFrame: visibleDockOnly, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 80, width: 500, height: 400))], dockFrame: visibleDockOnly, screen: screen, sniktPID: dockPID))

        check("0.8 B: 4방향 겹침·살짝 닿음(1pt)·바깥 경계 미겹침",
              smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 80, width: 500, height: 400))], dockFrame: dockBottom, screen: screen, sniktPID: dockPID)
              && !smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 81, width: 500, height: 400))], dockFrame: dockBottom, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 700, width: 500, height: 420))], dockFrame: dockTop, screen: screen, sniktPID: dockPID)
              && !smartHideHasOverlappingWindow(windows: [win(CGRect(x: 600, y: 700, width: 500, height: 419))], dockFrame: dockTop, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(CGRect(x: 80, y: 300, width: 500, height: 400))], dockFrame: dockLeft, screen: screen, sniktPID: dockPID)
              && !smartHideHasOverlappingWindow(windows: [win(CGRect(x: 81, y: 300, width: 500, height: 400))], dockFrame: dockLeft, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(CGRect(x: 1400, y: 300, width: 440, height: 400))], dockFrame: dockRight, screen: screen, sniktPID: dockPID)
              && !smartHideHasOverlappingWindow(windows: [win(CGRect(x: 1400, y: 300, width: 439, height: 400))], dockFrame: dockRight, screen: screen, sniktPID: dockPID))

        check("0.8 B: 제외 대상(최소화·숨긴 앱·Snikt 자신·바탕화면 층·비정규·다른 화면) 및 전체 화면 창",
              !smartHideHasOverlappingWindow(windows: [
                  win(dockBottom, min: true),
                  win(dockBottom, hid: true),
                  win(dockBottom, pid: dockPID),
                  win(screen, layer: -2147483623),
                  win(screen, layer: 25),
                  win(dockBottom, reg: false),
                  win(dockBottom, on: false),
                  win(CGRect(x: 2000, y: 0, width: 1000, height: 800)),
              ], dockFrame: dockBottom, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(screen)], dockFrame: dockBottom, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(screen)], dockFrame: dockTop, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(screen)], dockFrame: dockLeft, screen: screen, sniktPID: dockPID)
              && smartHideHasOverlappingWindow(windows: [win(screen)], dockFrame: dockRight, screen: screen, sniktPID: dockPID))

        let smartShownOverlap = AutoHideContext(
            hideMode: .smart, hasOverlappingWindow: true, isCurrentlyHidden: false,
            pointer: CGPoint(x: 960, y: 500), screen: screen, position: .bottom, visibleBarFrame: dockBottom
        )
        let smartHiddenOverlapEdge = AutoHideContext(
            hideMode: .smart, hasOverlappingWindow: true, isCurrentlyHidden: true,
            pointer: CGPoint(x: 960, y: 1), screen: screen, position: .bottom, visibleBarFrame: dockBottom
        )
        let smartHiddenOverlapAway = AutoHideContext(
            hideMode: .smart, hasOverlappingWindow: true, isCurrentlyHidden: true,
            pointer: CGPoint(x: 960, y: 500), screen: screen, position: .bottom, visibleBarFrame: dockBottom
        )
        let smartHiddenClearAway = AutoHideContext(
            hideMode: .smart, hasOverlappingWindow: false, isCurrentlyHidden: true,
            pointer: CGPoint(x: 960, y: 500), screen: screen, position: .bottom, visibleBarFrame: dockBottom
        )
        let smartShownClearAway = AutoHideContext(
            hideMode: .smart, hasOverlappingWindow: false, isCurrentlyHidden: false,
            pointer: CGPoint(x: 960, y: 500), screen: screen, position: .bottom, visibleBarFrame: dockBottom
        )
        check("0.8 B: 스마트 가리기 표시/숨김·가장자리 등장·깜박임 방지 유지 시간 판정",
              evaluateAutoHideDecision(smartShownOverlap) == .scheduleHide(delay: autoHideLeaveDelay)
              && evaluateAutoHideDecision(smartHiddenOverlapEdge) == .showImmediately
              && evaluateAutoHideDecision(smartHiddenOverlapAway) == .stayHidden
              && evaluateAutoHideDecision(smartHiddenClearAway) == .scheduleShow(delay: smartHideShowDelay)
              && evaluateAutoHideDecision(smartShownClearAway) == .keepShown)
    } catch {
        check("0.8 B: 스마트 가리기 설정 테스트", false)
    }

    // 0.8 C: 다운로드 진행 표시 (폴더 식별·임시 파일·복수 합산·전체 크기 미상 미확정·완료 튐·동작 줄이기)
    do {
        let dlURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        let deskURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop")
        check("0.8 C: 다운로드 폴더 판별 및 임시 파일 확장자(.crdownload/.download/.part)",
              isDownloadsFolderURL(dlURL, downloadsURL: dlURL)
              && !isDownloadsFolderURL(deskURL, downloadsURL: dlURL)
              && isIncompleteDownloadFilename("archive.zip.crdownload")
              && isIncompleteDownloadFilename("movie.mp4.DOWNLOAD")
              && isIncompleteDownloadFilename("iso.part")
              && !isIncompleteDownloadFilename(".part")
              && !isIncompleteDownloadFilename("report.pdf"))

        check("0.8 C: 다운로드 진행률 합산·전체 크기 미상 미확정·임시 파일 fallback",
              aggregateDownloadProgress(published: [], tempFileCount: 0) == .idle
              && aggregateDownloadProgress(published: [], tempFileCount: 2) == .indeterminate
              && aggregateDownloadProgress(published: [DownloadProgressSample(completedUnitCount: 50, totalUnitCount: 100, isIndeterminate: false)], tempFileCount: 0) == .determinate(0.5)
              && aggregateDownloadProgress(published: [
                  DownloadProgressSample(completedUnitCount: 20, totalUnitCount: 100, isIndeterminate: false),
                  DownloadProgressSample(completedUnitCount: 80, totalUnitCount: 300, isIndeterminate: false),
              ], tempFileCount: 0) == .determinate(0.25)
              && aggregateDownloadProgress(published: [
                  DownloadProgressSample(completedUnitCount: 50, totalUnitCount: 100, isIndeterminate: false),
                  DownloadProgressSample(completedUnitCount: 10, totalUnitCount: -1, isIndeterminate: false),
              ], tempFileCount: 0) == .indeterminate
              && aggregateDownloadProgress(published: [
                  DownloadProgressSample(completedUnitCount: 50, totalUnitCount: 100, isIndeterminate: true),
              ], tempFileCount: 0) == .indeterminate)

        check("0.8 C: 다운로드 완료 시 1회 튐 판정(동작 줄이기·취소 시 생략)",
              shouldBounceOnDownloadTransition(from: .determinate(0.95), to: .idle, reduceMotion: false)
              && shouldBounceOnDownloadTransition(from: .indeterminate, to: .idle, reduceMotion: false)
              && !shouldBounceOnDownloadTransition(from: .determinate(0.95), to: .idle, reduceMotion: false, wasCancelled: true)
              && !shouldBounceOnDownloadTransition(from: .determinate(0.95), to: .idle, reduceMotion: true)
              && !shouldBounceOnDownloadTransition(from: .idle, to: .determinate(0.2), reduceMotion: false)
              && !shouldBounceOnDownloadTransition(from: .idle, to: .idle, reduceMotion: false))

        var tracker = DownloadCancelTracker()
        // A 취소 뒤 B 아직 진행 중 → B 정상 완료 → 1회 튐
        tracker.recordItemFinished(wasCancelled: true)
        let midCancel = tracker.consumeCancelledForTransition(to: .determinate(0.6))
        tracker.recordItemFinished(wasCancelled: false)
        let finalCancelAfterNormal = tracker.consumeCancelledForTransition(to: .idle)
        let bounceWhenSecondCompletes = shouldBounceOnDownloadTransition(from: .determinate(0.95), to: .idle, reduceMotion: false, wasCancelled: finalCancelAfterNormal)
        // A 정상 완료 뒤 B 취소 → 안 튐
        tracker.recordItemFinished(wasCancelled: false)
        _ = tracker.consumeCancelledForTransition(to: .determinate(0.4))
        tracker.recordItemFinished(wasCancelled: true)
        // 임시 파일이 잠깐 남아 .indeterminate 를 거쳐 .idle 로 가도 취소 기억 유지
        _ = tracker.consumeCancelledForTransition(to: .indeterminate)
        let finalCancelWhenLastCancelled = tracker.consumeCancelledForTransition(to: .idle)
        let noBounceWhenLastCancelled = !shouldBounceOnDownloadTransition(from: .indeterminate, to: .idle, reduceMotion: false, wasCancelled: finalCancelWhenLastCancelled)
        // 소비 뒤 다음 다운로드는 초기화 상태
        let resetAfterIdle = !tracker.consumeCancelledForTransition(to: .idle)
        check("0.8 C: 복수 다운로드 중 일부 취소 시 마지막 완료 항목 기준으로만 튐 생략",
              !midCancel && !finalCancelAfterNormal && bounceWhenSecondCompletes
              && finalCancelWhenLastCancelled && noBounceWhenLastCancelled && resetAfterIdle)

        // 리뷰 1 should 2 회귀: 미확정 진행 막대 갱신 반복 시 동일 상태·크기면 애니메이션 유지
        let barBounds = CGRect(x: 0, y: 0, width: 36, height: 4)
        check("0.8 C: 미확정 진행 막대 애니메이션 유지 판정(상태·크기 동일 시 재시작 안 함)",
              shouldKeepIndeterminateSlideAnimation(previousState: .indeterminate, nextState: .indeterminate, previousBounds: barBounds, nextBounds: barBounds, previousReduceMotion: false, nextReduceMotion: false, hasActiveAnimation: true)
              && !shouldKeepIndeterminateSlideAnimation(previousState: .idle, nextState: .indeterminate, previousBounds: barBounds, nextBounds: barBounds, previousReduceMotion: false, nextReduceMotion: false, hasActiveAnimation: true)
              && !shouldKeepIndeterminateSlideAnimation(previousState: .indeterminate, nextState: .indeterminate, previousBounds: barBounds, nextBounds: CGRect(x: 0, y: 0, width: 52, height: 4), previousReduceMotion: false, nextReduceMotion: false, hasActiveAnimation: true)
              && !shouldKeepIndeterminateSlideAnimation(previousState: .indeterminate, nextState: .indeterminate, previousBounds: barBounds, nextBounds: barBounds, previousReduceMotion: false, nextReduceMotion: false, hasActiveAnimation: false))
    }

    // 0.8 D: 0.7 리뷰 남은 2건 (튐 시작 확대 1.45→1.0 실제 레이어 애니메이션 + refreshApps 재부착 호출 회귀 잠금)
    do {
        check("0.8 D: 튐 시작 확대 해제 짧은 애니메이션 시간(동작 줄이기 시 0)",
              DockMotion(reduceMotion: false).bounceMagnificationResetDuration == 0.10
              && DockMotion(reduceMotion: true).bounceMagnificationResetDuration == 0)

        // 리뷰 1 must 2 회귀: NSView 에 딸린 실제 CALayer 에 확대 1.45→1.0 애니메이션 키가 생기는지 직접 검증
        MainActor.assumeIsolated {
            let testView = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
            testView.wantsLayer = true
            let layer = testView.layer!
            layer.transform = CATransform3DMakeScale(1.45, 1.45, 1)
            applyMagnificationReset(to: layer, duration: DockMotion(reduceMotion: false).bounceMagnificationResetDuration)
            let anim = layer.animation(forKey: "magnificationReset") as? CABasicAnimation
            let animatedOK = anim != nil
                && anim?.keyPath == "transform"
                && abs((anim?.duration ?? 0) - 0.10) < 0.001
                && CATransform3DEqualToTransform(layer.transform, CATransform3DIdentity)

            layer.transform = CATransform3DMakeScale(1.45, 1.45, 1)
            applyMagnificationReset(to: layer, duration: DockMotion(reduceMotion: true).bounceMagnificationResetDuration)
            let reducedOK = layer.animation(forKey: "magnificationReset") == nil
                && CATransform3DEqualToTransform(layer.transform, CATransform3DIdentity)

            check("0.8 D: NSView 레이어 확대 1.45→1.0 명시적 transform 애니메이션 생성 및 동작 줄이기 생략",
                  animatedOK && reducedOK)
        }

        // 리뷰 1 nit 1 반영: 주석 줄을 제거한 실행 코드 기준으로 호출 여부를 검증
        func stripLineComments(_ source: Substring) -> String {
            source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                if let commentRange = line.range(of: "//") {
                    return String(line[..<commentRange.lowerBound])
                }
                return String(line)
            }.joined(separator: "\n")
        }

        let mainSwiftURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "main.swift")
        let mainSrc = (try? String(contentsOf: mainSwiftURL, encoding: .utf8)) ?? ""

        func extractMethodBody(_ signaturePrefix: String) -> String {
            guard let start = mainSrc.range(of: signaturePrefix)?.lowerBound else { return "" }
            let after = mainSrc[start...]
            let tail = after.dropFirst(signaturePrefix.count)
            let markers = ["\n    func ", "\n    @objc func ", "\n    private var ", "\n    var ", "\n}"]
            let end = markers.compactMap { tail.range(of: $0)?.lowerBound }.min() ?? after.endIndex
            return stripLineComments(after[..<end])
        }

        let refreshAppsCode = extractMethodBody("func refreshApps() {")
        let layoutIdx = refreshAppsCode.range(of: "layoutBar()")?.lowerBound
        let reattachIdx = refreshAppsCode.range(of: "reattachActiveLaunchBouncesIfNeeded()")?.lowerBound
        let hasReattachAfterLayout = (layoutIdx != nil && reattachIdx != nil && reattachIdx! > layoutIdx!)

        let clearMagCode = extractMethodBody("func clearMagnificationOnButton(")
        check("0.8 D: refreshApps() 타일 교체 뒤 재부착 호출 회귀 잠금(주석 제외) 및 확대 해제 호출",
              hasReattachAfterLayout
              && clearMagCode.contains("applyMagnificationReset("))

        // 0.8 리뷰 2 should 1: 네 호출부 각각 되돌리면 실패하는 회귀 검사
        let bounceCycleCode = extractMethodBody("func runColdLaunchBounceCycle(")
        let clearInCycleIdx = bounceCycleCode.range(of: "clearMagnificationOnButton(button)")?.lowerBound
        let keyframeInCycleIdx = bounceCycleCode.range(of: "addBounceKeyframe(")?.lowerBound
        check("0.8 회귀 잠금 1: 튐 주기(runColdLaunchBounceCycle)에서 키프레임 전 clearMagnificationOnButton 호출",
              clearInCycleIdx != nil && keyframeInCycleIdx != nil && clearInCycleIdx! < keyframeInCycleIdx!)

        let smartHideQueryCode = extractMethodBody("func querySmartHideOverlap(")
        let smartRectIdx = smartHideQueryCode.range(of: "let dockRect = smartHideDockRect(")?.lowerBound
        let smartOverlapIdx = smartHideQueryCode.range(of: "dockFrame: dockRect")?.lowerBound
        check("0.8 회귀 잠금 2: querySmartHideOverlap() 에서 smartHideDockRect 결과를 겹침 판정에 전달",
              smartRectIdx != nil && smartOverlapIdx != nil && smartRectIdx! < smartOverlapIdx!)

        let setLoginErrCode = extractMethodBody("func setStartAtLoginError(")
        let syncLoginCode = extractMethodBody("func syncStartAtLogin() {")
        let toggleLoginCode = extractMethodBody("@objc func toggleStartAtLogin() {")
        check("0.8 회귀 잠금 3: 로그인 자동 시작 실패 사유 저장·재로드 호출부 연결",
              setLoginErrCode.contains("savePersistedStartAtLoginError(")
              && syncLoginCode.contains("loadPersistedStartAtLoginError(")
              && syncLoginCode.contains("setStartAtLoginError(error.localizedDescription)")
              && toggleLoginCode.contains("setStartAtLoginError(error.localizedDescription)"))

        let startDlCode = extractMethodBody("func startDownloadMonitoring(")
        let recomputeDlCode = extractMethodBody("func recomputeDownloadProgress(")
        let consumeCancelIdx = recomputeDlCode.range(of: "let cancelled = downloadCancelTracker.consumeCancelledForTransition(to: next)")?.lowerBound
        let passCancelIdx = recomputeDlCode.range(of: "wasCancelled: cancelled")?.lowerBound
        check("0.8 회귀 잠금 4: 다운로드 취소 기록 및 shouldBounceOnDownloadTransition 취소 여부 전달",
              startDlCode.contains("downloadCancelTracker.recordItemFinished(wasCancelled: removed.progress.isCancelled)")
              && consumeCancelIdx != nil && passCancelIdx != nil && consumeCancelIdx! < passCancelIdx!)
    }
}

check("셸을 거치지 않음", try runCommand(["/bin/echo", "$HOME;", "a b"]) == Data("$HOME; a b\n".utf8))
check("큰 출력", try runCommand(["/usr/bin/seq", "200000"]).count > 1_000_000)
check("상대 경로 거부", message { _ = try runCommand(["echo"]) }?.contains("절대경로") == true)
check("없는 파일", message { _ = try runCommand(["/no/such"]) }?.contains("실행하지 못했습니다") == true)
check("실패 코드", message { _ = try runCommand(["/usr/bin/false"]) }?.contains("코드 1") == true)
let start = Date()
check("시간 제한", message { _ = try runCommand(["/bin/sleep", "20"], timeout: 0.3) }?.contains("끝나지 않았습니다") == true)
check("TERM 을 무시해도 끝냄", message { _ = try runCommand(["/bin/sh", "-c", "trap '' TERM; while :; do :; done"], timeout: 0.3) } != nil
    && Date().timeIntervalSince(start) < 5)

try? FileManager.default.removeItem(at: isolatedTestBackupRoot)

// MARK: - 0.9 위젯 4개 (설정 호환·자동 크기/페이지 분할·스마트 가리기·위젯별 판정)

do {
    let tmp09w = FileManager.default.temporaryDirectory.appending(path: "snikt-09w-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp09w, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp09w) }

    // 1. 기존 config 에 widgets 키가 없으면 모두 꺼짐으로 해석
    let legacyURL = tmp09w.appending(path: "legacy.json")
    try #"{"replaceSystemDock": false, "extraKeep": "ok"}"#.write(to: legacyURL, atomically: true, encoding: .utf8)
    let legacyCfg = try Config.load(from: legacyURL)
    check("0.9 위젯 설정: 기존 config 에 widgets 없으면 4개 모두 꺼짐",
          legacyCfg.enabledWidgets.isEmpty
          && legacyCfg.widgets == WidgetItem.defaultItems)

    // 2. 일부 목록·문자열 축약·순서 이동·토글·모르는 키 보존
    let partialURL = tmp09w.appending(path: "partial.json")
    try #"{"widgets": ["clock", "battery"], "customKey": 77}"#.write(to: partialURL, atomically: true, encoding: .utf8)
    let shorthandCfg = try Config.load(from: partialURL)
    let toggledCfg = try Config.update(at: partialURL, .widgets { togglingWidgetEnabled(.music, in: $0) })
    let movedCfg = try Config.update(at: partialURL, .widgets { movingWidget(.music, by: -2, in: $0) })
    let savedRaw = (try JSONSerialization.jsonObject(with: Data(contentsOf: partialURL)) as? [String: Any]) ?? [:]
    check("0.9 위젯 설정: 문자열 축약 해석·켜기/끄기·순서 이동·모르는 키 보존",
          shorthandCfg.enabledWidgets == [.clock, .battery]
          && shorthandCfg.widgets.map(\.type) == [.clock, .battery, .music, .calendar]
          && toggledCfg.enabledWidgets == [.clock, .battery, .music]
          && movedCfg.widgets.map(\.type) == [.music, .clock, .battery, .calendar]
          && movedCfg.enabledWidgets == [.music, .clock, .battery]
          && (savedRaw["customKey"] as? Int) == 77)

    // 3. 모르는 위젯 종류는 오류로 처리하고 원본 파일을 덮어쓰지 않음
    let badWidgetURL = tmp09w.appending(path: "bad-widget.json")
    let badContent = #"{"widgets": [{"type": "calculator", "enabled": true}]}"#
    try badContent.write(to: badWidgetURL, atomically: true, encoding: .utf8)
    let badErr = message { _ = try Config.load(from: badWidgetURL) }
    let untouched = try String(contentsOf: badWidgetURL, encoding: .utf8)
    check("0.9 위젯 설정: 미지원 위젯 종류 거부 및 파일 보존",
          badErr != nil && untouched == badContent)

    // 4. 위젯 배치: 빈 목록 / 넉넉한 자리(모두 넓은) / 중간 자리(넓은+작은 혼합) / 좁은 자리(세트 분할 + 점 표시기) / 자리 미달 숨김 / 세로 막대
    let allFour: [WidgetKind] = [.music, .battery, .calendar, .clock]
    let emptyPlan = planWidgetLayout(enabled: [], remainingLength: 1050)
    let widePlan = planWidgetLayout(enabled: allFour, remainingLength: 1050)
    // compact 합(가로 44pt 기준): 10 + 176 + 10 + 164 + 10 + 176 + 10 + 140 = 696
    // 첫 위젯(music)만 wide(268, +92)로 올리면 788, 둘째까지 올리면 856 → remaining=800 이면 [wide, compact, compact, compact]
    let mixedPlan = planWidgetLayout(enabled: allFour, remainingLength: 800)
    // remaining=420 이면 한 페이지 수용 불가 → pager(22+10=32) 확보 후 2쪽 분할
    let pagedPlan0 = planWidgetLayout(enabled: allFour, remainingLength: 420, currentPage: 0)
    let pagedPlan1 = planWidgetLayout(enabled: allFour, remainingLength: 420, currentPage: 1)
    let clampedPlan = planWidgetLayout(enabled: allFour, remainingLength: 420, currentPage: 99)
    // 최소 위젯 1개 + 점 자리(218pt) 미만이면 화면 밖으로 나가지 않도록 위젯을 숨김
    let tinyPlan = planWidgetLayout(enabled: allFour, remainingLength: 40)
    let verticalPlan = planWidgetLayout(enabled: [.battery, .clock], remainingLength: 260, isVertical: true)

    check("0.9 위젯 배치: 자동 크기(넓은·작은 혼합)·세트 분할·자리 부족 시 위젯 숨김",
          emptyPlan.pages.isEmpty && !emptyPlan.showsPager
          && widePlan.pageCount == 1 && !widePlan.showsPager
          && widePlan.visibleWidgets.allSatisfy { $0.size == .wide }
          && mixedPlan.pageCount == 1 && !mixedPlan.showsPager
          && mixedPlan.visibleWidgets.map(\.size) == [.wide, .compact, .compact, .compact]
          && pagedPlan0.pageCount == 2 && pagedPlan0.showsPager && pagedPlan0.pagerMainAxisLength == 22
          && pagedPlan0.visibleWidgets.map(\.kind) == [.music, .battery]
          && pagedPlan1.visibleWidgets.map(\.kind) == [.calendar, .clock]
          && clampedPlan.activePage == 1
          && tinyPlan.pages.isEmpty && !tinyPlan.showsPager
          && verticalPlan.pageCount == 1 && verticalPlan.visibleWidgets.count == 2)

    // 4-b. 리뷰 1 must 2 & should 1·3: 모든 페이지의 총 길이가 남은 자리를 절대 넘지 않으며, 32pt 가로/세로 최소 길이 보장
    var noOverflow = true
    for isVert in [false, true] {
        for iconSz in [CGFloat(24), 32, 39, 44, 64, 96] {
            for rem in [CGFloat(0), 37, 120, 217, 218, 280, 420, 700, 1200] {
                let p = planWidgetLayout(enabled: allFour, remainingLength: rem, hasLeadingPlates: true, iconSize: iconSz, isVertical: isVert, spacing: 10)
                for page in p.pages {
                    let pageCost = 10 + page.map(\.mainAxisLength).reduce(0, +)
                        + CGFloat(max(0, page.count - 1)) * 10
                        + (p.showsPager ? (10 + p.pagerMainAxisLength) : 0)
                    if pageCost > rem { noOverflow = false }
                }
            }
        }
    }
    let musicWideAt32 = widgetOuterLength(kind: .music, size: .wide, iconSize: 32, isVertical: false)
    let musicVertCompactAt39 = widgetOuterLength(kind: .music, size: .compact, iconSize: 39, isVertical: true)
    let musicVertWideAt32 = widgetOuterLength(kind: .music, size: .wide, iconSize: 32, isVertical: true)
    check("0.9 위젯 한계 불변식: 모든 페이지 비용 <= 남은 길이 및 32pt 가로·세로 최소 크기 보장",
          noOverflow
          && minimumSingleWidgetBudget(enabled: allFour, hasLeadingPlates: true, iconSize: 96, isVertical: false, spacing: 10) > 200
          && musicWideAt32 >= 268
          && musicVertCompactAt39 >= 78
          && musicVertWideAt32 >= 98)

    // 5. 점/스크롤 페이지 넘김(관성 무시, 트랙패드 제스처당 1쪽, 일반 휠 클릭당 1쪽)
    var pager = WidgetScrollPager()
    let momentumIgnored = pager.consume(deltaX: -40, deltaY: 0, hasPreciseDeltas: true, isBegan: false, isEnded: false, isMomentum: true, timestamp: 1.0)
    let halfSwipe = pager.consume(deltaX: -12, deltaY: 0, hasPreciseDeltas: true, isBegan: true, isEnded: false, isMomentum: false, timestamp: 1.1)
    let fullSwipe = pager.consume(deltaX: -15, deltaY: 0, hasPreciseDeltas: true, isBegan: false, isEnded: false, isMomentum: false, timestamp: 1.15)
    let lockedSameSwipe = pager.consume(deltaX: -40, deltaY: 0, hasPreciseDeltas: true, isBegan: false, isEnded: false, isMomentum: false, timestamp: 1.2)
    _ = pager.consume(deltaX: 0, deltaY: 0, hasPreciseDeltas: true, isBegan: false, isEnded: true, isMomentum: false, timestamp: 1.25)
    let mouseWheelBack = pager.consume(deltaX: 0, deltaY: 3, hasPreciseDeltas: false, isBegan: false, isEnded: false, isMomentum: false, timestamp: 2.0)
    check("0.9 위젯 페이지 넘김: 관성 무시·제스처당 1쪽 잠금·마우스 휠 및 경계 클램프",
          momentumIgnored == nil && halfSwipe == nil && fullSwipe == 1 && lockedSameSwipe == nil
          && mouseWheelBack == -1
          && stepWidgetPage(current: 0, pageCount: 3, delta: -1) == 0
          && stepWidgetPage(current: 0, pageCount: 3, delta: 1) == 1
          && stepWidgetPage(current: 2, pageCount: 3, delta: 1) == 2)

    // 6. 스마트 가리기 겹침 판정에 위젯 판 포함 확인
    let screenRect = CGRect(x: 0, y: 0, width: 1920, height: 1200)
    let headroom = barHeadroomInsets(iconSize: 44, position: .bottom, magnification: true, reduceMotion: false)
    // 앱 판만 있을 때(x: 400..800) vs 옆에 위젯 판이 붙어 확장됐을 때(x: 400..1240), 투명 여유 좌우 11·위 22 포함
    let appOnlyDock = smartHideDockRect(visibleBarFrame: CGRect(x: 389, y: 8, width: 422, height: 95), headroom: headroom)
    let withWidgetsDock = smartHideDockRect(visibleBarFrame: CGRect(x: 389, y: 8, width: 862, height: 95), headroom: headroom)
    let winOverWidgetArea = SmartHideWindowInfo(
        bounds: CGRect(x: 980, y: 30, width: 320, height: 500),
        layer: 0, ownerPID: 4321, isMinimized: false, isHiddenApp: false, isRegularApp: true, isOnScreen: true
    )
    check("0.9 위젯 스마트 가리기: 위젯 판 영역과만 겹치는 창도 가리기 판정에 반영",
          !smartHideHasOverlappingWindow(windows: [winOverWidgetArea], dockFrame: appOnlyDock, screen: screenRect, sniktPID: 999)
          && smartHideHasOverlappingWindow(windows: [winOverWidgetArea], dockFrame: withWidgetsDock, screen: screenRect, sniktPID: 999))

    // 7. 음악 위젯 판정 (꺼진 앱 실행 방지·권한 거부 시 재요청 금지·분산 알림/AppleScript 해석)
    check("0.9 음악 위젯: 꺼진 위젯·미실행 앱·권한 거부된 앱에는 AppleScript 실행 안 함",
          !shouldQueryMusicPlayerWithAppleScript(widgetEnabled: false, bundleID: musicAppBundleID, runningBundleIDs: [musicAppBundleID], deniedBundleIDs: [])
          && !shouldQueryMusicPlayerWithAppleScript(widgetEnabled: true, bundleID: musicAppBundleID, runningBundleIDs: [], deniedBundleIDs: [])
          && !shouldQueryMusicPlayerWithAppleScript(widgetEnabled: true, bundleID: spotifyAppBundleID, runningBundleIDs: [musicAppBundleID], deniedBundleIDs: [])
          && !shouldQueryMusicPlayerWithAppleScript(widgetEnabled: true, bundleID: musicAppBundleID, runningBundleIDs: [musicAppBundleID], deniedBundleIDs: [musicAppBundleID])
          && shouldQueryMusicPlayerWithAppleScript(widgetEnabled: true, bundleID: musicAppBundleID, runningBundleIDs: [musicAppBundleID], deniedBundleIDs: []))

    let musicNote = parseMusicDistributedNotification(
        bundleID: musicAppBundleID,
        userInfo: ["Player State": "Paused", "Name": "Song A", "Artist": "Artist A"],
        now: 10
    )!
    let spotifyNote = parseMusicDistributedNotification(
        bundleID: spotifyAppBundleID,
        userInfo: ["Player State": "Playing", "Name": "Song B", "Artist": "Artist B"],
        now: 5
    )!
    let osaDenied = parseMusicAppleScriptResult(output: nil, errorText: "execution error: Not authorized to send Apple events to Music. (-1743)", bundleID: musicAppBundleID)
    let osaOK = parseMusicAppleScriptResult(output: "playing\tTrack C\tArtist C\n", errorText: nil, bundleID: musicAppBundleID, now: 20)
    check("0.9 음악 위젯: 재생 중 우선 선택·미실행 앱 제외·자동화 권한 거부(-1743) 안내",
          osaDenied == .permissionDenied
          && osaOK == .snapshot(MusicTrackSnapshot(bundleID: musicAppBundleID, appName: "Music", title: "Track C", artist: "Artist C", state: .playing, updatedAt: 20))
          && resolveMusicWidgetDisplay(
              snapshots: [musicAppBundleID: musicNote, spotifyAppBundleID: spotifyNote],
              runningBundleIDs: [musicAppBundleID, spotifyAppBundleID],
              deniedBundleIDs: []
          ) == .track(bundleID: spotifyAppBundleID, appName: "Spotify", title: "Song B", artist: "Artist B", isPlaying: true)
          && resolveMusicWidgetDisplay(
              snapshots: [spotifyAppBundleID: spotifyNote],
              runningBundleIDs: [],
              deniedBundleIDs: []
          ) == .idle
          && resolveMusicWidgetDisplay(
              snapshots: [:],
              runningBundleIDs: [musicAppBundleID],
              deniedBundleIDs: [musicAppBundleID]
          ) == .permissionNeeded)

    // 8. 배터리 위젯 판정 (IOPowerSources · 남은 시간 미상 시 숫자 지어내지 않음 · 연결 기기 추출)
    let battDischargingKnown = parsePowerSourceDescriptions([
        ["Type": "InternalBattery", "Transport Type": "Internal", "Is Present": 1,
         "Current Capacity": 67, "Max Capacity": 100, "Power Source State": "Battery Power",
         "Is Charging": 0, "Is Charged": 0, "Time to Empty": 215],
        ["Type": "Accessory Source", "Transport Type": "Bluetooth", "Is Present": 1,
         "Name": "Trackpad", "Current Capacity": 41, "Max Capacity": 100],
        ["Type": "Accessory Source", "Transport Type": "Bluetooth", "Is Present": 0,
         "Name": "Disconnected Mouse", "Current Capacity": 50, "Max Capacity": 100],
    ])
    let battDischargingUnknown = parsePowerSourceDescriptions([
        ["Type": "InternalBattery", "Transport Type": "Internal", "Is Present": 1,
         "Current Capacity": 75, "Max Capacity": 100, "Power Source State": "Battery Power",
         "Is Charging": 0, "Is Charged": 0, "Time to Empty": -1],
    ])
    let battChargingUnknown = parsePowerSourceDescriptions([
        ["Type": "InternalBattery", "Transport Type": "Internal", "Is Present": 1,
         "Current Capacity": 45, "Max Capacity": 100, "Power Source State": "AC Power",
         "Is Charging": 1, "Is Charged": 0, "Time to Full Charge": 0],
    ])
    let desktopNoBatt = parsePowerSourceDescriptions([])
    check("0.9 배터리 위젯: 잔량·남은 시간(미상 시 숫자 생성 금지)·연결 기기 필터링",
          battDischargingKnown.percent == 67
          && battDischargingKnown.statusText == "3시간 35분 남음"
          && battDischargingKnown.accessories == [BatteryDeviceReading(name: "Trackpad", percent: 41)]
          && battDischargingUnknown.percent == 75
          && battDischargingUnknown.statusText == "배터리 사용 중"
          && battChargingUnknown.isCharging
          && battChargingUnknown.statusText == "충전 중"
          && !desktopNoBatt.hasInternalBattery && desktopNoBatt.percent == nil && desktopNoBatt.statusText == "전원 연결")

    // 9. 다음 일정 위젯 판정 (켰을 때 1회만 요청·거부 시 되묻지 않음·진행 중/임박 일정 선택)
    check("0.9 다음 일정 위젯: 켰을 때 미결정 상태에서만 1회 권한 요청(거부·꺼짐 시 되묻지 않음)",
          shouldRequestCalendarAccess(widgetEnabled: true, accessState: .notDetermined, alreadyRequestedInSession: false)
          && !shouldRequestCalendarAccess(widgetEnabled: true, accessState: .notDetermined, alreadyRequestedInSession: true)
          && !shouldRequestCalendarAccess(widgetEnabled: false, accessState: .notDetermined, alreadyRequestedInSession: false)
          && !shouldRequestCalendarAccess(widgetEnabled: true, accessState: .denied, alreadyRequestedInSession: false)
          && !shouldRequestCalendarAccess(widgetEnabled: true, accessState: .authorized, alreadyRequestedInSession: false))

    var calUTC = Calendar(identifier: .gregorian)
    calUTC.timeZone = TimeZone(identifier: "UTC")!
    let baseNow = Date(timeIntervalSince1970: 1_798_542_000) // 2026-12-29 11:00 UTC
    let pastEv = CalendarEventCandidate(title: "끝난 회의", startDate: baseNow.addingTimeInterval(-3600), endDate: baseNow.addingTimeInterval(-600), isAllDay: false)
    let allDayEv = CalendarEventCandidate(title: "휴가", startDate: baseNow.addingTimeInterval(-10000), endDate: baseNow.addingTimeInterval(40000), isAllDay: true)
    let soonEv = CalendarEventCandidate(title: "제품 점검", startDate: baseNow.addingTimeInterval(25 * 60), endDate: baseNow.addingTimeInterval(85 * 60), isAllDay: false)
    let calAuthorized = resolveCalendarWidgetDisplay(accessState: .authorized, candidates: [pastEv, allDayEv, soonEv], now: baseNow, calendar: calUTC)
    let calDenied = resolveCalendarWidgetDisplay(accessState: .denied, candidates: [soonEv], now: baseNow, calendar: calUTC)
    let calEmpty = resolveCalendarWidgetDisplay(accessState: .authorized, candidates: [pastEv], now: baseNow, calendar: calUTC)
    check("0.9 다음 일정 위젯: 끝난 일정 제외·시간 일정 우선·남은 분 표기·권한 거부 안내",
          calAuthorized == .event(dayNumber: "29", weekday: "화", title: "제품 점검", timeText: "11:25 · 25분 뒤")
          && calDenied == .permissionNeeded
          && calEmpty == .empty(dayNumber: "29", weekday: "화"))

    // 10. 시계 위젯 판정 (가로·세로 작은 크기 vs 넓은 크기)
    let compactClock = formatClockWidget(now: baseNow.addingTimeInterval(34), size: .compact, isVertical: false, calendar: calUTC)
    let wideClock = formatClockWidget(now: baseNow.addingTimeInterval(34), size: .wide, isVertical: false, calendar: calUTC)
    let vertCompactClock = formatClockWidget(now: baseNow.addingTimeInterval(34), size: .compact, isVertical: true, calendar: calUTC)
    let vertWideClock = formatClockWidget(now: baseNow.addingTimeInterval(34), size: .wide, isVertical: true, calendar: calUTC)
    check("0.9 시계 위젯: 가로(시:분 / 시:분:초)·세로(좁은 폭 맞춤 3줄 초·요일) 표기",
          compactClock == ClockWidgetDisplay(timeText: "11:00", dateText: "12월 29일 (화)")
          && wideClock == ClockWidgetDisplay(timeText: "11:00:34", dateText: "12월 29일 화요일")
          && vertCompactClock == ClockWidgetDisplay(timeText: "11:00", dateText: "12/29")
          && vertWideClock == ClockWidgetDisplay(timeText: "11:00", dateText: "12/29 화", secondsText: ":34"))

    // 11. 리뷰 1 must 1 & must 3 & should 2 & nit 1·4: 함수 본문 단위 호출부 회귀 잠금 (주석 제외)
    let mainSwiftURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "main.swift")
    let mainSrc = (try? String(contentsOf: mainSwiftURL, encoding: .utf8)) ?? ""

    func stripComments09(_ source: Substring) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            if let commentRange = line.range(of: "//") {
                return String(line[..<commentRange.lowerBound])
            }
            return String(line)
        }.joined(separator: "\n")
    }

    func extractBody09(_ signaturePrefix: String) -> String {
        guard let start = mainSrc.range(of: signaturePrefix)?.lowerBound else { return "" }
        let after = mainSrc[start...]
        let tail = after.dropFirst(signaturePrefix.count)
        let markers = [
            "\n    func ", "\n    @objc func ", "\n    private func ", "\n    @objc private func ",
            "\n    private var ", "\n    var ", "\n}"
        ]
        let end = markers.compactMap { tail.range(of: $0)?.lowerBound }.min() ?? after.endIndex
        return stripComments09(after[..<end])
    }

    let syncWidgetsBody = extractBody09("func syncWidgetControllers() {")
    check("0.9 회귀 잠금 1: syncWidgetControllers() 안의 4종 start·stop 호출",
          syncWidgetsBody.contains("startMusicWidgetControllerIfNeeded()")
          && syncWidgetsBody.contains("stopMusicWidgetController()")
          && syncWidgetsBody.contains("startBatteryWidgetControllerIfNeeded()")
          && syncWidgetsBody.contains("stopBatteryWidgetController()")
          && syncWidgetsBody.contains("startCalendarWidgetControllerIfNeeded()")
          && syncWidgetsBody.contains("stopCalendarWidgetController()")
          && syncWidgetsBody.contains("startClockWidgetControllerIfNeeded()")
          && syncWidgetsBody.contains("stopClockWidgetController()"))

    let stopMusicBody = extractBody09("func stopMusicWidgetController() {")
    let termMusicBody = extractBody09("func handleMusicPlayerAppTerminated(")
    check("0.9 회귀 잠금 2: 음악 위젯 끄기·앱 종료 시 자동화 권한 거부 캐시 초기화",
          stopMusicBody.contains("deniedMusicAutomationBundleIDs.removeAll()")
          && termMusicBody.contains("deniedMusicAutomationBundleIDs.remove(bundleID)"))

    let layoutBarBody = extractBody09("func performLayoutBar(")
    let reserveIdx = layoutBarBody.range(of: "let initialWidgetReserve = minimumSingleWidgetBudget(")?.lowerBound
    let addInitialReserveIdx = layoutBarBody.range(of: "+ initialWidgetReserve")?.lowerBound
    let addLoopReserveIdx = layoutBarBody.range(of: "+ loopReserve")?.lowerBound
    let updateWidgetsIdx = layoutBarBody.range(of: "updateWidgetsForLayout(")?.lowerBound
    let fittingIdx = layoutBarBody.range(of: "let size = bar.fittingSize")?.lowerBound
    check("0.9 회귀 잠금 3: performLayoutBar() 에서 최소 위젯 자리 예약 합산 후 updateWidgetsForLayout 호출",
          reserveIdx != nil && addInitialReserveIdx != nil && addLoopReserveIdx != nil
          && updateWidgetsIdx != nil && fittingIdx != nil
          && layoutBarBody.contains("let loopReserve = minimumSingleWidgetBudget(")
          && reserveIdx! < addInitialReserveIdx!
          && addInitialReserveIdx! < addLoopReserveIdx!
          && addLoopReserveIdx! < updateWidgetsIdx!
          && updateWidgetsIdx! < fittingIdx!)

    let applyLoadBody = extractBody09("func applyConfigLoad(")
    let posIfIdx = applyLoadBody.range(of: "if posChanged {")?.lowerBound
    let syncInTransIdx = applyLoadBody.range(of: "self.syncWidgetControllers()")?.lowerBound
    let syncInElseIdx = applyLoadBody.range(of: "\n                syncWidgetControllers()")?.lowerBound
    let prePosSyncIdx = posIfIdx.flatMap { applyLoadBody[..<$0].range(of: "syncWidgetControllers()")?.lowerBound }
    check("0.9 회귀 잠금 4: applyConfigLoad() 의 위치 전환 안·밖 모두 syncWidgetControllers 호출(전환 전 조기 호출 없음)",
          posIfIdx != nil && syncInTransIdx != nil && syncInElseIdx != nil
          && prePosSyncIdx == nil && posIfIdx! < syncInTransIdx! && syncInTransIdx! < syncInElseIdx!)

    let updateWidgetsBody = extractBody09("func updateWidgetsForLayout(")
    let makePlateBody = extractBody09("func makeWidgetPlate(")
    let pagerInitBody = extractBody09("init(pageCount: Int, activePage: Int")
    check("0.9 회귀 잠금 5: 페이지 점 대비 바탕(scrimColor) 및 점 클릭·스크롤 연결",
          updateWidgetsBody.contains("self?.selectWidgetPage(target, pageCount: targetPlan.pageCount)")
          && updateWidgetsBody.contains("self?.handleWidgetScrollEvent(event, pageCount: targetPlan.pageCount)")
          && makePlateBody.contains("self?.handleWidgetScrollEvent(event, pageCount: pageCount)")
          && pagerInitBody.contains("scrimBox.fillColor = BarContrastStyle.scrimColor"))

    let queryMusicBody = extractBody09("func queryMusicPlayerViaAppleScriptIfRunning(")
    let controlMusicBody = extractBody09("func sendMusicControlAction(")
    let startCalBody = extractBody09("func startCalendarWidgetControllerIfNeeded() {")
    check("0.9 회귀 잠금 6: 음악 실행·권한 가드(타임아웃 15초) 및 캘린더 1회 권한 요청 가드",
          queryMusicBody.contains("guard shouldQueryMusicPlayerWithAppleScript(\n")
          && !queryMusicBody.contains("true ||")
          && queryMusicBody.contains("timeout: 15.0)")
          && controlMusicBody.contains("shouldQueryMusicPlayerWithAppleScript(\n")
          && !controlMusicBody.contains("true ||")
          && startCalBody.contains("if shouldRequestCalendarAccess(\n")
          && !startCalBody.contains("true ||"))

    let usageTableBody = extractBody09("func usageTable(")
    check("0.9 회귀 잠금 7: 팝오버 usageTable 한도 초기화 헤더 및 cycleEnd 행 연결",
          usageTableBody.contains(#"if showBilling { headers.append("한도 초기화") }"#)
          && usageTableBody.contains("if showBilling { row.append(label(billingResetText(provider))) }"))

    let posActionBody = extractBody09("@objc private func positionChanged(")
    let hideActionBody = extractBody09("@objc private func hideModeChanged(")
    let magActionBody = extractBody09("@objc private func magnificationToggled(")
    let resActionBody = extractBody09("@objc private func resourceStyleChanged(")
    let wCheckBody = extractBody09("@objc private func widgetCheckToggled(")
    let wUpBody = extractBody09("@objc private func widgetMoveUpClicked(")
    let wDownBody = extractBody09("@objc private func widgetMoveDownClicked(")
    let sSortBody = extractBody09("@objc private func stackSortPopupChanged(")
    let sViewBody = extractBody09("@objc private func stackViewPopupChanged(")
    let sRemBody = extractBody09("@objc private func stackRemoveClicked(")
    let pCheckBody = extractBody09("@objc private func providerCheckToggled(")
    let loginClickBody = extractBody09("@objc private func startAtLoginClicked()")
    let replaceClickBody = extractBody09("@objc private func replaceDockClicked()")
    let setupSettingsBody = extractBody09("private func setupUI() {")
    check("0.9 회귀 잠금 8: 설정 창 모든 컨트롤 액션이 메뉴와 동일 적용 함수로 연결",
          posActionBody.contains("delegate?.applyPositionFromSettings(")
          && hideActionBody.contains("delegate?.applyHideModeFromSettings(")
          && magActionBody.contains("delegate?.toggleMagnification()")
          && resActionBody.contains("delegate?.applyResourceStyleFromSettings(")
          && wCheckBody.contains("delegate?.commitWidgets")
          && wUpBody.contains("delegate?.commitWidgets")
          && wDownBody.contains("delegate?.commitWidgets")
          && sSortBody.contains("delegate?.editStacks")
          && sViewBody.contains("delegate?.editStacks")
          && sRemBody.contains("delegate?.editStacks")
          && pCheckBody.contains("delegate?.setProviderHidden(")
          && loginClickBody.contains("delegate?.toggleStartAtLogin()")
          && replaceClickBody.contains("delegate?.toggleReplaceSystemDock()")
          && setupSettingsBody.contains("d.commitAppearance("))

    // 12. 설정 창 스냅샷: 우클릭 메뉴와 표시·안전 조건 일치 및 깨진 설정 파일 덮어쓰기 차단
    var sampleCfg = Config()
    sampleCfg.appearance = Appearance(iconSize: 56, opacity: 0.65, position: .left, hideMode: .smart, magnification: true)
    sampleCfg.replaceSystemDock = true
    sampleCfg.hiddenProviders = ["codex", "legacy-hidden"]
    sampleCfg.stacks = [FolderStack(path: "~/Downloads", sortBy: .dateAdded, viewMode: .list)]
    sampleCfg.claudeDirectUsageEnabled = true
    sampleCfg.widgets = [WidgetItem(type: .clock, enabled: true), WidgetItem(type: .battery, enabled: false)]
    let discovered = [
        Provider(provider: "claude", label: "Claude", available: true, session: nil, weekly: nil, tokens: nil),
        Provider(provider: "codex", label: "Codex", available: true, session: nil, weekly: nil, tokens: nil),
        Provider(provider: "cursor", label: "Grok", available: true, session: nil, weekly: nil, tokens: nil),
    ]
    let menuLogin = startAtLoginMenuDisplay(canManage: true, status: .enabled, lastError: nil, configError: nil)
    let snapNormal = buildSettingsWindowSnapshot(
        config: sampleCfg,
        configError: nil,
        resourceStyle: .hybrid,
        resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: true,
        startAtLoginStatus: .enabled,
        startAtLoginLastError: nil,
        discoveredProviders: discovered
    )
    check("0.9 설정 창: 우클릭 메뉴와 표시값·에이전트 합집합·위젯 순서 1:1 일치",
          snapNormal.isConfigEditable
          && snapNormal.iconSize == 56
          && snapNormal.transparencyPercent == 35
          && snapNormal.position == .left
          && snapNormal.hideMode == .smart
          && snapNormal.magnification == true
          && snapNormal.resourceStyle == .hybrid
          && snapNormal.isResourceStyleEditable
          && snapNormal.startAtLoginTitle == menuLogin.title
          && snapNormal.startAtLoginChecked == menuLogin.checked
          && snapNormal.startAtLoginEnabled == menuLogin.enabled
          && snapNormal.replaceSystemDockChecked == true
          && snapNormal.replaceSystemDockEnabled == true
          && snapNormal.widgets.map(\.type) == [.clock, .battery, .music, .calendar]
          && snapNormal.widgets.map(\.enabled) == [true, false, false, false]
          && snapNormal.stacks == sampleCfg.stacks
          && snapNormal.providerRows == [
              SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: true),
              SettingsProviderRow(id: "codex", label: "Codex", isVisible: false),
              SettingsProviderRow(id: "cursor", label: "Grok", isVisible: true),
              SettingsProviderRow(id: "legacy-hidden", label: "legacy-hidden", isVisible: false),
          ])

    let snapBroken = buildSettingsWindowSnapshot(
        config: sampleCfg,
        configError: "JSON 문법 오류",
        resourceStyle: .number,
        resourceStyleOverriddenByEnv: true,
        canManageStartAtLogin: false,
        startAtLoginStatus: .enabled,
        startAtLoginLastError: nil,
        discoveredProviders: []
    )
    check("0.9 설정 창: 깨진 설정 파일 시 편집 잠금 및 비설치본 자동 시작 안전 조건 보존",
          !snapBroken.isConfigEditable
          && !snapBroken.isResourceStyleEditable
          && !snapBroken.replaceSystemDockEnabled
          && !snapBroken.startAtLoginEnabled
          && !snapBroken.startAtLoginChecked
          && snapBroken.startAtLoginTitle.contains("/Applications"))

    // 13. 리소스 표시 방식(defaults resourceStyle) 격리 저장·조회 (실제 defaults 미변경)
    let resSuiteName = "io.github.lokihost.snikt.test.resourceStyle.\(UUID().uuidString)"
    let resDefaults = UserDefaults(suiteName: resSuiteName)!
    defer { resDefaults.removePersistentDomain(forName: resSuiteName) }
    let defaultRes = readPersistedResourceStyle(defaults: resDefaults, env: [:])
    savePersistedResourceStyle(.gauge, defaults: resDefaults)
    let savedGauge = readPersistedResourceStyle(defaults: resDefaults, env: [:])
    let envOverridden = readPersistedResourceStyle(defaults: resDefaults, env: ["SNIKT_RESOURCE_STYLE": "hybrid"])
    check("0.9 설정 창: resourceStyle 격리 defaults 저장·재조회 및 환경변수 우선순위",
          defaultRes == .number && savedGauge == .gauge && envOverridden == .hybrid)

    // 14. VERSION 0.11.1 및 README 갱신 확인
    let dockDirURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let versionText = (try? String(contentsOf: dockDirURL.appending(path: "VERSION"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    let readmeText = (try? String(contentsOf: dockDirURL.deletingLastPathComponent().appending(path: "README.ko.md"), encoding: .utf8)) ?? ""
    let readmeEnText = (try? String(contentsOf: dockDirURL.deletingLastPathComponent().appending(path: "README.md"), encoding: .utf8)) ?? ""
    check("0.11.1 버전·문서: VERSION=0.11.1 및 README.ko Snikt 이름·경로·막대 자동 숨김·손쉬운 사용 권한 안내 반영",
          versionText == "0.11.1"
          && readmeText.contains("# Snikt")
          && readmeText.contains("Snikt.app")
          && !readmeText.contains("별도 설정 창은 없습니다")
          && !readmeText.contains("회사 로고 파일은 저장소에 없습니다")
          && !readmeText.contains("권한 창을 강제로 띄우지 않습니다")
          && readmeText.contains("설정…")
          && readmeText.contains("막대 자동 숨김")
          && readmeText.contains("권한 허용…")
          && readmeText.contains("accessibilityPrompted")
          && readmeText.contains("\"widgets\"")
          && readmeText.contains("\"widgetsPerSet\"")
          && readmeText.contains("totalPercentUsed"))
    check("0.11.1 문서: 영어 README 의 버전·언어 링크·자동 숨김·손쉬운 사용·설정 키 안내 반영",
          readmeEnText.contains("version \(versionText ?? "없음")")
          && readmeEnText.contains("(README.ko.md)")
          && readmeText.contains("(README.md)")
          && readmeEnText.contains("Snikt.app")
          && readmeEnText.contains("### Auto-hide")
          && readmeEnText.contains("**Accessibility**")
          && readmeEnText.contains("설정…")
          && readmeEnText.contains("권한 허용…")
          && readmeEnText.contains("accessibilityPrompted")
          && readmeEnText.contains("\"widgets\"")
          && readmeEnText.contains("\"widgetsPerSet\"")
          && readmeEnText.contains("totalPercentUsed"))

    // 15. 0.9.1 세트당 위젯 설정: 기본값 2 · 저장 시 모르는 키 보존 · 잘못된 값 거부
    let wpsDir = FileManager.default.temporaryDirectory.appending(path: "snikt-wps-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: wpsDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: wpsDir) }
    let wpsURL = wpsDir.appending(path: "config.json")
    try #"{"blocks": [{"type": "apps", "apps": ["com.apple.finder"]}], "customKeepKey": {"nested": [1, 2, 3]}}"#
        .write(to: wpsURL, atomically: true, encoding: .utf8)
    let defaultLoaded = try Config.load(from: wpsURL)
    let updatedToThree = try Config.update(at: wpsURL, fallback: defaultLoaded, .widgetsPerSet(.three))
    let rawSavedObj = (try JSONSerialization.jsonObject(with: Data(contentsOf: wpsURL)) as? [String: Any]) ?? [:]
    let reloadedThree = try Config.load(from: wpsURL)
    let badWpsURL = wpsDir.appending(path: "bad-wps.json")
    let badWpsContent = #"{"widgetsPerSet": "4"}"#
    try badWpsContent.write(to: badWpsURL, atomically: true, encoding: .utf8)
    let badWpsErr = message { _ = try Config.load(from: badWpsURL) }
    let badWpsUntouched = try String(contentsOf: badWpsURL, encoding: .utf8)
    check("0.9.1 세트당 위젯 설정: 미지정 기본값 2·저장 시 모르는 키 보존·잘못된 값 거부",
          defaultLoaded.widgetsPerSet == .two
          && updatedToThree.widgetsPerSet == .three
          && reloadedThree.widgetsPerSet == .three
          && (rawSavedObj["widgetsPerSet"] as? String) == "3"
          && ((rawSavedObj["customKeepKey"] as? [String: Any])?["nested"] as? [Int]) == [1, 2, 3]
          && badWpsErr != nil && badWpsUntouched == badWpsContent)

    // 16. 0.9.1 세트당 위젯 배치: 1920pt·32pt·4위젯에서 기본값 2는 2쪽+점, 자동은 1쪽, 1/3 상한 및 공간 부족 축소 유지
    let plan1920Default2 = planWidgetLayout(
        enabled: allFour,
        remainingLength: 1200,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .two
    )
    let plan1920Auto = planWidgetLayout(
        enabled: allFour,
        remainingLength: 1200,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .auto
    )
    let plan1920One = planWidgetLayout(
        enabled: allFour,
        remainingLength: 1200,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .one
    )
    let plan1920Three = planWidgetLayout(
        enabled: allFour,
        remainingLength: 1200,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .three
    )
    let planTwoWidgetsLimit2 = planWidgetLayout(
        enabled: [.music, .clock],
        remainingLength: 1200,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .two
    )
    let planTightLimit3 = planWidgetLayout(
        enabled: allFour,
        remainingLength: 300,
        hasLeadingPlates: true,
        iconSize: 32,
        isVertical: false,
        spacing: 10,
        currentPage: 0,
        widgetsPerSet: .three
    )
    var wpsInvariantOK = true
    for wps in WidgetsPerSet.allCases {
        for isVert in [false, true] {
            for iconSz in [CGFloat(24), 32, 44, 64, 96] {
                for rem in [CGFloat(0), 40, 220, 420, 800, 1200] {
                    let p = planWidgetLayout(
                        enabled: allFour,
                        remainingLength: rem,
                        hasLeadingPlates: true,
                        iconSize: iconSz,
                        isVertical: isVert,
                        spacing: 10,
                        currentPage: 0,
                        widgetsPerSet: wps
                    )
                    for page in p.pages {
                        if let limit = wps.limit, page.count > limit { wpsInvariantOK = false }
                        let pageCost = 10 + page.map(\.mainAxisLength).reduce(0, +)
                            + CGFloat(max(0, page.count - 1)) * 10
                            + (p.showsPager ? (10 + p.pagerMainAxisLength) : 0)
                        if pageCost > rem { wpsInvariantOK = false }
                    }
                }
            }
        }
    }
    check("0.9.1 세트당 위젯 배치: 4위젯·1920pt·32pt 기본 2쪽+점, 자동 1쪽, 1/3 상한·공간 부족 축소 불변식",
          plan1920Default2.pageCount == 2 && plan1920Default2.showsPager
          && plan1920Default2.pages[0].map(\.kind) == [.music, .battery]
          && plan1920Default2.pages[1].map(\.kind) == [.calendar, .clock]
          && plan1920Auto.pageCount == 1 && !plan1920Auto.showsPager
          && plan1920One.pageCount == 4 && plan1920One.showsPager
          && plan1920Three.pageCount == 2 && plan1920Three.pages[0].count == 3 && plan1920Three.pages[1].count == 1
          && planTwoWidgetsLimit2.pageCount == 1 && !planTwoWidgetsLimit2.showsPager
          && planTightLimit3.pageCount == 4
          && wpsInvariantOK)

    // 17. 0.9.1 알약 점 표시기 기하 불변식: 아이콘 24~96pt · 1~4쪽 · 가로/세로 전체에서 점이 알약·자신 버튼 안에 수용
    var pagerGeometryOK = true
    var minDotMargin: CGFloat = .greatestFiniteMagnitude
    for isVert in [false, true] {
        for iconInt in 24...96 {
            let iconSz = CGFloat(iconInt)
            let cross = isVert ? (iconSz + 20) : uniformHorizontalPlateHeight(forIconSize: iconSz, style: .number)
            for pages in 1...4 {
                for active in 0..<pages {
                    let m = widgetPagerMetrics(pageCount: pages, activePage: active, isVertical: isVert, crossThickness: cross)
                    if !m.allDotsInsidePill || !m.pillInsideOuter || !m.hitInsideOuter
                        || !m.allButtonsInsideHit || !m.allButtonsInsideOuter || !m.allDotsInsideMatchingButtons {
                        pagerGeometryOK = false
                    }
                    let pillCross = isVert ? m.pillRect.width : m.pillRect.height
                    let outerCross = isVert ? m.outerSize.width : m.outerSize.height
                    let pillThick = isVert ? m.pillRect.height : m.pillRect.width
                    if pillCross > cross || outerCross > cross || pillThick != 12 {
                        pagerGeometryOK = false
                    }
                    for (idx, dot) in m.dotRects.enumerated() {
                        if m.buttonIndex(at: CGPoint(x: dot.midX, y: dot.midY)) != idx {
                            pagerGeometryOK = false
                        }
                        let margin = min(
                            dot.minX - m.pillRect.minX,
                            m.pillRect.maxX - dot.maxX,
                            dot.minY - m.pillRect.minY,
                            m.pillRect.maxY - dot.maxY
                        )
                        minDotMargin = min(minDotMargin, margin)
                    }
                }
            }
        }
    }
    let sampleHoriz32p2 = widgetPagerMetrics(
        pageCount: 2,
        activePage: 0,
        isVertical: false,
        crossThickness: uniformHorizontalPlateHeight(forIconSize: 32, style: .number)
    )
    let sampleVert24p4 = widgetPagerMetrics(
        pageCount: 4,
        activePage: 0,
        isVertical: true,
        crossThickness: 24 + 20
    )
    check("0.9.1 점 알약 기하: 아이콘 24~96pt·1~4쪽·가로/세로 모든 점 알약·매칭 버튼 내부(최소 여백 >= 3pt) 및 얇은 알약 비율",
          pagerGeometryOK
          && minDotMargin >= 3.0
          && sampleHoriz32p2.pillRect.width == 12
          && sampleHoriz32p2.pillRect.height >= 24 && sampleHoriz32p2.pillRect.height <= 36
          && sampleVert24p4.pillRect.height == 12
          && sampleVert24p4.pillRect.width <= 44
          && sampleVert24p4.allDotsInsidePill
          && sampleVert24p4.allDotsInsideMatchingButtons)

    // 18. 0.9.1 호출부 회귀 잠금: widgetsPerSet 전달 · 메뉴/설정 창 공용 저장 · 알약 기하/클릭 바탕/z-order 연결
    let updateWidgetsPlanCallCount = updateWidgetsBody.components(separatedBy: "widgetsPerSet: config.widgetsPerSet").count - 1
    let makeWpsMenuBody = extractBody09("private func makeWidgetsPerSetMenuItem()")
    let menuWpsActionBody = extractBody09("@objc func setWidgetsPerSetFromMenu(")
    let commitWpsBody = extractBody09("func commitWidgetsPerSet(")
    let settingsWpsActionBody = extractBody09("@objc private func widgetsPerSetChanged(")
    let refreshControlsBody = extractBody09("func refreshControls() {")
    let menuNeedsUpdateBody = extractBody09("func menuNeedsUpdate(")
    let passThroughBody = extractBody09("final class PassThroughBox: NSBox {")
    let dotLoopIdx = pagerInitBody.range(of: "PassThroughBox()")?.lowerBound
    let btnLoopIdx = pagerInitBody.range(of: "FirstMouseButton(")?.lowerBound
    check("0.9.1 회귀 잠금 9: widgetsPerSet 배치·설정 창·메뉴 연결 및 알약·점·버튼·투명 클릭 바탕 연결",
          updateWidgetsPlanCallCount >= 2
          && pagerInitBody.contains("widgetPagerMetrics(")
          && !pagerInitBody.contains("NSGlassEffectView")
          && pagerInitBody.contains("hitBackingBox.fillColor = NSColor.black.withAlphaComponent(0.01)")
          && pagerInitBody.contains("addSubview(hitBackingBox)")
          && pagerInitBody.contains("metrics.hitRect.minX")
          && pagerInitBody.contains("metrics.hitRect.width")
          && pagerInitBody.contains("metrics.hitRect.height")
          && pagerInitBody.contains("metrics.pillRect.width")
          && pagerInitBody.contains("metrics.pillRect.height")
          && pagerInitBody.contains("dotRect.minX")
          && pagerInitBody.contains("outerH - dotRect.maxY")
          && pagerInitBody.contains("btnRect.minX")
          && pagerInitBody.contains("outerH - btnRect.maxY")
          && pagerInitBody.contains("btnRect.width")
          && passThroughBody.contains("override func hitTest(_ point: NSPoint) -> NSView? { nil }")
          && dotLoopIdx != nil && btnLoopIdx != nil && dotLoopIdx! < btnLoopIdx!
          && setupSettingsBody.contains("widgetsPerSetSegment.action = #selector(widgetsPerSetChanged(_:))")
          && setupSettingsBody.contains(#"makeLabeledRow("세트당 위젯", control: widgetsPerSetSegment)"#)
          && refreshControlsBody.contains("WidgetsPerSet.allCases.firstIndex(of: snap.widgetsPerSet)")
          && refreshControlsBody.contains("widgetsPerSetSegment.selectedSegment = wpsIdx")
          && menuNeedsUpdateBody.contains("makeWidgetsPerSetMenuItem()")
          && makeWpsMenuBody.contains("#selector(setWidgetsPerSetFromMenu(_:))")
          && menuWpsActionBody.contains("commitWidgetsPerSet(")
          && settingsWpsActionBody.contains("delegate?.commitWidgetsPerSet(")
          && commitWpsBody.contains(".widgetsPerSet(next)")
          && commitWpsBody.contains("invalidateWidgetsAndRelayout()")
          && snapNormal.widgetsPerSet == .two)

    // 19. 0.9.2 막대 자동 숨김 이름·설명 단일 원천 및 손쉬운 사용 설정 창 스냅샷 검증
    let appHideSpec = appContextMenuSpec(
        appID: "com.apple.Safari",
        isPinned: true,
        inFolder: false,
        isRunning: true,
        isHidden: false,
        hasURL: true,
        configEditable: true
    )
    var cfgNever = sampleCfg
    cfgNever.appearance.hideMode = .never
    var cfgSmart = sampleCfg
    cfgSmart.appearance.hideMode = .smart
    var cfgAlways = sampleCfg
    cfgAlways.appearance.hideMode = .always
    let snapHideNever = buildSettingsWindowSnapshot(
        config: cfgNever, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: [], accessibilityTrusted: false
    )
    let snapHideSmart = buildSettingsWindowSnapshot(
        config: cfgSmart, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: [], accessibilityTrusted: false
    )
    let snapHideAlwaysTrusted = buildSettingsWindowSnapshot(
        config: cfgAlways, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: [], accessibilityTrusted: true
    )
    check("0.9.2 막대 자동 숨김 이름·모드별 설명·앱 가리기 보존·손쉬운 사용 허용/미허용 스냅샷",
          DockHideMode.settingTitle == "막대 자동 숨김"
          && DockHideMode.never.label == "항상 보임"
          && DockHideMode.smart.label == "스마트"
          && DockHideMode.always.label == "항상 가림"
          && DockHideMode.never.modeDescription == "막대를 숨기지 않습니다."
          && DockHideMode.smart.modeDescription == "앱 창이 막대 자리와 겹칠 때만 숨깁니다."
          && DockHideMode.always.modeDescription == "마우스가 벗어나면 숨기고, 화면 끝에 대면 나타납니다."
          && DockHideMode.never.rawValue == "never"
          && DockHideMode.smart.rawValue == "smart"
          && DockHideMode.always.rawValue == "always"
          && appHideSpec.actions.contains(where: { $0.title == "가리기" && $0.action == .hide })
          && snapHideNever.hideModeTitle == DockHideMode.settingTitle
          && snapHideNever.hideModeDescription == DockHideMode.never.modeDescription
          && snapHideSmart.hideModeDescription == DockHideMode.smart.modeDescription
          && snapHideAlwaysTrusted.hideModeDescription == DockHideMode.always.modeDescription
          && !snapHideNever.isAccessibilityTrusted
          && snapHideNever.accessibilityStatusText == "허용 안 됨"
          && snapHideNever.accessibilityAllowButtonTitle == "권한 허용…"
          && snapHideNever.isAccessibilityAllowButtonEnabled
          && snapHideNever.accessibilityDetailText == "배지, 최소화한 창, 창 목록이 보이지 않습니다."
          && snapHideAlwaysTrusted.isAccessibilityTrusted
          && snapHideAlwaysTrusted.accessibilityStatusText == "허용됨"
          && !snapHideAlwaysTrusted.isAccessibilityAllowButtonEnabled
          && snapHideAlwaysTrusted.accessibilityDetailText == nil)

    // 20. 0.9.2 항상 가림 되숨김: 포인터 이벤트 없이 주기 확인으로 되숨김 · 숨은 동안/항상 보임 타이머 없음 · 유지 조건 보존
    check("0.9.2 숨김 점검 타이머 조건: 항상 보임·숨은 항상 가림은 꺼짐, 나와 있는 항상 가림·스마트는 켜짐",
          !shouldRunAutoHidePollTimer(hideMode: .never, isCurrentlyHidden: false)
          && !shouldRunAutoHidePollTimer(hideMode: .never, isCurrentlyHidden: true)
          && shouldRunAutoHidePollTimer(hideMode: .always, isCurrentlyHidden: false)
          && !shouldRunAutoHidePollTimer(hideMode: .always, isCurrentlyHidden: true)
          && shouldRunAutoHidePollTimer(hideMode: .smart, isCurrentlyHidden: false)
          && shouldRunAutoHidePollTimer(hideMode: .smart, isCurrentlyHidden: true))

    MainActor.assumeIsolated {
        let testScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let testBar = CGRect(x: 660, y: 8, width: 600, height: 72)
        let coord = AutoHideTimerCoordinator(pollInterval: 0.025, leaveDelay: 0.025, showDelay: 0.02)
        defer { coord.invalidateAll() }

        var mode: DockHideMode = .always
        var hidden = false
        var pointer = CGPoint(x: 960, y: 30)
        var holdPopup = false
        var dragging = false

        @MainActor func makeCtx() -> AutoHideContext {
            AutoHideContext(
                hideMode: mode,
                hasOverlappingWindow: false,
                isCurrentlyHidden: hidden,
                pointer: pointer,
                screen: testScreen,
                position: .bottom,
                visibleBarFrame: testBar,
                popupFrames: [],
                hasOpenPopup: holdPopup,
                isDragging: dragging
            )
        }

        @MainActor func setHiddenState(_ next: Bool) {
            guard hidden != next else { return }
            hidden = next
            coord.syncPollTimer(hideMode: mode, isCurrentlyHidden: hidden) {
                guard mode == .always, !hidden else { return }
                coord.evaluate(contextProvider: { makeCtx() }, setHidden: { setHiddenState($0) })
            }
        }

        @MainActor func pumpRunLoop(seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.008))
            }
        }

        // 1) 항상 보임에서는 타이머가 돌지 않음
        mode = .never
        coord.syncPollTimer(hideMode: mode, isCurrentlyHidden: false) {}
        let noTimerInNever = !coord.hasActivePollTimer

        // 2) 항상 가림 + 막대가 나와 있는 동안 타이머 가동
        mode = .always
        hidden = false
        pointer = CGPoint(x: 960, y: 30)
        coord.syncPollTimer(hideMode: mode, isCurrentlyHidden: hidden) {
            guard mode == .always, !hidden else { return }
            coord.evaluate(contextProvider: { makeCtx() }, setHidden: { setHiddenState($0) })
        }
        let timerRunsWhileAlwaysShown = coord.hasActivePollTimer

        // 3) 포인터가 바깥으로 벗어났지만 메뉴/서랍/폴더/끌기 유지 중이면 포인터 이벤트 없이 주기 점검이 돌아도 안 숨음
        pointer = CGPoint(x: 960, y: 600)
        holdPopup = true
        pumpRunLoop(seconds: 0.09)
        let keptOpenDuringPopup = !hidden && coord.hasActivePollTimer

        holdPopup = false
        dragging = true
        pumpRunLoop(seconds: 0.09)
        let keptOpenDuringDrag = !hidden && coord.hasActivePollTimer

        // 4) 유지 조건 해제 후 포인터 이벤트를 한 번도 보내지 않아도 주기 타이머만으로 기존 숨김 경로를 타서 숨고, 숨은 뒤 타이머가 꺼짐
        dragging = false
        let waitDeadline = Date().addingTimeInterval(0.35)
        while !hidden && Date() < waitDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.008))
        }
        let hidWithoutPointerEvent = hidden
        let noTimerWhileAlwaysHidden = !coord.hasActivePollTimer

        // 5) 화면 끝 2pt 진입으로 다시 나타나면 타이머가 다시 켜짐
        pointer = CGPoint(x: 960, y: 1)
        coord.evaluate(contextProvider: { makeCtx() }, setHidden: { setHiddenState($0) })
        let shownAtEdgeAndTimerRestarted = !hidden && coord.hasActivePollTimer

        check("0.9.2 항상 가림 실행 검증: 포인터 이벤트 없이 되숨김·유지 조건 보존·숨은 동안/항상 보임 타이머 정지",
              noTimerInNever
              && timerRunsWhileAlwaysShown
              && keptOpenDuringPopup
              && keptOpenDuringDrag
              && hidWithoutPointerEvent
              && noTimerWhileAlwaysHidden
              && shownAtEdgeAndTimerRestarted)
    }

    // 21. 0.9.2 손쉬운 사용 권한 요청: 묻지 않는 조회 없이 hasPrompted 선확인 → 요청 반환값 판정 → 미허용만 기록
    let axSuiteName = "io.github.lokihost.snikt.test.accessibility.\(UUID().uuidString)"
    let axDefaults = UserDefaults(suiteName: axSuiteName)!
    defer { axDefaults.removePersistentDomain(forName: axSuiteName) }
    var fakeTrusted = true
    var promptCallCount = 0
    var axEvents: [String] = []

    func trackedHasPrompted() -> Bool {
        axEvents.append("hasPrompted")
        return readPersistedAccessibilityPrompted(defaults: axDefaults)
    }
    func trackedMarkPrompted() {
        axEvents.append("markPrompted")
        savePersistedAccessibilityPrompted(true, defaults: axDefaults)
    }
    func trackedRequestPrompt() -> Bool {
        promptCallCount += 1
        axEvents.append("requestPrompt")
        return fakeTrusted
    }

    // (1) 미기록 + 허용 → 요청 1회 · 기록 안 됨
    let askedWhenTrusted = requestAccessibilityPermissionOnceIfNeeded(
        hasPrompted: trackedHasPrompted,
        markPrompted: trackedMarkPrompted,
        requestPrompt: trackedRequestPrompt
    )
    let caseUnrecordedTrustedOK = !askedWhenTrusted
        && promptCallCount == 1
        && !readPersistedAccessibilityPrompted(defaults: axDefaults)
        && axEvents == ["hasPrompted", "requestPrompt"]

    // (2) 미기록 + 미허용 → 요청 1회 · 기록됨 (순서: hasPrompted → requestPrompt → markPrompted)
    axEvents.removeAll()
    promptCallCount = 0
    fakeTrusted = false
    let askedFirstUntrusted = requestAccessibilityPermissionOnceIfNeeded(
        hasPrompted: trackedHasPrompted,
        markPrompted: trackedMarkPrompted,
        requestPrompt: trackedRequestPrompt
    )
    let caseUnrecordedUntrustedOK = askedFirstUntrusted
        && promptCallCount == 1
        && readPersistedAccessibilityPrompted(defaults: axDefaults)
        && axEvents == ["hasPrompted", "requestPrompt", "markPrompted"]

    // (3) 기록됨 → 요청 0회 (defaults 오버로드 포함)
    axEvents.removeAll()
    promptCallCount = 0
    let askedWhenRecorded1 = requestAccessibilityPermissionOnceIfNeeded(
        hasPrompted: trackedHasPrompted,
        markPrompted: trackedMarkPrompted,
        requestPrompt: trackedRequestPrompt
    )
    let askedWhenRecorded2 = requestAccessibilityPermissionOnceIfNeeded(
        defaults: axDefaults,
        requestPrompt: trackedRequestPrompt
    )
    let caseRecordedOK = !askedWhenRecorded1
        && !askedWhenRecorded2
        && promptCallCount == 0
        && axEvents == ["hasPrompted"]

    let coreSwiftURL = dockDirURL.appending(path: "Core.swift")
    let coreSrc = (try? String(contentsOf: coreSwiftURL, encoding: .utf8)) ?? ""
    var coreRequestBodies: [String] = []
    var searchStart = coreSrc.startIndex
    while let fnRange = coreSrc.range(of: "func requestAccessibilityPermissionOnceIfNeeded(", range: searchStart..<coreSrc.endIndex) {
        let after = coreSrc[fnRange.lowerBound...]
        let end = after.range(of: "\n}")?.upperBound ?? after.endIndex
        coreRequestBodies.append(stripComments09(after[..<end]))
        searchStart = end
    }
    let coreHasNoAXQuery = coreRequestBodies.count == 2
        && coreRequestBodies.allSatisfy { !$0.contains("AXIsProcessTrusted") }

    check("0.9.2 손쉬운 사용 권한 요청: Core.swift 본문 선조회 0회 · 미기록+허용(요청1·미기록) · 미기록+미허용(요청1·기록) · 기록됨(요청0)",
          caseUnrecordedTrustedOK && caseUnrecordedUntrustedOK && caseRecordedOK && coreHasNoAXQuery)

    check("0.9.2 격리 기본값 순수 함수: 미지정·빈값·0·false 는 미허용, 1·true 만 허용",
          resolveIsolatedAccessibilityTrusted(env: [:]) == false
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": ""]) == false
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": "   "]) == false
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": "0"]) == false
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": "false"]) == false
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": "1"]) == true
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": "true"]) == true
          && resolveIsolatedAccessibilityTrusted(env: ["SNIKT_TEST_AX_TRUSTED": " TRUE \n"]) == true)

    // 22. 0.9.2 호출부 회귀 잠금: 두 화면 동일 enum 문구 · 되숨김 타이머 연결 · 권한 요청/설정 열기/앞으로 올 때 갱신
    let appInitBody = extractBody09("override init()")
    let makeHideMenuBody = extractBody09("private func makeHideModeMenuItem()")
    let settingsInitBody = extractBody09("init(delegate: AppDelegate)")
    let setBarHiddenBody = extractBody09("func setBarAutoHidden(")
    let evalAutoHideBody = extractBody09("func evaluateAutoHide(at ")
    let pollAutoHideBody = extractBody09("func pollAutoHideTick()")
    let syncSmartTimerBody = extractBody09("func syncSmartHideTimer(")
    let changeHideMenuBody = extractBody09("@objc func changeHideMode(")
    let applyHideSettingsBody = extractBody09("func applyHideModeFromSettings(")
    let appFinishLaunchBody = extractBody09("func applicationDidFinishLaunching(")
    let promptLaunchBody = extractBody09("func promptAccessibilityOnLaunchIfNeeded()")
    let openAxBody = extractBody09("@objc func openAccessibilitySettings()")
    let appActiveBody = extractBody09("@objc func appDidBecomeActive()")
    let makeSnapBody = extractBody09("func makeSettingsSnapshot()")
    let winBecomeKeyBody = extractBody09("func windowDidBecomeKey(")
    let allowAxClickBody = extractBody09("@objc private func allowAccessibilityClicked()")

    let promptIdxInLaunch = appFinishLaunchBody.range(of: "promptAccessibilityOnLaunchIfNeeded()")?.lowerBound
    let minWinIdxInLaunch = appFinishLaunchBody.range(of: "refreshMinimizedWindows()\n        refreshAppResources()")?.lowerBound
    let launchSyncTimerIdx = appFinishLaunchBody.range(of: "syncSmartHideTimer()")?.lowerBound
    let launchEvalAutoHideIdx = appFinishLaunchBody.range(of: "evaluateAutoHide(at: currentPointerLocation())")?.lowerBound
    let syncTimerInPosTransIdx = applyLoadBody.range(of: "self.syncSmartHideTimer()")?.lowerBound
    let syncTimerInReloadElseIdx = applyLoadBody.range(of: "\n                    syncSmartHideTimer()")?.lowerBound

    check("0.9.2 회귀 잠금 10: 두 화면 단일 enum 문구·되숨김 타이머(시작·설정 다시 읽기 두 분기 포함)·손쉬운 사용 선조회 없는 1회 요청/격리 기본값/화면 열기/포그라운드 갱신 연결",
          makeHideMenuBody.contains("NSMenuItem(title: DockHideMode.settingTitle,")
          && makeHideMenuBody.contains("NSMenu(title: DockHideMode.settingTitle)")
          && makeHideMenuBody.contains("title: mode.label,")
          && makeHideMenuBody.contains("sub.toolTip = mode.modeDescription")
          && !makeHideMenuBody.contains("\"가리기\"")
          && !makeHideMenuBody.contains("\"막대 자동 숨김\"")
          && settingsInitBody.contains("DockHideMode.allCases.map(\\.label)")
          && setupSettingsBody.contains("makeLabeledRow(DockHideMode.settingTitle, control: hideModeSegment)")
          && !setupSettingsBody.contains("\"자동 가리기\"")
          && !setupSettingsBody.contains("\"막대 자동 숨김\"")
          && refreshControlsBody.contains("hideModeDescriptionLabel.stringValue = snap.hideModeDescription")
          && setBarHiddenBody.contains("syncSmartHideTimer(evaluateImmediately: false)")
          && evalAutoHideBody.contains("autoHideTimers.evaluate(")
          && pollAutoHideBody.contains("case .always:")
          && pollAutoHideBody.contains("guard !isBarAutoHidden else { return }")
          && pollAutoHideBody.contains("evaluateAutoHide(at: currentPointerLocation())")
          && syncSmartTimerBody.contains("autoHideTimers.syncPollTimer(")
          && syncSmartTimerBody.contains("self?.pollAutoHideTick()")
          && changeHideMenuBody.contains("syncSmartHideTimer()")
          && applyHideSettingsBody.contains("syncSmartHideTimer()")
          && launchSyncTimerIdx != nil && launchEvalAutoHideIdx != nil && launchSyncTimerIdx! < launchEvalAutoHideIdx!
          && posIfIdx != nil && syncTimerInPosTransIdx != nil && syncTimerInReloadElseIdx != nil
          && posIfIdx! < syncTimerInPosTransIdx! && syncTimerInPosTransIdx! < syncTimerInReloadElseIdx!
          && promptIdxInLaunch != nil && minWinIdxInLaunch != nil && promptIdxInLaunch! < minWinIdxInLaunch!
          && appFinishLaunchBody.contains("NSApplication.didBecomeActiveNotification")
          && appInitBody.contains("""
        if isolatedSupport {
            let trusted = resolveIsolatedAccessibilityTrusted(env: env)
            isAccessibilityTrusted = { trusted }
            requestAccessibilityPrompt = { trusted }
            openAccessibilitySystemSettings = {}
        }
""")
          && promptLaunchBody.contains("requestAccessibilityPermissionOnceIfNeeded(")
          && !promptLaunchBody.contains("isAccessibilityTrusted")
          && !promptLaunchBody.contains("AXIsProcessTrusted")
          && promptLaunchBody.contains("hasPrompted: Self.readPersistedAccessibilityPromptFlag")
          && promptLaunchBody.contains("markPrompted: { Self.writePersistedAccessibilityPromptFlag(true) }")
          && promptLaunchBody.contains("requestPrompt: requestAccessibilityPrompt")
          && menuNeedsUpdateBody.contains("if isAccessibilityTrusted() {")
          && menuNeedsUpdateBody.contains("title: AccessibilityPermissionUI.appMenuHintTitle")
          && menuNeedsUpdateBody.contains("action: #selector(openAccessibilitySettings)")
          && menuNeedsUpdateBody.contains("hint.isEnabled = true")
          && makeSnapBody.contains("accessibilityTrusted: isAccessibilityTrusted()")
          && setupSettingsBody.contains("AccessibilityPermissionUI.settingsRowTitle")
          && setupSettingsBody.contains("accessibilityAllowButton.action = #selector(allowAccessibilityClicked)")
          && refreshControlsBody.contains("accessibilityStatusLabel.stringValue = snap.accessibilityStatusText")
          && refreshControlsBody.contains("accessibilityAllowButton.isEnabled = snap.isAccessibilityAllowButtonEnabled")
          && refreshControlsBody.contains("accessibilityDetailLabel.stringValue = detail")
          && allowAxClickBody.contains("delegate?.openAccessibilitySettings()")
          && openAxBody.contains("openAccessibilitySystemSettings()")
          && winBecomeKeyBody.contains("refreshControls()")
          && appActiveBody.contains("refreshSettingsWindowIfOpen()"))

    // 23. 0.10.1 Snikt 브랜딩: Info.plist 값(표시 이름·번들 ID·실행 파일·아이콘) · 아이콘 파일 · 옛 이름 부재
    let buildSh = (try? String(contentsOf: dockDirURL.appending(path: "build.sh"), encoding: .utf8)) ?? ""
    var plistDict: [String: Any] = [:]
    if let xmlStart = buildSh.range(of: "<?xml")?.lowerBound,
       let xmlEnd = buildSh.range(of: "</plist>")?.upperBound {
        let plistXML = String(buildSh[xmlStart..<xmlEnd]).replacingOccurrences(of: "$version", with: versionText ?? "")
        if let parsed = try? PropertyListSerialization.propertyList(from: Data(plistXML.utf8), format: nil) as? [String: Any] {
            plistDict = parsed
        }
    }
    let iconsDirURL = dockDirURL.deletingLastPathComponent().appending(path: "assets/icons")
    let fm = FileManager.default
    check("0.11.1 Snikt Info.plist 및 아이콘: 표시 이름·번들 ID·실행 파일·아이콘·버전",
          (plistDict["CFBundleName"] as? String) == "Snikt"
          && (plistDict["CFBundleDisplayName"] as? String) == "Snikt"
          && (plistDict["CFBundleIdentifier"] as? String) == "io.github.lokihost.snikt"
          && (plistDict["CFBundleExecutable"] as? String) == "Snikt"
          && (plistDict["CFBundleIconFile"] as? String) == "Snikt"
          && (plistDict["CFBundleShortVersionString"] as? String) == "0.11.1"
          && (plistDict["CFBundleVersion"] as? String) == "0.11.1"
          && buildSh.contains("Snikt.app")
          && buildSh.contains("Snikt.icns")
          && fm.fileExists(atPath: iconsDirURL.appending(path: "Snikt.icns").path)
          && fm.fileExists(atPath: iconsDirURL.appending(path: "snikt.png").path))

    let oldNameLines = (mainSrc + coreSrc + buildSh).split(separator: "\n")
        .filter { $0.lowercased().contains("docklab") && !$0.hasPrefix("let legacy") }
    check("Snikt 문구: 창·메뉴가 Snikt 이고 옛 이름은 설정 이전 상수에만 남음",
          mainSrc.contains("panel.title = \"Snikt\"")
          && mainSrc.contains("win.title = \"Snikt 설정\"")
          && mainSrc.contains("(\"Snikt 종료\", #selector(quit))")
          && oldNameLines.isEmpty)

    // 옛 설정 영역·폴더 이전 (임시 영역·임시 폴더만 사용)
    let copied = legacyDefaultsToCopy(current: [:], legacy: ["docklab.sample": true, "resourceStyle": "gauge"])
    check("설정 이전 판단: 새 영역이 비었고 옛 값이 있을 때만, 옛 이름 키는 새 이름으로",
          copied?.count == 2
          && copied?["snikt.sample"] as? Bool == true
          && copied?[resourceStyleDefaultsKey] as? String == "gauge"
          && legacyDefaultsToCopy(current: ["resourceStyle": "number"], legacy: ["resourceStyle": "gauge"]) == nil
          && legacyDefaultsToCopy(current: [:], legacy: [:]) == nil)
    let onceOnly: [String: Any] = ["docklab.startAtLoginAttempted": true, "accessibilityPrompted": true]
    let withoutOnce = legacyDefaultsToCopy(current: [:], legacy: onceOnly.merging(["docklab.sample": 7, "resourceStyle": "gauge"]) { $1 })
    check("설정 이전 제외: 자동 시작 시도·손쉬운 사용 요청 기록은 빼고 나머지 키는 그대로 복사",
          withoutOnce?.count == 2
          && withoutOnce?[startAtLoginAttemptedDefaultsKey] == nil
          && withoutOnce?[accessibilityPromptedDefaultsKey] == nil
          && withoutOnce?["snikt.sample"] as? Int == 7
          && withoutOnce?["resourceStyle"] as? String == "gauge"
          && legacyDefaultsToCopy(current: [:], legacy: onceOnly) == nil)

    let migrateRoot = fm.temporaryDirectory.appending(path: "snikt-migrate-\(UUID().uuidString)")
    let oldDir = migrateRoot.appending(path: "old"), newDir = migrateRoot.appending(path: "new")
    let oldDomain = "snikt.test.migrate.old.\(UUID().uuidString)", newDomain = "snikt.test.migrate.new.\(UUID().uuidString)"
    let std = UserDefaults.standard
    defer {
        try? fm.removeItem(at: migrateRoot)
        std.removePersistentDomain(forName: oldDomain)
        std.removePersistentDomain(forName: newDomain)
    }
    func text(_ dir: URL, _ name: String) -> String? { try? String(contentsOf: dir.appending(path: name), encoding: .utf8) }
    func migrate() throws {
        try migrateLegacySettings(defaults: std, domain: newDomain, legacyDomain: oldDomain, supportDir: newDir, legacySupportDir: oldDir)
    }
    try fm.createDirectory(at: oldDir.appending(path: "backup"), withIntermediateDirectories: true)
    for name in ["config.json", "drawer.json", "dock-restore.json"] {
        try Data("old \(name)".utf8).write(to: oldDir.appending(path: name))
    }
    // install.sh 가 첫 실행 전에 백업 폴더를 먼저 만들어 둔 상태에서도 옮겨야 한다.
    try fm.createDirectory(at: newDir.appending(path: "backup/apps"), withIntermediateDirectories: true)
    std.setPersistentDomain(["resourceStyle": "gauge"], forName: oldDomain)
    try migrate()
    let firstStyle = std.persistentDomain(forName: newDomain)?["resourceStyle"] as? String
    check("설정 이전 실행: 설정 값과 파일 3개를 복사하고 옛 값·파일은 그대로 둠",
          firstStyle == "gauge"
          && text(newDir, "config.json") == "old config.json"
          && text(newDir, "drawer.json") == "old drawer.json"
          && text(newDir, "dock-restore.json") == "old dock-restore.json"
          && text(oldDir, "config.json") == "old config.json"
          && std.persistentDomain(forName: oldDomain)?["resourceStyle"] as? String == "gauge")
    std.setPersistentDomain(["resourceStyle": "number"], forName: newDomain)
    try fm.removeItem(at: newDir.appending(path: "config.json"))
    try migrate()
    check("설정 이전은 한 번만: 새 영역에 값이 있으면 값도 파일도 다시 복사하지 않음",
          std.persistentDomain(forName: newDomain)?["resourceStyle"] as? String == "number"
          && text(newDir, "config.json") == nil)

    // 24. 0.10.1 사용량·위젯 영역은 배경 판 없이 유리 위에 바로 놓이고 CPU·메모리 숫자와 같은 색을 쓴다
    let showUsageBody = extractBody09("func showUsage() {")
    let paintTokens = ["wrapWithContrastBacking", "scrimColor", "NSBox", "fillColor", "backgroundColor", "onHoverChange"]
    check("0.10.1 사용량 영역: 배경 판을 칠하지 않고 여백(8·5)만 유지",
          showUsageBody.contains("inset(content, x: 8, y: 5)")
          && paintTokens.allSatisfy { !showUsageBody.contains($0) })
    check("0.10.1 위젯 4종(음악·배터리·일정·시계) 공용 판: 배경을 칠하지 않고 여백만 유지",
          makePlateBody.contains("inset(box, x: padX, y: padY)")
          && makePlateBody.contains("let padX: CGFloat = isVertical ? 4 : 8")
          && makePlateBody.contains("let padY: CGFloat = isVertical ? 5 : 4")
          && paintTokens.allSatisfy { !makePlateBody.contains($0) })

    let barTextStyleBody = extractBody09("func applyBarTextStyle(")
    let barTextBodies = [
        showUsageBody,
        extractBody09("func verticalProviderView("),
        extractBody09("func providerView("),
        extractBody09("func buildMusicWidgetContent("),
        extractBody09("func buildBatteryWidgetContent("),
        extractBody09("func buildCalendarWidgetContent("),
        extractBody09("func buildClockWidgetContent("),
    ]
    check("0.10.1 판 없는 글자: CPU·메모리 숫자와 같은 색, 흰색 고정 없음, 빈 구간은 trackColor",
          barTextStyleBody.contains("color: NSColor = ResourceVisualStyle.normalColor")
          && barTextBodies.allSatisfy { body in
              (body.contains("barLabel(") || body.contains("applyBarTextStyle("))
                  && !body.contains(" label(") && !body.contains("[label(")
                  && !body.contains("BarContrastStyle") && !body.contains("NSColor.white")
          }
          && mainSrc.components(separatedBy: "ResourceVisualStyle.trackColor.set").count == 3)

    // 합성한 색의 WCAG 대비. 날짜 칸은 옅은 바탕까지 겹쳐서 잰다. 색은 지정한 외형에서 풀어 읽는다.
    func rgba(_ color: NSColor, _ name: NSAppearance.Name) -> [CGFloat] {
        var out: [CGFloat] = []
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            if let c = color.usingColorSpace(.sRGB) { out = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent] }
        }
        return out
    }
    func over(_ c: [CGFloat], _ base: [CGFloat]) -> [CGFloat] {
        guard c.count == 4 else { return base }
        return (0..<3).map { c[$0] * c[3] + base[$0] * (1 - c[3]) }
    }
    func luminance(_ c: [CGFloat]) -> CGFloat {
        let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
    func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    let looks: [(name: NSAppearance.Name, base: [CGFloat])] = [(.aqua, [1, 1, 1]), (.darkAqua, [0, 0, 0])]
    let textColors = [ResourceVisualStyle.normalColor, ResourceVisualStyle.warningColor, ResourceVisualStyle.criticalColor]
    let dateBadge = ResourceVisualStyle.trackColor.withAlphaComponent(0.12)
    check("0.10.2 판 없는 글자·날짜 칸: 라이트(흰 바탕)·다크(검은 바탕) 모두 대비 4.5:1 이상",
          looks.allSatisfy { look in
              let badge = over(rgba(dateBadge, look.name), look.base)
              let reads = { (color: NSColor, base: [CGFloat]) in contrast(over(rgba(color, look.name), base), base) >= 4.5 }
              return textColors.allSatisfy { reads($0, look.base) }
                  && reads(ResourceVisualStyle.normalColor, badge) && reads(ResourceVisualStyle.criticalColor, badge)
          }
          && barTextBodies[5].contains("color: ResourceVisualStyle.criticalColor"))
    let shadowTokens = ["NSShadow", "shadow =", "shadowColor", "shadowBlurRadius", "makeThinShadow", "haloColor"]
    let badgeAndButtonBodies = [extractBody09("func makeWidgetLeadingBadge("), extractBody09("func makeSymbolIconButton(")]
    let gaugeDrawBody = mainSrc.components(separatedBy: "final class CircularGaugeView").last?.components(separatedBy: "\n}").first ?? ""
    check("0.10.3 그림자 없음: 막대 글자·기호·CPU/메모리 숫자·게이지에 halo 를 걸지 않음",
          ([barTextStyleBody, extractBody09("func barLabel("), gaugeDrawBody] + badgeAndButtonBodies + barTextBodies).allSatisfy { body in
              !body.isEmpty && shadowTokens.allSatisfy { !body.contains($0) }
          }
          && shadowTokens.allSatisfy { !coreSrc.contains($0) })

    // 화면 결함(라이트 외형 + 어두운 배경화면) 회귀: 막대 창에 준 외형을 그대로 적용한 창에서 색을 푼다.
    let darkPin = ".appearance = NSAppearance(named: .darkAqua)"
    let savedAppAppearance = NSApplication.shared.appearance
    NSApplication.shared.appearance = NSAppearance(named: .aqua)
    let barWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true)
    if extractBody09("func buildPanel() {").contains("panel" + darkPin) { barWindow.appearance = NSAppearance(named: .darkAqua) }
    let barLook = barWindow.effectiveAppearance.name
    let settingsLook = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true).effectiveAppearance.name
    NSApplication.shared.appearance = savedAppAppearance
    check("0.10.3 막대 창 외형: 시스템이 aqua 여도 darkAqua 이고 글자색이 밝게(빨강 성분 0.9 이상) 풀림, 고정 안 한 창은 aqua",
          barLook == .darkAqua && (rgba(ResourceVisualStyle.normalColor, barLook).first ?? 0) >= 0.9 && settingsLook == .aqua)
    check("0.10.3 유리판 창 4곳(막대·이름 풍선·끌기 배지·폴더) darkAqua 고정, 메뉴·팝오버는 시스템 외형, 강제 라이트 변수 없음",
          mainSrc.components(separatedBy: darkPin).count == 5
          && ["p", "ghost", "fp"].allSatisfy { mainSrc.contains(" " + $0 + darkPin) }
          && ["targetMenu", "popover", "pop"].allSatisfy { mainSrc.contains(" " + $0 + ".appearance = NSApp.effectiveAppearance") }
          && !mainSrc.contains("SNIKT_FORCE_LIGHT_APPEARANCE"))

    let scrimPlate = BlockPlateView(content: NSStackView(views: []), isVertical: false, opacity: 0.2)
    scrimPlate.applyMetrics(iconSize: 96, opacity: 0.2)
    scrimPlate.frame = NSRect(x: 0, y: 0, width: 200, height: 120)
    scrimPlate.layoutSubtreeIfNeeded()
    let scrimOrder = [scrimPlate.glass, scrimPlate.scrim, scrimPlate.bodyView].compactMap { scrimPlate.subviews.firstIndex(of: $0) }
    check("0.10.3 검은 층: 유리 위·글자 아래 alpha 0.65, 투명도와 무관, 둥글기·크기는 판과 같고 클릭을 안 받음, 유리판 4곳 모두",
          glassScrimAlpha == 0.65 && scrimPlate.scrim.fillColor == NSColor(white: 0, alpha: 0.65) && scrimPlate.scrim.alphaValue == 1
          && scrimOrder.count == 3 && scrimOrder == scrimOrder.sorted()
          && scrimPlate.scrim.cornerRadius == scrimPlate.glass.cornerRadius && scrimPlate.scrim.frame == scrimPlate.glass.frame
          && scrimPlate.scrim.hitTest(NSPoint(x: 100, y: 60)) == nil
          && mainSrc.contains("GlassScrimBox(radius: radius).fill(body)")
          && mainSrc.contains("GlassScrimBox(radius: glass.cornerRadius).fill(root, above: glass)"))
    check("0.10.2 외형 따름: 글자·경고·위험·빈 구간·날짜 칸 색이 외형마다 다르고 레이어에 굳히지 않음",
          (textColors + [ResourceVisualStyle.trackColor, dateBadge]).allSatisfy {
              rgba($0, .aqua) != rgba($0, .darkAqua)
          }
          && barTextBodies[5].contains("badge.fillColor = ResourceVisualStyle.trackColor.withAlphaComponent(0.12)")
          && barTextBodies.allSatisfy { !$0.contains(".cgColor") })

    // 같은 뷰를 둔 채 외형만 바꿔 실제로 다시 그린 색이 따라오는지 본다(CPU 40% 막대의 채움).
    let gaugeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 12), styleMask: [.borderless], backing: .buffered, defer: true)
    let gaugeView = ResourceGaugeView(frame: NSRect(x: 0, y: 0, width: 60, height: 12))
    gaugeView.usage = AppResourceUsage(cpuPct: 40, ramPct: 40)
    gaugeWindow.contentView = gaugeView
    func drawnFillLuminance(_ name: NSAppearance.Name) -> CGFloat? {
        gaugeWindow.appearance = NSAppearance(named: name)
        guard let rep = gaugeView.bitmapImageRepForCachingDisplay(in: gaugeView.bounds) else { return nil }
        gaugeView.cacheDisplay(in: gaugeView.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / gaugeView.bounds.width
        let x = ((gaugeView.bounds.width - gaugeView.barWidth) / 2).rounded() + 4  // CPU 막대 왼쪽 안
        guard let c = rep.colorAt(x: Int(x * scale), y: Int(4 * scale))?.usingColorSpace(.sRGB) else { return nil }
        return luminance([c.redComponent, c.greenComponent, c.blueComponent])
    }
    let drawn = [drawnFillLuminance(.aqua), drawnFillLuminance(.darkAqua), drawnFillLuminance(.aqua)]
    check("0.10.2 외형 전환: 같은 게이지 뷰가 라이트에서 짙게·다크에서 밝게·다시 짙게 그려짐",
          drawn.allSatisfy { $0 != nil } && drawn[0]! < 0.1 && drawn[1]! > 0.7 && drawn[2]! < 0.1)

    // 25. Claude 에이전트 목록 선택지 상시 표시 및 선택 시 경고 확인 시트 회귀 시험
    let claudeOptDir = FileManager.default.temporaryDirectory.appending(path: "snikt-claude-opt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: claudeOptDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: claudeOptDir) }
    let claudeOptURL = claudeOptDir.appending(path: "config.json")

    let freshCfg = try Config.load(from: claudeOptURL)
    check("Claude 선택지 (라): 새 설정의 claudeDirectUsageEnabled 기본값은 false",
          !Config().claudeDirectUsageEnabled && !freshCfg.claudeDirectUsageEnabled)

    let otherDiscovered = [
        Provider(provider: "codex", label: "Codex", available: true, session: nil, weekly: nil, tokens: nil),
        Provider(provider: "gemini", label: "Gemini", available: true, session: nil, weekly: nil, tokens: nil),
    ]
    let freshSnapEmpty = buildSettingsWindowSnapshot(
        config: freshCfg, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: []
    )
    let freshSnapWithOthers = buildSettingsWindowSnapshot(
        config: freshCfg, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: otherDiscovered
    )
    check("Claude 선택지 (가): 새 설정에서 에이전트 목록에 Claude (비공식) 행이 항상 있고 체크 해제 상태",
          freshSnapEmpty.providerRows == [
              SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: false),
          ]
          && freshSnapWithOthers.providerRows == [
              SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: false),
              SettingsProviderRow(id: "codex", label: "Codex", isVisible: true),
              SettingsProviderRow(id: "gemini", label: "Gemini", isVisible: true),
          ])

    let checkOnAction = resolveSettingsProviderToggle(
        id: "claude", isChecked: true, usageCommand: freshCfg.usageCommand, discoveredProviders: otherDiscovered
    )
    var currentClaudeCfg = freshCfg
    let cancelledDidEnable = try applyClaudeDirectUsageConfirmation(confirmed: false) {
        currentClaudeCfg = try Config.update(at: claudeOptURL, fallback: currentClaudeCfg, .claudeDirectUsageEnabled(true))
    }
    let afterCancelDisk = try Config.load(from: claudeOptURL)
    let snapAfterCancel = buildSettingsWindowSnapshot(
        config: afterCancelDisk, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: otherDiscovered
    )
    check("Claude 선택지 (나): 꺼진 Claude 체크 시 확인 창을 거치며 취소하면 claudeDirectUsageEnabled 가 false·체크 해제로 유지",
          checkOnAction == .confirmEnableClaudeDirectUsage
          && !cancelledDidEnable
          && !currentClaudeCfg.claudeDirectUsageEnabled
          && !afterCancelDisk.claudeDirectUsageEnabled
          && snapAfterCancel.providerRows.first == SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: false))

    let confirmedDidEnable = try applyClaudeDirectUsageConfirmation(confirmed: true) {
        currentClaudeCfg = try Config.update(at: claudeOptURL, fallback: currentClaudeCfg, .claudeDirectUsageEnabled(true))
    }
    let afterConfirmDisk = try Config.load(from: claudeOptURL)
    let snapAfterConfirm = buildSettingsWindowSnapshot(
        config: afterConfirmDisk, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: otherDiscovered
    )
    let checkOffAction = resolveSettingsProviderToggle(
        id: "claude", isChecked: false, usageCommand: afterConfirmDisk.usageCommand, discoveredProviders: discovered
    )
    check("Claude 선택지 (다): 확인 시 claudeDirectUsageEnabled 가 true 로 저장되어 체크되고, 끌 때는 경고 없이 비활성 경로로 연결",
          confirmedDidEnable
          && currentClaudeCfg.claudeDirectUsageEnabled
          && afterConfirmDisk.claudeDirectUsageEnabled
          && snapAfterConfirm.providerRows.first == SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: true)
          && checkOffAction == .setClaudeDirectUsage(false))

    var cmdCfg = Config()
    cmdCfg.usageCommand = ["/usr/local/bin/custom-usage"]
    cmdCfg.hiddenProviders = ["claude"]
    let snapCmdHidden = buildSettingsWindowSnapshot(
        config: cmdCfg, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: discovered
    )
    cmdCfg.hiddenProviders = []
    let snapCmdVisible = buildSettingsWindowSnapshot(
        config: cmdCfg, configError: nil, resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: discovered
    )
    let cmdToggleOn = resolveSettingsProviderToggle(
        id: "claude", isChecked: true, usageCommand: cmdCfg.usageCommand, discoveredProviders: discovered
    )
    let brokenFreshSnap = buildSettingsWindowSnapshot(
        config: Config(), configError: "깨진 JSON", resourceStyle: .number, resourceStyleOverriddenByEnv: false,
        canManageStartAtLogin: false, startAtLoginStatus: .notRegistered, startAtLoginLastError: nil,
        discoveredProviders: []
    )
    let confirmSheetBody = extractBody09("private func presentClaudeDirectUsageConfirmation()")
    check("Claude 선택지: usageCommand 공급 시 일반 숨김 토글·편집 잠금 시 행 유지/비활성·별도 하단 체크박스 제거 및 시트 연결",
          snapCmdHidden.providerRows.first == SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: false)
          && snapCmdVisible.providerRows.first == SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: true)
          && cmdToggleOn == .setProviderHidden(id: "claude", shouldHide: false)
          && !brokenFreshSnap.isConfigEditable
          && brokenFreshSnap.providerRows == [SettingsProviderRow(id: "claude", label: "Claude (비공식)", isVisible: false)]
          && !mainSrc.contains("claudeDirectUsageCheck")
          && !mainSrc.contains("Claude 사용량 직접 조회(비공식)")
          && pCheckBody.contains("resolveSettingsProviderToggle(")
          && pCheckBody.contains("presentClaudeDirectUsageConfirmation()")
          && pCheckBody.contains("delegate?.setClaudeDirectUsage(")
          && confirmSheetBody.contains("alert.beginSheetModal(for: window)")
          && confirmSheetBody.contains("ClaudeDirectUsageUI.warningMessage")
          && confirmSheetBody.contains("applyClaudeDirectUsageConfirmation(confirmed: response == .alertFirstButtonReturn)")
          && confirmSheetBody.contains("setClaudeDirectUsage(true)")
          && ClaudeDirectUsageUI.confirmButtonTitle == "켜기"
          && ClaudeDirectUsageUI.cancelButtonTitle == "취소")
} catch {
    check("0.9 위젯 검사 블록", false)
}

print("\(checks)개 검사, 실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
