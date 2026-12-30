#!/bin/bash
# install.sh 의 교체·백업·거절·복원·종료·재실행을 가짜 앱으로 검사한다. 실제 Snikt·DockLab 과 /Applications 는 건드리지 않는다.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(cd "$(mktemp -d)" && pwd -P)
pids() { /usr/bin/pgrep -f "^$tmp/$1/${2:-apps}/(Snikt|DockLab)\.app/" || true; }
finish() {
    local p
    for p in $(/usr/bin/pgrep -f "^$tmp/[a-z_]*/(apps|dock)/(Snikt|DockLab)\.app/" || true); do kill -TERM "$p" || true; done
    rm -rf "$tmp"
}
trap finish EXIT

cat > "$tmp/main.swift" <<'S'
import AppKit
final class D: NSObject, NSApplicationDelegate {
    // STUBBORN 이면 정상 종료를 거절해 SIGTERM 경로를 타게 한다.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        Bundle.main.object(forInfoDictionaryKey: "Stubborn") as? Bool == true ? .terminateCancel : .terminateNow
    }
}
let d = D()
NSApplication.shared.delegate = d
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
S
swiftc "$tmp/main.swift" -o "$tmp/fake"

# 경우마다 따로 된 번들 ID 의 가짜 저장소를 만든다.
setup() {
    local d=$tmp/$1
    mkdir -p "$d/dock" "$d/apps" "$d/bin"
    # manage=1 고정: DEST 를 주고도 종료·재실행 경로를 시험한다.
    sed 's/|| manage=$/|| manage=1/' install.sh > "$d/install.sh"
    grep -q 'manage=1$' "$d/install.sh"
    chmod +x "$d/install.sh"
    echo 1 > "$d/dock/VERSION"
    cat > "$d/dock/build.sh" <<B
#!/bin/sh
set -eu
cd "\$(dirname "\$0")"
app=\${APP_OUT:-Snikt.app}
rm -rf "\$app"; mkdir -p "\$app/Contents/MacOS"
cp "$tmp/fake" "\$app/Contents/MacOS/DockLab"
cat > "\$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>lab.installtest.$1.$$</string>
<key>CFBundleName</key><string>Snikt</string>
<key>CFBundleDisplayName</key><string>Snikt</string>
<key>CFBundleExecutable</key><string>DockLab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>\$(cat VERSION)</string>
<key>Stubborn</key><$2/>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign "\${SIGN_ID:-Baton Local Signing}" "\$app"
B
    chmod +x "$d/dock/build.sh"
}
# shim <경우> <명령>: 그 경우의 설치에서만 쓰는 가짜 명령을 표준 입력으로 만든다.
shim() { { echo "#!/bin/bash"; cat; } > "$tmp/$1/bin/$2"; chmod +x "$tmp/$1/bin/$2"; }
run() { PATH=$tmp/$1/bin:$PATH DEST=$tmp/$1/apps BACKUP_DIR=$tmp/$1/bk "$tmp/$1/install.sh"; }
ver() { plutil -extract CFBundleShortVersionString raw -o - "$tmp/$1/apps/${2:-Snikt.app}/Contents/Info.plist"; }
dr() { codesign -dr - "$tmp/$1/apps/${2:-Snikt.app}" 2>/dev/null; }
wait_up() { for _ in $(seq 20); do [ -z "$(pids "$1")" ] || return 0; sleep 0.5; done; return 1; }
clean() { [ "$(ls -A "$tmp/$1/apps")" = "${2-Snikt.app}" ] || fail "$1" "임시 파일이 남았다: $(ls -A "$tmp/$1/apps")"; }
fail() { echo "실패[$1]: $2" >&2; exit 1; }
make_legacy() {
    local app=$tmp/$1/apps/DockLab.app
    rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
    cp "$tmp/fake" "$app/Contents/MacOS/DockLab"
    cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>DockLab</string>
<key>CFBundleExecutable</key><string>DockLab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$3</string>
<key>Stubborn</key><$4/>
<key>LSUIElement</key><true/>
</dict></plist>
P
    codesign --force --sign "${SIGN_ID:-Baton Local Signing}" "$app"
}

basic() {
    setup basic false; run basic
    [ -z "$(pids basic)" ] || fail basic "꺼져 있던 앱을 켰다"
    [ ! -e "$tmp/basic/dock/Snikt.app" ] || fail basic "빌드 산출물이 남았다"
    local before; before=$(dr basic)
    echo 2 > "$tmp/basic/dock/VERSION"; run basic
    [ "$(ver basic)" = 2 ] || fail basic "교체되지 않았다"
    [ -n "$before" ] && [ "$before" = "$(dr basic)" ] || fail basic "재설치 뒤 서명이 달라졌다"
    mkdir "$tmp/basic/unzip"; ditto -x -k "$tmp"/basic/bk/Snikt-1-*.zip "$tmp/basic/unzip"
    codesign --verify --strict "$tmp/basic/unzip/Snikt.app" || fail basic "백업이 온전하지 않다"
    echo 3 > "$tmp/basic/dock/VERSION"
    if SIGN_ID=- run basic; then fail basic "ad-hoc 을 설치했다"; fi
    [ "$(ver basic)" = 2 ] || fail basic "거절했는데 앱이 바뀌었다"
    clean basic
}
restart() {
    setup "$1" "$2"; run "$1"; open -g "$tmp/$1/apps/Snikt.app"; wait_up "$1" || fail "$1" "가짜 앱이 안 켜졌다"
    local was; was=$(pids "$1")
    echo 2 > "$tmp/$1/dock/VERSION"; run "$1"
    [ "$(ver "$1")" = 2 ] && wait_up "$1" && [ "$(pids "$1")" != "$was" ] || fail "$1" "새 버전으로 다시 켜지지 않았다"
}
# 버전 1 을 설치해 켜 두고 버전 2 를 준비한다.
started() {
    setup "$1" false; run "$1"; open -g "$tmp/$1/apps/Snikt.app"; wait_up "$1" || fail "$1" "가짜 앱이 안 켜졌다"
    echo 2 > "$tmp/$1/dock/VERSION"
}
# 설치가 실패하고, 버전 1 이 온전히 남아 있고, 임시 파일이 없어야 한다.
refused() {
    if run "$1"; then fail "$1" "실패를 성공으로 알렸다"; fi
    [ "$(ver "$1")" = 1 ] || fail "$1" "기존 앱이 남아 있지 않다"
    clean "$1"
}
rollback() {  # 새 앱을 놓는 mv 가 실패
    started rollback
    shim rollback mv <<<'case "$1" in *.app.new) exit 1 ;; esac; exec /bin/mv "$@"'
    refused rollback
    wait_up rollback || fail rollback "켜져 있던 앱이 다시 켜지지 않았다"
}
frombackup() {  # 기존 앱을 되돌리는 mv 까지 실패하면 백업에서 푼다
    setup frombackup false; run frombackup; echo 2 > "$tmp/frombackup/dock/VERSION"
    shim frombackup mv <<<'case "$1" in *.app.new|*.app.old) exit 1 ;; esac; exec /bin/mv "$@"'
    if run frombackup; then fail frombackup "실패를 성공으로 알렸다"; fi
    [ "$(ver frombackup)" = 1 ] || fail frombackup "백업에서 복원되지 않았다"
    codesign --verify --strict "$tmp/frombackup/apps/Snikt.app" || fail frombackup "복원된 앱이 깨졌다"
}
signals() {  # 교체 중에 끊기고, 되돌리는 중에 또 끊긴다
    setup signals false; run signals; echo 2 > "$tmp/signals/dock/VERSION"
    shim signals mv <<<'case "$1" in *.app.new) kill -TERM $PPID; exit 1 ;; esac; exec /bin/mv "$@"'
    shim signals rm <<<'/bin/rm "$@"; case "$2" in */apps/Snikt.app) kill -TERM $PPID ;; esac'
    refused signals
}
badcopy() {  # 복사본 서명 검증 실패
    setup badcopy false
    shim badcopy codesign <<<'[ "$1" != --verify ] || exit 1; exec /usr/bin/codesign "$@"'
    if run badcopy; then fail badcopy "깨진 복사본을 설치했다"; fi
    clean badcopy ""
}
badzip() {  # 백업이 쓰다 말고 실패
    setup badzip false; run badzip; echo 2 > "$tmp/badzip/dock/VERSION"
    shim badzip ditto <<<'[ "$1" != -c ] || { echo x > "${!#}"; exit 1; }; exec /usr/bin/ditto "$@"'
    refused badzip
    [ -z "$(ls -A "$tmp/badzip/bk")" ] || fail badzip "깨진 백업이 남았다"
}
leftover() {  # 이전 설치가 끊긴 흔적이 있으면 건드리지 않는다
    setup leftover false; run leftover; echo 2 > "$tmp/leftover/dock/VERSION"
    mkdir "$tmp/leftover/apps/.Snikt.app.old"
    if run leftover; then fail leftover "끊긴 설치 위에 설치했다"; fi
    [ -d "$tmp/leftover/apps/.Snikt.app.old" ] && [ "$(ver leftover)" = 1 ] || fail leftover "남은 앱을 건드렸다"
}
blind() {  # 실행 여부 조회가 처음부터 실패: 앱을 켜 둔 채 교체하지 않는다
    started blind
    local was; was=$(pids blind)
    shim blind osascript <<<'exit 1'
    refused blind
    [ "$(pids blind)" = "$was" ] || fail blind "켜져 있던 앱이 바뀌었다"
}
blindquit() {  # 종료를 요청한 뒤 조회가 실패: 끝난 것으로 치지 않는다
    started blindquit
    shim blindquit osascript <<<'[ ! -e "$0.quit" ] || exit 1; case " $* " in *" quit "*) touch "$0.quit" ;; esac; exec /usr/bin/osascript "$@"'
    refused blindquit
    wait_up blindquit || fail blindquit "켜져 있던 앱이 다시 켜지지 않았다"
}
noopen() {  # 새 앱이 안 켜짐: 새 앱은 두고, 한 번만 시도하고 실패로 알린다
    started noopen
    shim noopen open <<<'echo x >> "$0.log"; exit 1'
    if run noopen; then fail noopen "안 켜졌는데 성공으로 알렸다"; fi
    [ "$(ver noopen)" = 2 ] || fail noopen "교체된 앱이 없다"
    [ "$(wc -l < "$tmp/noopen/bin/open.log" | tr -d ' ')" = 1 ] || fail noopen "켜기를 되풀이했다"
    clean noopen
}
badplist() {  # 기존 앱의 Info.plist 가 깨져 있어도 교체한다
    setup badplist false; run badplist; echo 2 > "$tmp/badplist/dock/VERSION"
    echo broken > "$tmp/badplist/apps/Snikt.app/Contents/Info.plist"
    run badplist
    [ "$(ver badplist)" = 2 ] || fail badplist "교체되지 않았다"
    ls "$tmp"/badplist/bk/Snikt-unknown-*.zip >/dev/null || fail badplist "백업이 없다"
}
workcopy() {  # 작업 폴더의 앱을 켜 둔 첫 설치
    setup workcopy false; "$tmp/workcopy/dock/build.sh"
    open -g "$tmp/workcopy/dock/Snikt.app"
    for _ in $(seq 20); do [ -z "$(pids workcopy dock)" ] || break; sleep 0.5; done
    local was; was=$(pids workcopy dock); [ -n "$was" ] || fail workcopy "가짜 앱이 안 켜졌다"
    local exe=$tmp/workcopy/dock/Snikt.app/Contents/MacOS/DockLab inode; inode=$(stat -f %i "$exe")
    if SIGN_ID=- run workcopy; then fail workcopy "ad-hoc 을 설치했다"; fi
    [ "$(pids workcopy dock)" = "$was" ] && [ "$(stat -f %i "$exe" 2>/dev/null)" = "$inode" ] || fail workcopy "거절했는데 켜져 있는 앱을 건드렸다"
    run workcopy
    wait_up workcopy && [ -z "$(pids workcopy dock)" ] || fail workcopy "설치된 앱으로 바뀌지 않았다"
    [ ! -e "$tmp/workcopy/dock/Snikt.app" ] || fail workcopy "작업 폴더에 앱이 남았다"
}
legacy_migrate() {  # 옛 DockLab.app(같은 번들 ID)만 있음 → 백업 후 Snikt.app 만 남고 재실행
    setup legacy_migrate false
    make_legacy legacy_migrate "lab.installtest.legacy_migrate.$$" 1 true
    open -g "$tmp/legacy_migrate/apps/DockLab.app"; wait_up legacy_migrate || fail legacy_migrate "옛 앱이 안 켜졌다"
    local was; was=$(pids legacy_migrate)
    echo 2 > "$tmp/legacy_migrate/dock/VERSION"; run legacy_migrate
    [ "$(ver legacy_migrate)" = 2 ] || fail legacy_migrate "새 앱이 설치되지 않았다"
    [ ! -e "$tmp/legacy_migrate/apps/DockLab.app" ] || fail legacy_migrate "옛 앱이 남아 있다"
    wait_up legacy_migrate && [ "$(pids legacy_migrate)" != "$was" ] || fail legacy_migrate "새 앱으로 다시 켜지지 않았다"
    mkdir "$tmp/legacy_migrate/unzip"; ditto -x -k "$tmp"/legacy_migrate/bk/DockLab-1-*.zip "$tmp/legacy_migrate/unzip"
    codesign --verify --strict "$tmp/legacy_migrate/unzip/DockLab.app" || fail legacy_migrate "옛 앱 백업이 온전하지 않다"
    clean legacy_migrate
}
legacy_fail() {  # 옛 DockLab.app 교체 전 실패 → 옛 앱 그대로 남고 켜져 있었으면 다시 켬
    setup legacy_fail false
    make_legacy legacy_fail "lab.installtest.legacy_fail.$$" 1 false
    open -g "$tmp/legacy_fail/apps/DockLab.app"; wait_up legacy_fail || fail legacy_fail "옛 앱이 안 켜졌다"
    echo 2 > "$tmp/legacy_fail/dock/VERSION"
    shim legacy_fail mv <<<'case "$1" in *.app.new) exit 1 ;; esac; exec /bin/mv "$@"'
    if run legacy_fail; then fail legacy_fail "실패를 성공으로 알렸다"; fi
    [ "$(ver legacy_fail DockLab.app)" = 1 ] || fail legacy_fail "옛 앱이 남아 있지 않다"
    [ ! -e "$tmp/legacy_fail/apps/Snikt.app" ] || fail legacy_fail "새 앱이 남았다"
    wait_up legacy_fail || fail legacy_fail "옛 앱이 다시 켜지지 않았다"
    clean legacy_fail DockLab.app
}
legacy_other() {  # 번들 ID 가 다른 DockLab.app 은 건드리지 않는다
    setup legacy_other false
    make_legacy legacy_other "com.other.docklab.$$" 9 false
    echo 2 > "$tmp/legacy_other/dock/VERSION"; run legacy_other
    [ "$(ver legacy_other)" = 2 ] || fail legacy_other "새 앱이 설치되지 않았다"
    [ "$(ver legacy_other DockLab.app)" = 9 ] || fail legacy_other "다른 번들 ID 의 DockLab.app 이 바뀌었다"
    [ ! -d "$tmp/legacy_other/bk" ] || [ -z "$(ls -A "$tmp/legacy_other/bk")" ] || fail legacy_other "다른 번들 ID 의 앱을 백업했다"
}
legacy_rmfail() {  # 새 앱 배치 뒤 옛 앱 삭제만 실패해도 경고 후 새 앱을 켜고 종료 코드 0
    setup legacy_rmfail false
    make_legacy legacy_rmfail "lab.installtest.legacy_rmfail.$$" 1 false
    open -g "$tmp/legacy_rmfail/apps/DockLab.app"; wait_up legacy_rmfail || fail legacy_rmfail "옛 앱이 안 켜졌다"
    local was; was=$(pids legacy_rmfail)
    echo 2 > "$tmp/legacy_rmfail/dock/VERSION"
    shim legacy_rmfail rm <<<'case "$2" in */apps/DockLab.app) exit 1 ;; esac; exec /bin/rm "$@"'
    run legacy_rmfail 2>"$tmp/legacy_rmfail/err" || fail legacy_rmfail "옛 앱 삭제 실패로 설치가 비정상 종료했다"
    [ "$(ver legacy_rmfail)" = 2 ] || fail legacy_rmfail "새 앱이 설치되지 않았다"
    [ -d "$tmp/legacy_rmfail/apps/DockLab.app" ] || fail legacy_rmfail "삭제 실패 시뮬레이션이 동작하지 않았다"
    grep -qF "$tmp/legacy_rmfail/apps/DockLab.app" "$tmp/legacy_rmfail/err" || fail legacy_rmfail "경고에 남은 경로가 없다"
    local now; now=$(/usr/bin/pgrep -f "^$tmp/legacy_rmfail/apps/Snikt\.app/" || true)
    [ -n "$now" ] && [ "$now" != "$was" ] || fail legacy_rmfail "새 앱이 다시 켜지지 않았다"
}
legacy_both() {  # Snikt.app 과 같은 번들 ID 의 DockLab.app 이 둘 다 있음 → 둘 다 백업, Snikt 만 남음
    setup legacy_both false; run legacy_both
    make_legacy legacy_both "lab.installtest.legacy_both.$$" 1 false
    echo 2 > "$tmp/legacy_both/dock/VERSION"; run legacy_both
    [ "$(ver legacy_both)" = 2 ] || fail legacy_both "새 앱이 교체되지 않았다"
    [ ! -e "$tmp/legacy_both/apps/DockLab.app" ] || fail legacy_both "옛 앱이 남아 있다"
    ls "$tmp"/legacy_both/bk/Snikt-1-*.zip >/dev/null || fail legacy_both "Snikt 백업이 없다"
    ls "$tmp"/legacy_both/bk/DockLab-1-*.zip >/dev/null || fail legacy_both "DockLab 백업이 없다"
    clean legacy_both
}

jobs_=()
basic & jobs_+=($!)
restart quit false & jobs_+=($!)
restart stubborn true & jobs_+=($!)
for c in rollback frombackup signals badcopy badzip leftover blind blindquit noopen badplist workcopy legacy_migrate legacy_fail legacy_other legacy_rmfail legacy_both; do $c & jobs_+=($!); done
ok=1
for j in "${jobs_[@]}"; do wait "$j" || ok=; done
[ -n "$ok" ] || exit 1
echo "install.sh 검사 통과: 설치·교체·백업·서명 유지·ad-hoc 거절·정상 종료·SIGTERM·재실행·복원·실패와 중단 뒤처리·조회 실패·작업 폴더 앱 보호·옛 DockLab 전환"
