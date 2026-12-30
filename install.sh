#!/bin/bash
# Snikt 를 빌드해 /Applications 에 설치·교체한다: install.sh
#   DEST=<폴더>        설치할 곳(기본 /Applications). 지정하면 실행 중인 앱을 끄지도 켜지도 않는다(시험용).
#   BACKUP_DIR=<폴더>  교체 전 앱을 zip 으로 보관할 곳(기본 ~/.baton/backup/apps).
set -euo pipefail
cd "$(dirname "$0")"

[ $# -eq 0 ] || { echo "사용법: $0" >&2; exit 2; }
# 실행 파일과 옛 앱 이름은 DockLab 그대로다.
name=Snikt exec_name=DockLab legacy_name=DockLab built=dock/Snikt.app

manage=1; [ -z "${DEST:-}" ] || manage=
dest=${DEST:-/Applications}
backup_dir=${BACKUP_DIR:-$HOME/.baton/backup/apps}
target=$dest/$name.app
new=$dest/.$name.app.new
old=$dest/.$name.app.old
backup= part= stage= pids= from= swapping= swapped= legacy= last_backup=

die() { echo "설치 실패($name): $*" >&2; exit 1; }
plist() { /usr/bin/plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }
backup_existing() {
    local src=$1 label=$2 old_version zip
    mkdir -p "$backup_dir"
    old_version=$(plist "$src" CFBundleShortVersionString 2>/dev/null) || old_version=unknown
    zip=$backup_dir/$label-$old_version-$(date +%Y%m%d-%H%M%S).zip
    part=$zip.part
    ditto -c -k --keepParent "$src" "$part"
    mv "$part" "$zip"
    part=
    echo "백업: $zip"
    if [ "$(codesign -dr - "$src" 2>/dev/null)" != "$(codesign -dr - "$new" 2>/dev/null)" ]; then
        echo "경고: 기존 앱과 서명이 달라 손쉬운 사용 허가를 다시 켜야 할 수 있습니다" >&2
    fi
    last_backup=$zip
}

# 번들 ID 로 실행 중인 앱의 PID 를 찍는다. 첫째 인자가 quit 이면 정상 종료도 요청한다.
# 조회 실패와 "실행 중 아님"은 출력이 똑같이 비므로 부르는 쪽이 종료 코드를 꼭 확인한다.
running() {
    osascript -l JavaScript -e '
        ObjC.import("AppKit");
        function run(argv) {
            const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]);
            const pids = [];
            for (let i = 0; i < apps.count; i++) {
                const app = apps.objectAtIndex(i);
                pids.push(app.processIdentifier);
                if (argv[1] === "quit") app.terminate;
            }
            return pids.join("\n");
        }' "$bundle_id" "${1:-}"
}

# 처음에 켜져 있던 프로세스가 하나라도 살아 있는가
alive() {
    local pid
    for pid in $pids; do kill -0 "$pid" 2>/dev/null && return 0; done
    return 1
}

# 앱이 모두 끝날 때까지 최대 $1 초 기다린다. 시간 초과면 1, 조회 실패면 2.
wait_quit() {
    local i now
    for ((i = 0; i < $1; i++)); do
        now=$(running) || return 2
        [ -n "$now" ] || alive || return 0
        sleep 1
    done
    return 1
}

# Snikt(구 DockLab) 은 정상 종료·SIGTERM 때 원래 Dock 을 되돌린다. SIGKILL 은 그 복구를 건너뛰므로 쓰지 않는다.
quit_app() {
    local pid now status=0
    running quit >/dev/null || return 1
    wait_quit 20 || status=$?
    [ "$status" -eq 1 ] || return "$status"
    now=$(running) || return 1
    for pid in $now; do
        case "$(ps -p "$pid" -o comm=)" in
            */"$name.app/Contents/MacOS/$exec_name") kill -TERM "$pid" || true ;;
            */"$legacy_name.app/Contents/MacOS/$exec_name") kill -TERM "$pid" || true ;;
        esac
    done
    wait_quit 45
}

cleanup() {
    local status=$? i
    trap '' INT TERM HUP  # 되돌리는 중에 또 끊기면 앱이 사라질 수 있다
    trap - EXIT
    set +e
    if [ -n "$swapping" ]; then
        if [ -d "$old" ]; then
            rm -rf "$target"
            if mv "$old" "$target"; then echo "기존 앱을 되돌렸습니다: $target" >&2
            else echo "기존 앱을 제자리로 옮기지 못했습니다: $old" >&2; fi
        fi
        if [ ! -d "$target" ] && [ -n "$backup" ]; then
            if ditto -x -k "$backup" "$dest"; then echo "백업에서 되돌렸습니다: $target" >&2
            else echo "복원하지 못했습니다. 백업에서 직접 푸세요: $backup" >&2; fi
        fi
    fi
    # 교체 전에 켜져 있던 앱을 이미 껐다면 원래 자리에서 다시 켠다. 끝나는 중이면 잠시 기다린다.
    if [ -n "$from" ]; then
        for ((i = 0; i < 10; i++)); do alive || break; sleep 1; done
        alive || open -g "$from" || echo "앱을 다시 켜지 못했습니다: $from" >&2
    fi
    rm -rf "$new"
    [ -z "$swapped" ] || rm -rf "$old"
    [ -z "$part" ] || rm -f "$part"
    [ -z "$stage" ] || rm -rf "$stage"
    exit "$status"
}

[ -d "$dest" ] && [ -w "$dest" ] || die "$dest 에 쓸 수 없습니다"
[ ! -e "$old" ] || die "이전 설치가 중간에 끊겼습니다. $old 를 확인하세요"

trap cleanup EXIT
trap 'trap "" INT TERM HUP; exit 130' INT TERM HUP

# 작업 폴더의 앱이 켜져 있을 수 있으므로 끄기 전에는 건드리지 않고 임시 폴더에 빌드한다.
stage=$(mktemp -d)
app=$stage/$name.app
APP_OUT=$app dock/build.sh
bundle_id=$(plist "$app" CFBundleIdentifier)
version=$(plist "$app" CFBundleShortVersionString)
signature=$(codesign -dv "$app" 2>&1) || die "서명을 읽지 못했습니다"
case "$signature" in
    *Signature=adhoc*) die "ad-hoc 서명입니다. 설치하면 이미 준 허가가 풀리므로 거절합니다" ;;
esac

rm -rf "$new"
ditto "$app" "$new"
codesign --verify --strict "$new" || die "복사본의 서명이 깨졌습니다"

if [ -d "$dest/$legacy_name.app" ]; then
    if [ "$(plist "$dest/$legacy_name.app" CFBundleIdentifier 2>/dev/null || true)" = "$bundle_id" ]; then
        legacy=$dest/$legacy_name.app
    fi
fi

if [ -d "$target" ]; then
    backup_existing "$target" "$name"
    backup=$last_backup
fi
if [ -n "$legacy" ]; then
    backup_existing "$legacy" "$legacy_name"
fi

if [ -n "$manage" ]; then
    pids=$(running) || die "앱이 켜져 있는지 확인하지 못했습니다"
    if [ -n "$pids" ]; then
        from=$(ps -p "${pids%%$'\n'*}" -o comm=) || die "실행 중인 앱의 위치를 확인하지 못했습니다"
        from=${from%/Contents/MacOS/*}
        quit_app || die "실행 중인 앱이 끝난 것을 확인하지 못했습니다"
    fi
fi

swapping=1
[ ! -d "$target" ] || mv "$target" "$old"
mv "$new" "$target"
swapped=1 swapping=
relaunch=$from from=  # 여기부터는 새 앱이 제자리에 있으므로 되돌리지 않는다
rm -rf "$old" || echo "경고: 기존 임시 앱을 지우지 못했습니다(직접 삭제하세요): $old" >&2
if [ -n "$legacy" ]; then
    rm -rf "$legacy" || echo "경고: 옛 앱을 지우지 못했습니다(직접 삭제하세요): $legacy" >&2
fi
[ -z "$manage" ] || rm -rf "$built"  # Spotlight 에 두 벌 뜨지 않게
echo "설치: $target ($version)"

if [ -n "$relaunch" ]; then
    open -g "$target" || die "교체는 끝났지만 앱을 켜지 못했습니다"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        now=$(running) || die "교체는 끝났지만 앱이 켜졌는지 확인하지 못했습니다"
        [ -z "$now" ] || { echo "다시 켬: $target"; exit 0; }
        sleep 1
    done
    die "교체는 끝났지만 앱이 켜지지 않습니다"
fi
