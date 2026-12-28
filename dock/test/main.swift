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
    ShownBlock(type: .apps, title: "일", apps: [AppEntry(id: "a", running: false), AppEntry(id: "b", running: true)], blockIndex: 1),
    ShownBlock(type: .running, apps: [AppEntry(id: "d", running: true)]),
    ShownBlock(type: .apps, apps: [AppEntry(id: "c", running: true)], blockIndex: 3),
    ShownBlock(type: .trash),
])
check("빈 블록은 안 그림 (끌기 중에만 표시)",
      show([Block(type: .apps, title: "빈"), Block(type: .apps, apps: ["missing"]), play, Block(type: .running)], ["c"]).map(\.type) == [.apps, .trash]
      && blocksToShow([Block(type: .apps, title: "빈"), play], running: [], installed: { $0 != "missing" }, includeEmptyApps: true).map(\.blockIndex) == [0, 1, nil])
check("running·usage·trash 는 하나씩", show([Block(type: .running), Block(type: .usage), Block(type: .trash), Block(type: .running), Block(type: .usage), Block(type: .trash)], ["a"]).map(\.type) == [.running, .usage, .trash])
check("기본 배치에 trash 가 맨 오른쪽에 포함됨", Config().blocks.last?.type == .trash)
check("trash 배치: 없으면 맨 오른쪽, 있으면 지정 자리, 두 번 적히면 처음 자리만",
      show([play, Block(type: .usage)], []).map(\.type) == [.apps, .usage, .trash]
      && show([Block(type: .trash), play, Block(type: .usage)], []).map(\.type) == [.trash, .apps, .usage]
      && show([play, Block(type: .trash), Block(type: .usage), Block(type: .trash)], []).map(\.type) == [.apps, .trash, .usage])
check("그릴 것이 없으면 usage 와 trash", show([], []).map(\.type) == [.usage, .trash])
check("설정 오류 안내 자리 (trash 가 있어도 안내 usage 는 휴지통 왼쪽)", show([play], [], needsUsage: true).map(\.type) == [.apps, .usage, .trash]
    && show([Block(type: .usage)], [], needsUsage: true).map(\.type) == [.usage, .trash]
    && show([Block(type: .trash)], [], needsUsage: true).map(\.type) == [.usage, .trash])

// 아이콘 추가·삭제·이동·블록 간 이동·중복 방지·삭제 불가·끌기 판정
let editBlocksBase = [
    Block(type: .apps, title: "기본", apps: ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal"]),
    Block(type: .apps, title: "개발", apps: ["com.dev.a", "com.dev.b"]),
    Block(type: .running),
    Block(type: .usage),
    Block(type: .trash),
]
check("앱 추가: 첫 apps 블록 끝에 추가, 중복 추가 안 함",
      pinApp("com.new.app", into: editBlocksBase)[0].apps == ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.new.app"]
      && pinApp("com.dev.a", into: editBlocksBase) == editBlocksBase
      && pinApp("pid:123", into: editBlocksBase) == editBlocksBase)
check("apps 블록이 없으면 새로 만들어 추가",
      pinApp("com.new.app", into: [Block(type: .running), Block(type: .usage)]) == [Block(type: .apps, apps: ["com.new.app"]), Block(type: .running), Block(type: .usage)])
check("앱 삭제: 일반 고정 앱 삭제, Finder 는 삭제 불가",
      removePinnedApp("com.apple.Safari", from: editBlocksBase)[0].apps == ["com.apple.finder", "com.apple.Terminal"]
      && removePinnedApp("com.apple.finder", from: editBlocksBase) == editBlocksBase
      && !canRemovePinnedApp("com.apple.finder") && canRemovePinnedApp("com.apple.Safari"))
check("블록 안 위치 이동",
      movePinnedApp("com.apple.Terminal", in: editBlocksBase, toBlock: 0, before: "com.apple.finder")[0].apps == ["com.apple.Terminal", "com.apple.finder", "com.apple.Safari"]
      && movePinnedApp("com.apple.finder", in: editBlocksBase, toBlock: 0, before: nil)[0].apps == ["com.apple.Safari", "com.apple.Terminal", "com.apple.finder"])
let movedAcross = movePinnedApp("com.apple.Safari", in: editBlocksBase, toBlock: 1, before: "com.dev.b")
check("블록 사이 이동: 원래 블록에서 빠지고 새 블록 지정 자리에 들어가며 중복 없음, title 유지",
      movedAcross[0].apps == ["com.apple.finder", "com.apple.Terminal"]
      && movedAcross[0].title == "기본"
      && movedAcross[1].apps == ["com.dev.a", "com.apple.Safari", "com.dev.b"]
      && movedAcross[1].title == "개발")
check("running 앱을 apps 블록 특정 자리에 끌어서 고정",
      movePinnedApp("com.run.app", in: editBlocksBase, toBlock: 1, before: "com.dev.a")[1].apps == ["com.run.app", "com.dev.a", "com.dev.b"])
check("이미 고정된 앱을 지정 자리에 pin 하면 중복 없이 이동",
      pinApp("com.dev.b", into: editBlocksBase, blockIndex: 0, before: "com.apple.Safari")[0].apps == ["com.apple.finder", "com.dev.b", "com.apple.Safari", "com.apple.Terminal"]
      && pinApp("com.dev.b", into: editBlocksBase, blockIndex: 0, before: "com.apple.Safari")[1].apps == ["com.dev.a"])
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
check("토글·명시 지정 시 목록에 없는 기존 id 유지",
      togglingHiddenProvider("codex", in: ["stale"]) == ["stale", "codex"]
      && togglingHiddenProvider("codex", in: ["stale", "codex"]) == ["stale"]
      && settingHiddenProvider("codex", hidden: true, in: ["stale", "codex"]) == ["stale", "codex"]
      && settingHiddenProvider("codex", hidden: false, in: ["stale", "codex"]) == ["stale"])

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
try Data(#"{"blocks":[{"type":"usage"},{"type":"apps","title":"일","apps":["a"],"color":1},{"type":"running"},{"type":"trash"}],"usageCommand":["/old"],"replaceSystemDock":true,"hiddenProviders":["codex","old"],"customExtra":42}"#.utf8).write(to: file)
let loadedRich = try Config.load(from: file)
check("blocks·replaceSystemDock·hiddenProviders 해석", loadedRich.blocks == [Block(type: .usage), Block(type: .apps, title: "일", apps: ["a"]), Block(type: .running), Block(type: .trash)]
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
let restoreFile = folder.appendingPathComponent("DockLab/dock-restore.json")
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
