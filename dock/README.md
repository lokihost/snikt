# DockLab (임시 이름)

화면 아래에 뜨는 앱 막대입니다. 막대는 사이를 띄운 블록 여러 개로 나뉘고, 그중 하나에 AI 서비스의 남은 사용량을 보여 줍니다.
macOS 26 이상, Apple 실리콘에서 동작합니다. 원래 Dock 은 숨기거나 바꾸지 않습니다.

## 빌드와 실행

```sh
./build.sh          # DockLab.app 을 만든다 (Xcode 없이 명령줄 도구만 필요)
./test.sh           # 화면과 무관한 로직 검사
open -g DockLab.app
```

Dock 이나 메뉴 막대에는 아이콘이 없습니다. 블록을 오른쪽 클릭하면 사용량 갱신, 설정 파일 열기, 설정 다시 읽기, 종료 메뉴가 나옵니다.

## 필요 권한

없습니다. 로그인 토큰, 키체인, 대화 파일도 읽지 않습니다. 막대를 겹치지 않게 놓으려고 원래 Dock 의 위치·크기·자동 숨김 값만 읽습니다.
다만 `usageCommand` 에 적은 명령은 사용자 권한으로 그대로 실행되니, 믿을 수 있는 명령만 적으세요.

## 설정

`~/Library/Application Support/DockLab/config.json` 파일입니다. 없으면 첫 실행 때 기본값으로 만들어집니다. 고친 뒤에는 오른쪽 클릭 메뉴에서 "설정 다시 읽기"를 고르세요.

```json
{
  "blocks": [
    {"type": "apps", "title": "기본", "apps": ["com.apple.finder", "com.apple.Safari"]},
    {"type": "apps", "title": "개발", "apps": ["com.apple.Terminal"]},
    {"type": "running"},
    {"type": "usage"}
  ],
  "usageCommand": ["/opt/homebrew/bin/baton", "usage", "--json"],
  "icons": {"cursor": "~/Pictures/my-icon.png"}
}
```

| 키 | 뜻 |
|---|---|
| `blocks` | 왼쪽부터 놓을 블록. 빈 블록은 그리지 않습니다. |
| `usageCommand` | 사용량 JSON 을 출력하는 명령. 첫 값은 절대경로이고 나머지는 인자입니다. |
| `icons` | 공급자(`provider` 값)별 아이콘 파일. 선택 사항입니다. |

블록 종류:

- `apps`: 고른 앱 묶음. `apps` 에 번들 ID 를 적고, 이름표가 필요하면 `title` 을 적습니다. 여러 개 만들 수 있습니다. 설치되지 않은 앱은 건너뜁니다.
- `running`: 어느 `apps` 블록에도 없는 실행 중 앱. 하나만 그립니다.
- `usage`: AI 사용량. 하나만 그립니다.

앱의 번들 ID 는 `mdls -name kMDItemCFBundleIdentifier /Applications/앱이름.app` 으로 볼 수 있습니다.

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

공급자 아이콘은 `icons` 에 적은 파일, 이 Mac 에 설치된 그 공급자의 앱 아이콘, 첫 글자 배지 순으로 고릅니다. 앱 아이콘을 찾는 공급자는 `claude`, `codex`, `gemini` 입니다. 회사 로고 파일은 저장소에 없습니다.

## 알려진 한계

- 다른 앱의 창을 밀어내지 못하므로, 화면 아래까지 내려온 창은 막대에 가려집니다.
- 주 화면에만 뜹니다.
- 앱이 아주 많으면 아이콘이 24pt 까지 줄고, 그래도 넘치면 양끝이 잘립니다.

## 라이선스

MIT
