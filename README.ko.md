[English](README.md) | **한국어**

<div align="center">

<img src="assets/icons/snikt.png" width="128" height="128" alt="Snikt 앱 아이콘">

# Snikt

**화면 가장자리에 뜨는 Liquid Glass 앱 막대 — macOS Dock 대체 앱**

macOS 26 이상 · Apple 실리콘 · 버전 0.11.1

</div>

Snikt 의 막대는 사이를 띄운 Liquid Glass(`NSGlassEffectContainerView` · `NSGlassEffectView`) 블록 여러 개로 나뉩니다. 앱 블록 옆에 AI 서비스의 남은 사용량과 위젯을 둘 수 있습니다. 막대는 시스템의 라이트·다크 설정과 상관없이 어두운 유리와 밝은 글자로 그립니다.

기본값에서는 원래 Dock 을 건드리지 않습니다. 원하면 [대체 모드](#원래-dock-대체와-복구)를 켜서 원래 Dock 자리에 놓을 수 있습니다.

<div align="center">

<img src="assets/screenshots/bar.png" width="100%" alt="고정 앱·AI 사용량·배터리·시계 위젯이 있는 Snikt 막대">

<img src="assets/screenshots/settings.png" width="520" alt="Snikt 설정 창">

<sub>시연 구성이며 사용량 값은 예시입니다.</sub>

</div>

> [!IMPORTANT]
> 원래 Dock 을 숨긴 뒤 되돌리고 싶으면 리포 루트에서 `dock/restore-dock.sh` 를 실행하세요. 자세한 내용은 [원래 Dock 대체와 복구](#원래-dock-대체와-복구)에 있습니다.

## 목차

- [요구 사항](#요구-사항)
- [빌드](#빌드)
- [설치](#설치)
- [원래 Dock 대체와 복구](#원래-dock-대체와-복구)
- [기능](#기능)
- [AI 사용량 조회](#ai-사용량-조회)
- [필요 권한](#필요-권한)
- [설정 키](#설정-키)
- [알려진 한계](#알려진-한계)
- [제거](#제거)
- [기여·보안·변경 기록](#기여보안변경-기록)
- [라이선스](#라이선스)

## 요구 사항

- macOS 26 이상, Apple 실리콘
- macOS 26 SDK 가 든 Xcode 26 이상 또는 같은 버전의 명령줄 도구(`xcode-select --install`). Xcode 앱 없이 `swiftc` 만으로 빌드합니다.
- 앱 화면은 한국어로만 나옵니다.

## 빌드

리포 루트에서 실행합니다.

```sh
dock/build.sh            # dock/Snikt.app 을 만든다
open -g dock/Snikt.app
```

- 기본은 ad-hoc 서명입니다. 코드 서명 인증서로 서명하려면 환경 변수 `SNIKT_SIGN_ID` 에 인증서 이름을 지정합니다. 이름은 `security find-identity -v -p codesigning` 으로 봅니다.
- ad-hoc 으로 서명하면 다시 빌드할 때마다 macOS 가 다른 앱으로 보아 손쉬운 사용 같은 권한이 풀릴 수 있습니다. 같은 인증서로 계속 서명하면 권한이 유지됩니다.

## 설치

코드 서명 인증서가 있으면(키체인 접근의 인증서 지원으로 만든 자체 서명 인증서도 됩니다) 리포 루트에서 실행합니다.

```sh
SNIKT_SIGN_ID="인증서 이름" ./install.sh
open -g /Applications/Snikt.app    # 처음 설치했을 때
```

인증서가 없으면 빌드한 앱을 직접 복사합니다. 이미 쓰던 Snikt 가 있으면 먼저 종료하고 옛 앱을 지운 뒤 복사하세요.

```sh
dock/build.sh
ditto dock/Snikt.app /Applications/Snikt.app
open -g /Applications/Snikt.app
```

- `install.sh` 는 ad-hoc 서명 앱의 설치를 거절합니다. 이미 준 권한이 풀리는 것을 막기 위해서입니다.
- `install.sh` 는 기존 `/Applications/Snikt.app` 을 `~/Library/Application Support/Snikt/backup/apps`(`BACKUP_DIR` 로 변경 가능)에 zip 으로 백업한 뒤 교체합니다. 실행 중이었다면 끄고 새 앱을 다시 켭니다.
- Dock 이나 메뉴 막대에는 Snikt 아이콘이 없습니다. 설정과 종료는 막대를 **오른쪽 클릭**해서 합니다.
- `/Applications` 설치본은 기본적으로 로그인할 때 자동 시작하도록 등록합니다(`startAtLogin`).

## 원래 Dock 대체와 복구

### 복구 방법

가장 쉬운 방법은 막대를 오른쪽 클릭해 **원래 Dock 숨기기**를 끄는 것입니다. 앱을 쓸 수 없는 상태라면 리포 루트에서 복구 스크립트를 실행합니다.

```sh
dock/restore-dock.sh
```

스크립트는 저장해 둔 원래 값으로 되돌리고 `killall Dock` 으로 적용한 뒤 복구 파일을 지웁니다. 복구 파일이 없으면 아무것도 바꾸지 않고 알려 줍니다. `replaceSystemDock` 이 `true` 인 채로 Snikt 를 다시 켜면 원래 Dock 은 다시 숨겨집니다.

### 대체 모드가 하는 일

막대를 오른쪽 클릭해 **원래 Dock 숨기기**를 켜거나, `config.json` 에 `"replaceSystemDock": true` 를 넣고 **설정 다시 읽기**를 고르면 켜집니다.

1. 현재 `com.apple.dock` 의 `autohide`, `autohide-delay` 값(없던 키는 `null`)을 `~/Library/Application Support/Snikt/dock-restore.json` 에 먼저 저장합니다. 저장 파일이 이미 있으면 덮어쓰지 않습니다.
2. `autohide=true`, `autohide-delay=1000` 으로 쓰고 `killall Dock` 으로 적용합니다.
3. Snikt 막대가 화면 가장자리 끝까지 사용해 배치됩니다.

원래 Dock 은 아래 경우에 자동으로 복구됩니다(원래 없던 키는 삭제).

- **원래 Dock 숨기기**를 끌 때
- Snikt 를 정상 종료하거나 `SIGTERM`·`SIGINT` 로 종료할 때
- 비정상 종료 뒤 `replaceSystemDock` 이 꺼져 있거나 설정 파일이 깨진 상태로 Snikt 를 다시 켤 때

앱이 떠 있는 동안 **설정 다시 읽기**에서 설정 파일 오류가 나면 직전의 올바른 설정과 대체 상태를 그대로 유지하고 오류만 알립니다.

## 기능

### 막대와 배치

- 위치는 **아래쪽·위쪽·왼쪽·오른쪽** 중에서 고릅니다.
- 아이콘 크기(32~96), 유리 판 투명도(0~80%), 마우스를 올릴 때 확대를 조절합니다. 앱이 많아 막대가 넘치면 아이콘을 24pt 까지 줄입니다.
- 블록 종류는 고정 앱(`apps`), 고정하지 않은 실행 중 앱(`running`), AI 사용량(`usage`)입니다.
- 종료한 비고정 최근 앱(최대 3개), 최소화한 창(손쉬운 사용 권한 필요), 폴더 스택은 별도 유리 판으로 구분합니다.
- 아이콘에 마우스를 올리면 막대 안쪽 방향으로 유리 이름 풍선이 뜹니다.
- 실행 중 앱 아이콘 아래에는 **CPU·메모리 사용률**을 표시합니다. CPU 는 기기 전체 코어 대비 %, 메모리는 물리 메모리 대비 실제 사용량(`phys_footprint`) %입니다. 50% 이상은 주황, 80% 이상은 빨강입니다.
  - 표시 모양은 한 줄 숫자(`number`, 기본) · 미니 게이지(`gauge`, 정확한 %는 이름 풍선) · 게이지 + 호버 숫자(`hybrid`) 중에서 고릅니다.
  - 합산에는 번들 내 도우미, WebKit·열기/저장 창·훑어보기 같은 시스템 도우미, 그 앱이 띄운 프로세스(터미널에서 실행한 명령 포함)도 들어갑니다.

### 앱 실행과 편집

기본 Dock 처럼 막대에서 바로 고정 앱을 편집합니다. 변경은 `config.json` 에 즉시 저장되고 다른 설정 키는 유지됩니다. 설정 파일이 깨져 있으면 덮어쓰지 않습니다.

| 하고 싶은 일 | 방법 |
|---|---|
| 순서 바꾸기 | 고정 앱 아이콘을 끌어 옮깁니다. 앱 서랍은 맨 앞, 휴지통은 맨 끝에 고정됩니다. |
| 고정 추가 | `running` 블록의 아이콘이나 Finder 의 `.app` 을 앱 블록으로 끌어다 놓습니다. |
| 고정 해제 | 아이콘을 막대 반대쪽으로 60pt 이상 끌어내 놓습니다("삭제" 표시). 막대 근처에서 놓으면 취소됩니다. |
| 폴더 만들기 | 아이콘을 다른 아이콘의 **가운데 50%** 위에 놓거나 **옵션 ▸ 새 폴더에 넣기**를 고릅니다. |
| 폴더에서 빼기 | 펼친 판 밖으로 끌어내거나 **옵션 ▸ 폴더에서 빼기**를 고릅니다. |
| 앱으로 파일 열기 | 파일·폴더를 앱 아이콘에 끌어다 놓습니다. |
| 휴지통 | 끌어다 놓으면 휴지통으로 옮깁니다. 오른쪽 클릭하면 **열기**와 확인 창이 붙은 **휴지통 비우기…**가 나옵니다. |

- **폴더**: 타일은 설치된 앱 4개를 2×2 로 보여 주고, 누르면 5열 유리 판이 펼쳐집니다(화면 높이의 60%를 넘으면 스크롤). 펼친 판의 이름을 눌러 바꿀 수 있습니다. 앱이 1개 남으면 폴더가 풀리고 0개면 사라집니다. Finder 는 폴더에 넣거나 고정 해제할 수 없습니다.
- **실행 튐**: 꺼져 있던 앱을 실행하면 실행이 끝날 때까지(최소 1회, 최대 8초) 아이콘이 튑니다. "동작 줄이기" 설정 시에는 생략합니다.
- **오른쪽 클릭 메뉴**: 실행 중인 앱은 열린 창 목록(손쉬운 사용 권한 필요), **모든 윈도우 보기**, **가리기/보기**(`⌥` 기타 가리기), **종료**(`⌥` 강제 종료, Finder 제외)가 나오고, 꺼진 앱은 **열기**가 나옵니다. **옵션**에는 **Dock 에 유지**, **로그인 시 열기**, **Finder 에서 보기**, 폴더 항목이 있습니다.
- **보조키 클릭**: `⌘` 클릭은 Finder 에서 보기, `⌥` 클릭은 활성 앱 가리기(다른 앱이면 전환 후 이전 앱 가리기), `⌥⌘` 클릭은 전환 후 기타 앱 가리기입니다.

앱의 번들 ID 는 `mdls -name kMDItemCFBundleIdentifier /Applications/앱이름.app` 으로 볼 수 있습니다.

### 앱 서랍

고정 앱 판의 첫 칸에 있는 **앱 서랍** 버튼을 누르면 전체 화면 격자가 열립니다.

- **수집 대상**: `/Applications`, `/System/Applications`, `~/Applications` 와 그 바로 아래 하위 폴더의 `.app`. 같은 번들 ID 는 한 번만 표시합니다.
- **화면**: 유리 흐림 배경 위에 기본 7열 × 5행(작은 화면에서는 자동 축소)과 쪽 점이 나타납니다.
- **검색**: 열자마자 이름 일부를 입력하면 됩니다. `Return` 은 첫 결과를 실행합니다.
- **쪽 넘기기**: 두 손가락 스크롤, 마우스 휠, 빈 곳 끌기, 좌우 화살표 키, 쪽 점 클릭.
- **닫기**: `Esc`, 빈 곳 클릭, 앱 실행, **앱 서랍** 버튼 다시 누르기.
- **정리**: 아이콘을 끌어 순서를 바꾸거나(화면 좌우 끝에 대면 쪽 이동) 다른 아이콘 위에 놓아 폴더를 만듭니다. 오른쪽 클릭 **Dock 에 추가**로 막대에 고정합니다. 앱 파일은 삭제하지 않습니다.
- **저장**: 배치는 `~/Library/Application Support/Snikt/drawer.json` 에 따로 저장합니다. 새로 설치한 앱은 끝에 붙고, 깨진 파일은 덮어쓰지 않습니다.

### 폴더 스택

막대 빈 곳을 오른쪽 클릭해 **폴더 스택 추가 (다운로드 등)…**를 고르거나 설정 창에서 추가합니다.

- 정렬 기준(이름·수정일·추가일·종류)과 보기 방식(격자·목록)을 고를 수 있습니다. 펼친 창에는 최대 40개가 나옵니다.
- `~/Downloads` 스택은 다운로드 중에 가는 진행 막대를 보여 주고, 완료되면 아이콘이 한 번 튑니다("동작 줄이기" 시 생략). 읽기 권한이 없으면 조용히 끕니다.

### 위젯

음악 · 배터리 · 다음 일정 · 시계 4종을 막대 옆 별도 유리 판에 둘 수 있습니다. 처음에는 모두 꺼져 있습니다.

| 위젯 | 내용 |
|---|---|
| 음악 | 실행 중인 Music·Spotify 의 재생 정보와 재생 제어. 꺼진 앱은 자동 실행하지 않습니다. |
| 배터리 | 내장 배터리와 연결 기기의 잔량 |
| 다음 일정 | 캘린더의 다음 일정. 누르면 캘린더 앱을 엽니다. |
| 시계 | 시각과 날짜 |

남은 자리에 맞춰 작은 크기와 넓은 크기를 자동으로 고릅니다. 켜진 위젯이 `widgetsPerSet` 을 넘거나 자리가 모자라면 세트로 나누고, 끝의 점을 누르거나 스크롤해 넘깁니다. 꺼진 위젯은 타이머·감시·알림 구독을 돌리지 않습니다.

### 자동 가리기

**막대 자동 숨김**은 세 가지 방식 중에서 고릅니다.

| 방식 | 동작 |
|---|---|
| 항상 보임 (`never`, 기본) | 막대를 숨기지 않습니다. |
| 스마트 (`smart`) | 주 화면 현재 공간의 일반 앱 창이 막대 자리와 겹칠 때만 숨깁니다. |
| 항상 가림 (`always`) | 마우스가 벗어나면 숨기고, 화면 끝에 대면 나타납니다. |

숨은 상태에서 화면 가장자리 2pt 에 마우스를 대면 0.25초 동안 미끄러져 나타나고, 벗어나면 0.4초 뒤 0.3초 동안 들어갑니다. 메뉴나 팝업이 열려 있거나 끌기 중에는 숨기지 않습니다.

### 설정 창과 메뉴

- **설정…** 창: 모양·배치(크기, 투명도, 위치, 자동 숨김, CPU·메모리 표시, 확대), 위젯(켜기/끄기·순서·세트당 수), 폴더 스택, AI 사용량 에이전트 표시, 손쉬운 사용·로그인 시 자동 시작·원래 Dock 숨기기·설정 파일.
- **오른쪽 클릭 메뉴**: 크기, 투명도, 위치, 막대 자동 숨김, 확대, 위젯, 폴더 스택 추가, 로그인 시 자동 시작, 원래 Dock 숨기기, 설정…, 사용량 지금 갱신, 설정 파일 열기, 설정 다시 읽기, Snikt 종료.

## AI 사용량 조회

`usageCommand` 가 비어 있으면(기본값) Snikt 가 5분마다 로그인된 AI 도구의 남은 사용량을 조회합니다. 설치되지 않았거나 로그인 표시가 없는 공급자는 자동으로 숨깁니다. 단, `agy` 는 설치됐는데 로그인 표시가 없으면 로그인 안내가, Grok Build 가 아닌 다른 `grok` CLI 만 있으면 `다른 grok CLI 가 설치됨 — Grok Build 필요` 안내가 나옵니다.

| 공급자 | 기본 | 읽는 파일·키체인 | 실행하는 명령 | Snikt 가 직접 요청하는 주소 |
|---|---|---|---|---|
| Claude (`claude`) | **꺼짐** | `$CLAUDE_CONFIG_DIR/.credentials.json`(기본 `~/.claude`)의 OAuth 토큰. 없거나 만료됐으면 키체인 항목 `Claude Code-credentials` | `/usr/bin/security`(키체인) | `https://api.anthropic.com/api/oauth/usage` |
| Codex (`codex`) | 켜짐 | `$CODEX_HOME`(기본 `~/.codex`)의 `auth.json` 이 있는지, `sessions/**/*.jsonl` 최근 파일 끝부분의 한도(`token_count`) 줄 | 없음 | 없음 |
| Gemini (`gemini`) | 켜짐 | `~/.gemini/antigravity-cli/antigravity-oauth-token` 이나 키체인 항목 `gemini` 가 있는지(비밀 값은 읽지 않음) | `/usr/bin/security`, `agy -p /usage` | 없음(`agy` 가 직접 통신) |
| Grok (`grok`) | 켜짐 | `~/.grok/auth.json` 이 있는지(내용은 읽지 않음) | `grok usage --json` | 없음(`grok` 이 직접 통신) |

> [!WARNING]
> **Claude 직접 조회는 비공식입니다.** Anthropic 문서에 없는 주소에 이 Mac 의 Claude 로그인 토큰으로 요청하며, 언제든 막히거나 바뀔 수 있습니다. 설정 창 에이전트 목록에서 **Claude (비공식)** 을 고르고 경고를 확인한 뒤 켜거나 `claudeDirectUsageEnabled` 로 켭니다. 꺼져 있으면 자격 증명 파일과 키체인을 읽지 않고 요청도 보내지 않으며, Claude 는 `usageCommand` 결과에 있을 때만 막대에 나옵니다.
>
> 켜면 토큰은 위 주소로만 보내고, 토큰과 응답 본문을 파일·로그·화면에 남기지 않습니다. 처음 한 번 키체인 접근 허용 창이 뜰 수 있습니다. 거부하면 **사용량 지금 갱신**을 누르기 전까지 다시 묻지 않습니다.

`usageCommand` 를 설정하면 내장 조회를 끄고 해당 명령의 출력으로 덮어씁니다. 명령은 셸 없이 5분마다 실행하며 30초 안에 종료 코드 0 으로 끝나야 합니다.

- 블록을 클릭하면 초기화 시각, 공급자별 상태 안내, 마지막 갱신 시각이 나옵니다(오늘·30일 토큰 열은 값이 있을 때만 표시합니다).
- 블록이나 팝오버를 오른쪽 클릭하면 공급자별로 표시를 켜고 끌 수 있습니다(`hiddenProviders`). 전부 꺼도 "표시할 에이전트 없음" 안내가 남습니다.
- 공급자 아이콘은 `icons` 에 적은 파일, 설치된 앱 아이콘(`claude`, `codex`, `gemini`), 앱에 포함된 로고(`claude`·`codex`·`gemini`·`cursor`·`grok`), 첫 글자 배지 순으로 고릅니다.
- 값이 없으면 `—` 로 표시합니다. 갱신에 실패하면 최근 값(내장 조회는 15분 이내)을 유지하고 팝오버에 이유를 적습니다.

<details>
<summary><b>usageCommand 가 출력해야 하는 JSON 형식</b></summary>

표준 출력은 아래 형식의 JSON 배열입니다.

```json
[
  {
    "provider": "claude",
    "label": "Claude",
    "available": true,
    "session": {"leftPct": 72, "resetsAt": 1798443429000},
    "weekly": {"leftPct": 96, "resetsAt": 1798966800000},
    "tokens": {"today": 1200000, "last30d": 350000000}
  },
  {
    "provider": "cursor",
    "label": "Grok",
    "available": true,
    "session": null,
    "weekly": null,
    "billing": {"totalPercentUsed": 4.85, "cycleEnd": 1799113364000},
    "tokens": {"today": 50000, "last30d": 1200000}
  }
]
```

- `provider`, `label`, `available` 은 필수입니다. 나머지는 없거나 `null` 이어도 됩니다.
- `leftPct` 는 남은 비율(0~100), `resetsAt` 은 초기화 시각(epoch 밀리초)입니다.
- `session` 과 `weekly` 가 둘 다 없을 때 `billing.totalPercentUsed` 가 있으면 `100 − totalPercentUsed`(0~100 으로 자름)를 **한도**로 표시하고, 팝오버의 한도 초기화 시각은 `billing.cycleEnd`(epoch 밀리초)로 채웁니다.
- `note`(선택, 문자열)는 공급자에 한도 값이 없을 때 팝오버에 이유로 표시합니다.
- `available` 이 `false` 인 공급자는 직전 정상값이 있으면 최대 15분 동안 그 값을 보이고 없으면 숨기며, 한도 값 없이 오거나 빠진 공급자도 직전 정상값을 최대 15분 동안 유지합니다. 모르는 필드는 무시합니다.
- 형식이 틀린 항목은 빼고 팝오버에 "읽지 못한 항목 N개"로 알립니다. 쓸 항목이 하나도 없으면 갱신 실패입니다.

</details>

## 필요 권한

앱 실행·종료·고정 편집·폴더 스택·앱 서랍에는 추가 권한이 필요하지 않습니다.

AI 사용량 조회가 읽는 것은 [AI 사용량 조회](#ai-사용량-조회) 표에 따로 정리했습니다.

| 권한 | 언제 필요한가 |
|---|---|
| 손쉬운 사용 (선택) | 열린 창 목록, 최소화 창 표시·복귀, 원래 Dock 의 알림 배지 |
| 자동화 `System Events` (선택) | **옵션 ▸ 로그인 시 열기** |
| 자동화 `Finder` (선택) | `~/.Trash` 를 직접 읽을 수 없는 환경에서 **휴지통 비우기…**. 전체 디스크 접근 권한은 요구하지 않습니다. |
| 자동화 `Music`·`Spotify` (선택) | 음악 위젯을 켰을 때 |
| 캘린더 (선택) | 다음 일정 위젯을 켰을 때 |

- **손쉬운 사용**: 권한이 없으면 첫 실행 때 한 번만 시스템 요청 창을 띄우고, `defaults` 의 `io.github.lokihost.snikt` 도메인 `accessibilityPrompted` 에 기록해 되묻지 않습니다. 이후에는 설정 창의 **손쉬운 사용** 줄에 있는 **권한 허용…** 단추나 앱 아이콘 오른쪽 클릭 메뉴의 **열린 창 목록 (손쉬운 사용 권한 필요)**에서 시스템 설정을 열 수 있습니다. 권한이 없어도 나머지 기능은 동작합니다.
- **캘린더**: 거부하면 안내만 표시합니다. ad-hoc 서명 빌드는 다시 설치할 때마다 권한이 풀릴 수 있습니다.
- **배터리·시계 위젯**은 추가 권한이 필요하지 않습니다.
- **원래 Dock**: 기본 모드에서는 원래 Dock 의 위치·크기·자동 숨김 값을 읽기만 합니다.

> [!WARNING]
> `usageCommand` 에 적은 명령은 사용자 권한으로 그대로 실행됩니다. 믿을 수 있는 명령만 적으세요.

## 설정 키

설정 파일은 `~/Library/Application Support/Snikt/config.json` 입니다. 없으면 첫 실행 때 기본값으로 만듭니다. 파일을 직접 고친 뒤에는 **설정 다시 읽기**를 고르세요. 파일이 깨져 있으면 덮어쓰지 않고 설정 편집을 잠급니다.

| 키 | 기본값 | 뜻 |
|---|---|---|
| `blocks` | `apps`(Finder·Safari·시스템 설정), `running`, `usage` | 순서대로 놓을 블록(가로는 왼쪽→오른쪽, 세로는 위→아래) |
| `usageCommand` | `[]` | 비어 있으면 내장 조회를 사용합니다. 설정하면 내장 조회 대신 이 명령의 JSON 출력을 사용합니다(첫 값은 절대경로, 나머지는 인자) |
| `claudeDirectUsageEnabled` | `false` | Claude 사용량을 비공식 주소로 직접 조회. [AI 사용량 조회](#ai-사용량-조회) 참고 |
| `icons` | `{}` | 공급자(`provider` 값)별 아이콘 파일 |
| `replaceSystemDock` | `false` | 원래 Dock 을 숨기고 그 자리를 사용 |
| `startAtLogin` | `true` | 로그인할 때 자동 시작. `/Applications` 설치본에서만 적용하며, 시스템 설정에서 끈 항목은 다시 켜지 않습니다. |
| `hiddenProviders` | `[]` | 사용량에서 숨길 공급자 목록 |
| `appearance` | 아래 표 | 막대 모양과 동작 |
| `stacks` | `[]` | 폴더 스택 목록: `path`, `sortBy`(`name`·`dateModified`·`dateAdded`·`kind`), `viewMode`(`grid`·`list`) |
| `widgets` | 4종 모두 꺼짐 | 위젯(`music`·`battery`·`calendar`·`clock`)의 켜짐 여부와 순서 |
| `widgetsPerSet` | `"2"` | 한 세트의 최대 위젯 수: `"auto"`(자리가 모자랄 때만 분할)·`"1"`·`"2"`·`"3"` |

`appearance` 안의 키:

| 키 | 기본값 | 뜻 |
|---|---|---|
| `iconSize` | `44` | 32~96 |
| `opacity` | `1.0` | 유리 판 불투명도 0.2~1.0. 메뉴의 "투명도" 0~80%에 해당하며 아이콘·글자는 항상 불투명합니다. |
| `position` | `"bottom"` | `bottom`·`top`·`left`·`right`. 다른 값은 오류입니다. |
| `hideMode` | `"never"` | `never`·`smart`·`always`. 없으면 옛 `autoHide` 값(`true`=`always`)을 따릅니다. |
| `magnification` | `false` | 마우스를 올릴 때 확대 |

범위를 벗어난 숫자는 가까운 끝값으로 맞춥니다.

CPU·메모리 표시 방식은 설정 파일이 아니라 `defaults` 에 저장합니다. 설정 창에서 바꾸거나, 아래 명령 뒤 **설정 다시 읽기**를 고릅니다.

```sh
defaults write io.github.lokihost.snikt resourceStyle number   # number | gauge | hybrid
```

<details>
<summary><b>config.json 예시</b></summary>

```json
{
  "blocks": [
    {"type": "apps", "apps": ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", {"folder": "도구", "apps": ["com.apple.dt.Xcode", "com.apple.ActivityMonitor"]}]},
    {"type": "running"},
    {"type": "usage"}
  ],
  "usageCommand": ["/usr/local/bin/my-usage", "--json"],
  "claudeDirectUsageEnabled": false,
  "icons": {"cursor": "~/Pictures/my-icon.png"},
  "replaceSystemDock": false,
  "startAtLogin": true,
  "hiddenProviders": [],
  "appearance": {"iconSize": 44, "opacity": 1.0, "position": "bottom", "hideMode": "never", "magnification": false},
  "stacks": [{"path": "~/Downloads", "sortBy": "dateAdded", "viewMode": "grid"}],
  "widgets": [
    {"type": "music", "enabled": false},
    {"type": "battery", "enabled": false},
    {"type": "calendar", "enabled": false},
    {"type": "clock", "enabled": false}
  ],
  "widgetsPerSet": "2"
}
```

`usageCommand` 의 경로는 예시입니다. 직접 만든 명령의 절대경로를 적으세요.

</details>

<details>
<summary><b>blocks 작성 규칙</b></summary>

- `apps`: 고정 앱과 앱 폴더를 담는 판 하나입니다. 번들 ID 문자열과 `{"folder": "이름", "apps": ["번들ID", ...]}` 객체를 섞어 적습니다. 이름표가 필요하면 `title` 을 적습니다. 폴더 안 폴더는 허용하지 않습니다. 설치되지 않은 앱은 건너뜁니다.
- `running`: `apps` 블록(폴더 포함)에 없는 실행 중 앱. 하나만 그립니다.
- `usage`: AI 사용량. 하나만 그립니다.
- `apps` 블록이 둘 이상이거나 옛 `{"type": "trash"}` 블록이 있으면, 원본을 `~/Library/Application Support/Snikt/backup/` 에 백업한 뒤 첫 `apps` 블록 하나로 합칩니다.

</details>

## 알려진 한계

- 대체 모드를 켜도 창 영역을 예약하지 못하므로, 최대화하거나 가장자리까지 내려온 창은 막대 밑으로 들어갑니다.
- 주 화면에만 뜹니다.
- 앱이 아주 많으면 아이콘이 24pt 까지 줄고, 그래도 넘치면 양끝이 잘립니다.
- 다른 앱의 주의 요청(`requestUserAttention`)은 공개 macOS API 가 없어 감지하지 않습니다.
- 알림 배지·열린 창 목록·최소화 창 복귀는 손쉬운 사용 권한이 있어야 합니다. 없으면 조용히 생략합니다.
- 시스템 도우미·WebKit 의 CPU·메모리 합산에는 macOS 비공개 함수(`responsibility_get_pid_responsible_for_pid`)를 런타임에 조회해 씁니다. 함수가 없으면 일부 도우미 몫이 빠질 수 있습니다.
- 사용량·위젯 블록은 마우스로 끌어 옮길 수 없습니다. 위젯 순서는 오른쪽 클릭 메뉴나 설정 창에서 바꿉니다.
- 창이 모두 최소화된 앱을 누르면 다시 열기 이벤트를 보냅니다. 앱이 이 이벤트에서 창을 복원하지 않으면 macOS 기본 동작을 따릅니다.
- 내장 AI 사용량 조회는 남은 한도와 초기화 시각만 표시하며, 오늘·30일 토큰 수와 비용은 표시하지 않습니다.
- 내장 조회에서 `agy -p /usage` 는 실행할 때 사용자의 agy MCP 서버를 함께 띄울 수 있습니다(5분 주기).
- 내장 조회의 Codex 한도는 로컬 세션 파일에서 읽으므로 마지막으로 Codex 를 사용한 시점의 값입니다.
- `SIGKILL`(`kill -9`)이나 전원 차단으로 끝나면 Dock 복구가 실행되지 않습니다. [복구 방법](#복구-방법)을 참고하세요.

## 제거

1. 막대를 오른쪽 클릭해 **원래 Dock 숨기기**와 **로그인 시 자동 시작**을 끄고 **Snikt 종료**를 고릅니다.
2. 앱을 지웁니다.

   ```sh
   rm -r /Applications/Snikt.app
   ```

3. 설정·배치·백업까지 지우려면 아래도 실행합니다. 되돌릴 수 없습니다.

   ```sh
   rm -r ~/Library/Application\ Support/Snikt
   defaults delete io.github.lokihost.snikt
   tccutil reset All io.github.lokihost.snikt    # 이 앱에 준 권한 초기화
   ```

원래 Dock 이 계속 숨어 있으면 설정을 지우기 전에 [복구 스크립트](#복구-방법)를 실행하세요.

## 기여·보안·변경 기록

- 빌드·시험 방법과 변경 제안: [CONTRIBUTING.md](CONTRIBUTING.md)
- 취약점 신고: [SECURITY.md](SECURITY.md)
- 변경 기록: [CHANGELOG.md](CHANGELOG.md)

## 라이선스

[MIT](LICENSE). 앱에 든 다른 회사 로고의 출처와 라이선스는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
