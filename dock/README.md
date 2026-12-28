# DockLab (임시 이름)

화면 아래에 뜨는 앱 막대입니다. 막대는 사이를 띄운 Liquid Glass(`NSGlassEffectContainerView` · `NSGlassEffectView`) 블록 여러 개로 나뉘고, 그중 하나에 AI 서비스의 남은 사용량을 보여 줍니다.
macOS 26 이상, Apple 실리콘에서 동작합니다. 기본값에서는 원래 Dock 을 건드리지 않으며, 원하면 대체 모드("원래 Dock 숨기기")를 켜서 원래 Dock 자리에 놓을 수 있습니다.

## 빌드와 실행

```sh
./build.sh          # DockLab.app 을 만든다 (Xcode 없이 명령줄 도구만 필요)
./test.sh           # 화면과 무관한 로직 검사
open -g DockLab.app
```

Dock 이나 메뉴 막대에는 아이콘이 없습니다. 블록을 오른쪽 클릭하면 원래 Dock 숨기기, 사용량 갱신, 설정 파일 열기, 설정 다시 읽기, 종료 메뉴가 나옵니다.

## 필요 권한

없습니다. 로그인 토큰, 키체인, 대화 파일도 읽지 않습니다.
기본 모드에서는 원래 Dock 의 위치·크기·자동 숨김 값만 읽습니다. 대체 모드(`replaceSystemDock`)를 켜면 원래 값을 `dock-restore.json` 에 저장한 뒤 `com.apple.dock` 의 `autohide`, `autohide-delay` 두 키만 바꾸고 `killall Dock` 으로 적용합니다.
다만 `usageCommand` 에 적은 명령은 사용자 권한으로 그대로 실행되니, 믿을 수 있는 명령만 적으세요.

## 설정

`~/Library/Application Support/DockLab/config.json` 파일입니다. 없으면 첫 실행 때 기본값으로 만들어집니다. 고친 뒤에는 오른쪽 클릭 메뉴에서 "설정 다시 읽기"를 고르세요.

```json
{
  "blocks": [
    {"type": "apps", "title": "기본", "apps": ["com.apple.finder", "com.apple.Safari"]},
    {"type": "apps", "title": "개발", "apps": ["com.apple.Terminal", {"folder": "도구", "apps": ["com.apple.dt.Xcode", "com.apple.ActivityMonitor"]}]},
    {"type": "running"},
    {"type": "usage"},
    {"type": "trash"}
  ],
  "usageCommand": ["/opt/homebrew/bin/baton", "usage", "--json"],
  "icons": {"cursor": "~/Pictures/my-icon.png"},
  "replaceSystemDock": false,
  "hiddenProviders": [],
  "appearance": {"iconSize": 44, "opacity": 1.0, "position": "bottom"}
}
```

| 키 | 뜻 |
|---|---|
| `blocks` | 순서대로 놓을 블록(가로 배치는 왼쪽→오른쪽, 세로 배치는 위→아래). 빈 블록은 그리지 않습니다. |
| `usageCommand` | 사용량 JSON 을 출력하는 명령. 첫 값은 절대경로이고 나머지는 인자입니다. |
| `icons` | 공급자(`provider` 값)별 아이콘 파일. 선택 사항입니다. |
| `replaceSystemDock` | `true` 면 원래 Dock 을 숨기고 가장자리 끝까지 사용해 배치합니다(위치를 바꿔도 숨김은 유지). 기본값 `false`. |
| `hiddenProviders` | 사용량 영역과 팝오버에서 숨길 공급자(`provider` 값) 목록. 기본값 `[]` (새 공급자는 기본 표시). |
| `appearance` | 막대 모양. `iconSize`(32~96, 기본 44), `opacity`(0.2~1.0, 유리 판 불투명도, 기본 1.0), `position`(`bottom`·`top`·`left`·`right`, 기본 `bottom`). 범위 밖 수는 가까운 끝값으로 맞추고, 모르는 `position` 은 오류로 처리합니다. 막대 빈 곳이나 블록 우클릭 메뉴에서도 바로 조절할 수 있습니다. |

블록 종류:

- `apps`: 고른 앱과 앱 폴더 묶음. `apps` 에 번들 ID 문자열과 `{"folder": "이름", "apps": ["번들ID", ...]}` 객체를 섞어 적을 수 있고, 이름표가 필요하면 `title` 을 적습니다. 여러 개 만들 수 있으며 폴더 안 폴더는 허용하지 않습니다. 설치되지 않은 앱은 화면에서 건너뜁니다.
- `running`: 폴더 안 앱을 포함해 어느 `apps` 블록에도 없는 실행 중 앱. 하나만 그립니다.
- `usage`: AI 사용량. 하나만 그립니다.
- `trash`: 휴지통 아이콘. 누르면 Finder 로 휴지통을 엽니다. `blocks` 에 적지 않아도 기본으로 막대 맨 오른쪽에 항상 보이며, 위치를 옮기고 싶을 때만 원하는 자리에 `{"type": "trash"}` 를 적습니다(하나만 표시).

앱의 번들 ID 는 `mdls -name kMDItemCFBundleIdentifier /Applications/앱이름.app` 으로 볼 수 있습니다.

## 아이콘 추가·삭제·순서 바꾸기

기본 Dock 처럼 막대에서 바로 고정 앱을 편집할 수 있으며, 변경은 `config.json` 의 `blocks[].apps` 에 즉시 저장됩니다(다른 설정 키는 유지되며, 설정 파일이 깨져 있으면 덮어쓰지 않습니다).

- **오른쪽 클릭 메뉴**: 실행 중(`running`) 앱 아이콘은 **Dock 에 추가**, 고정(`apps`) 앱 아이콘은 **Dock 에서 삭제**가 나옵니다. Finder 와 휴지통은 삭제할 수 없습니다.
- **끌어서 순서·블록 바꾸기**: 고정 앱 아이콘을 끌면 놓일 자리로 다른 아이콘이 비켜나며, 같은 `apps` 블록 안과 여러 `apps` 블록 사이 모두 옮길 수 있습니다.
- **끌어서 추가**: `running` 블록의 아이콘을 `apps` 블록으로 끌어다 놓거나, Finder 에서 `.app` 을 막대에 끌어다 놓아 고정할 수 있습니다.
- **끌어서 삭제**: 고정 앱 아이콘을 막대가 붙은 가장자리의 반대쪽으로 60pt 이상 끌어다 놓으면("삭제" 표시) 고정이 해제됩니다. 막대 근처에서 놓으면 취소됩니다.
- **앱 폴더**: 아이콘을 다른 아이콘이나 폴더의 **가운데 50%** 위에 놓거나 오른쪽 클릭해 **새 폴더에 넣기**를 고르면 폴더가 만들어집니다(가장자리 25% 에 놓으면 순서 이동). 폴더 타일은 앞에서부터 설치된 앱 4개를 2×2 로 보여 주고, 누르면 5열 유리 판이 펼쳐집니다(화면 높이의 60% 를 넘으면 스크롤). 펼친 판의 폴더 이름을 눌러 이름을 바꿀 수 있으며, 바깥 클릭·`Esc`·앱 실행 때 닫힙니다. 앱을 펼친 판 밖으로 끌어내거나 오른쪽 클릭해 **폴더에서 빼기**를 고르면 빠지며, 설정 기준 앱이 1개 남으면 폴더가 풀리고 0개면 폴더가 사라집니다(Finder·휴지통·사용량은 폴더에 넣을 수 없습니다).

## 앱 서랍 (전체 화면 격자)

막대 맨 앞(왼쪽 첫 칸, 세로 배치는 맨 위 첫 칸)에는 항상 **앱 서랍** 버튼이 놓이며 삭제하거나 폴더에 넣을 수 없습니다.

- **수집 대상**: `/Applications`, `/System/Applications`, `~/Applications` 와 그 바로 아래 하위 폴더에 있는 `.app` 을 모아 보여 주며, 같은 번들 ID 는 한 번만 표시합니다.
- **화면과 검색**: 화면 전체를 덮는 유리 흐림 배경 위에 기본 7열 × 5행(화면이 작으면 열·행 수 자동 축소) 격자와 아래쪽 쪽 점이 나타납니다. 열자마자 위쪽 검색 칸에 바로 입력할 수 있고(이름 부분 일치), `Return` 을 누르면 첫 검색 결과를 실행합니다.
- **쪽 넘기기·닫기**: 트랙패드 두 손가락 가로 쓸기, 좌우 화살표 키(검색어가 비어 있을 때), 아래쪽 쪽 점 클릭으로 쪽을 넘깁니다. `Esc`, 빈 곳 클릭, 앱 실행, 막대의 **앱 서랍** 버튼 다시 누르기로 닫습니다.
- **정리와 저장**: 아이콘을 끌어 순서를 바꾸거나(화면 좌우 끝에 대면 이전·다음 쪽으로 이동) 다른 아이콘 위에 놓아 폴더를 만들 수 있으며, 폴더에 앱이 1개만 남으면 자동으로 해제됩니다. 서랍 안 아이콘을 오른쪽 클릭해 **Dock 에 추가**로 고정할 수 있습니다(앱 파일 삭제는 하지 않음). 서랍 배치는 `~/Library/Application Support/DockLab/drawer.json` 에 별도 저장되며, 새로 설치한 앱은 끝에 붙고 깨진 `drawer.json` 은 덮어쓰지 않습니다.

## 원래 Dock 대체와 복구

블록을 오른쪽 클릭해 **원래 Dock 숨기기**를 켜거나 `config.json` 에 `"replaceSystemDock": true` 를 넣고 **설정 다시 읽기**를 고르면 대체 모드가 켜집니다.

1. 현재 `com.apple.dock` 의 `autohide`, `autohide-delay` 값(없던 키는 `null`)을 `~/Library/Application Support/DockLab/dock-restore.json` 에 먼저 저장합니다. 저장 파일이 이미 있으면 덮어쓰지 않습니다.
2. `autohide=true`, `autohide-delay=1000` 으로 쓰고 `killall Dock` 으로 적용합니다.
3. DockLab 막대가 화면 맨 아래(원래 Dock 자리)로 내려옵니다.

원래 Dock 은 아래 때 자동으로 복구됩니다(저장해 둔 값으로 되돌리고, 원래 없던 키는 삭제한 뒤 `killall Dock` 실행 후 `dock-restore.json` 삭제):

- 오른쪽 클릭 메뉴에서 **원래 Dock 숨기기**를 끌 때
- DockLab 을 정상 종료하거나 `SIGTERM`·`SIGINT` 로 종료할 때
- 비정상 종료 뒤 `replaceSystemDock` 이 꺼져 있거나 설정 파일이 깨진 상태로 DockLab 을 다시 켤 때

앱이 떠 있는 동안 **설정 다시 읽기**에서 설정 파일 오류가 나면 직전의 올바른 설정과 대체 상태를 그대로 유지하고 오류만 알립니다. `replaceSystemDock` 이 켜진 채 DockLab 을 다시 켜면 기존 `dock-restore.json` 을 유지한 채 숨김 상태를 이어갑니다.

앱 없이 원래 Dock 을 바로 되돌리려면 복구 스크립트를 실행하세요.

```sh
./restore-dock.sh
```

## AI 사용량

`usageCommand` 를 5분마다 셸 없이 실행합니다. 30초 안에 끝나고 종료 코드가 0 이어야 합니다. 표준 출력은 아래 형식의 JSON 배열입니다.

```json
[
  {
    "provider": "claude",
    "label": "Claude",
    "available": true,
    "session": {"leftPct": 72, "resetsAt": 1798443429000},
    "weekly": {"leftPct": 96, "resetsAt": 1798966800000},
    "tokens": {"today": 1200000, "last30d": 350000000}
  }
]
```

- `provider`, `label`, `available` 은 필수입니다. 나머지는 없거나 `null` 이어도 됩니다.
- `leftPct` 는 남은 비율(0~100), `resetsAt` 은 초기화 시각(epoch 밀리초)입니다.
- `available` 이 `false` 인 공급자는 숨깁니다. 모르는 필드는 무시합니다.
- 형식이 틀린 항목은 빼고, 팝오버에 “읽지 못한 항목 N개”로 알립니다. 쓸 항목이 하나도 없으면 갱신 실패입니다.
- 값이 없으면 `—` 로 표시합니다. 갱신에 실패하면 이전 값을 흐리게 두고 팝오버에 이유를 적습니다.

블록을 클릭하면 초기화 시각, 오늘·30일 토큰, 마지막 갱신 시각이 나옵니다.

사용량 블록이나 그 팝오버를 오른쪽 클릭하면 현재 `usageCommand` 가 돌려준 에이전트(공급자) 목록이 체크 표시로 나오며, 눌러서 바로 켜고 끌 수 있습니다. 선택은 `hiddenProviders` 에 저장되고, 전부 꺼도 블록은 "표시할 에이전트 없음" 안내를 남겨 다시 켤 수 있습니다.

공급자 아이콘은 `icons` 에 적은 파일, 이 Mac 에 설치된 그 공급자의 앱 아이콘, 첫 글자 배지 순으로 고릅니다. 앱 아이콘을 찾는 공급자는 `claude`, `codex`, `gemini` 입니다. 회사 로고 파일은 저장소에 없습니다.

## 알려진 한계

- 대체 모드를 켜도 화면 아래 창 영역을 예약하지 못하므로, 최대화하거나 아래까지 내려온 창은 막대 밑으로 들어갑니다.
- 자동 숨김, 최소화 창 미리보기, 다운로드 스택, 파일·폴더 올리기, 블록(사용량·휴지통) 자체 끌기, 설정 창은 없습니다.
- 앱 아이콘 클릭 시 창이 모두 최소화돼 있으면 `NSWorkspace` 의 앱 열기(다시 열기 이벤트)로 다시 엽니다. 앱 자체가 다시 열기 이벤트에서 창을 복원하지 않는 경우는 macOS 기본 동작을 따릅니다.
- `SIGKILL`(`kill -9`)이나 전원 차단으로 앱이 종료되면 종료 복구가 실행되지 않습니다. `replaceSystemDock` 이 꺼져 있으면 앱을 다시 켤 때 자동 복구되고, 켜져 있으면 숨김이 이어지므로 다시 켠 앱을 정상 종료하거나 `./restore-dock.sh` 로 되돌릴 수 있습니다.
- 주 화면에만 뜹니다.
- 앱이 아주 많으면 아이콘이 24pt 까지 줄고, 그래도 넘치면 양끝이 잘립니다.

## 라이선스

MIT
