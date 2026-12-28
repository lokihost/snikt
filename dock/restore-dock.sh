#!/bin/sh
set -eu

support_dir="${DOCKLAB_SUPPORT_DIR:-$HOME/Library/Application Support/DockLab}"
restore_file="$support_dir/dock-restore.json"

if [ ! -f "$restore_file" ]; then
    echo "복구할 파일이 없습니다: $restore_file"
    exit 0
fi

parsed=$(/usr/bin/osascript -l JavaScript -e '
ObjC.import("Foundation");
function run(argv) {
  const s = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);
  if (!s) throw new Error("read failed");
  const d = JSON.parse(ObjC.unwrap(s));
  if (typeof d !== "object" || d === null || Array.isArray(d)) throw new Error("not object");
  const autohide = d["autohide"];
  const delay = d["autohide-delay"];
  const a = (autohide === undefined || autohide === null) ? "DELETE"
    : (typeof autohide === "boolean" ? String(autohide) : (() => { throw new Error("bad autohide"); })());
  const b = (delay === undefined || delay === null) ? "DELETE"
    : (typeof delay === "number" && Number.isFinite(delay) ? String(delay) : (() => { throw new Error("bad autohide-delay"); })());
  return a + "\n" + b;
}
' "$restore_file") || {
    echo "복구 파일 형식이 잘못되어 되돌리지 않았습니다: $restore_file" >&2
    exit 1
}

autohide_val=$(printf '%s\n' "$parsed" | sed -n '1p')
delay_val=$(printf '%s\n' "$parsed" | sed -n '2p')

if [ "$autohide_val" = "DELETE" ]; then
    if /usr/bin/defaults read com.apple.dock autohide >/dev/null 2>&1; then
        /usr/bin/defaults delete com.apple.dock autohide
    fi
else
    /usr/bin/defaults write com.apple.dock autohide -bool "$autohide_val"
fi

if [ "$delay_val" = "DELETE" ]; then
    if /usr/bin/defaults read com.apple.dock autohide-delay >/dev/null 2>&1; then
        /usr/bin/defaults delete com.apple.dock autohide-delay
    fi
else
    /usr/bin/defaults write com.apple.dock autohide-delay -float "$delay_val"
fi

/usr/bin/killall Dock
rm -f "$restore_file"
echo "원래 Dock 을 복구했습니다."
