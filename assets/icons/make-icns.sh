#!/bin/sh
# snikt.png(1024px)로 앱 아이콘 Snikt.icns 를 만든다.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
set_dir=$tmp/Snikt.iconset
mkdir "$set_dir"
for s in 16 32 128 256 512; do
    sips -z $s $s snikt.png --out "$set_dir/icon_${s}x$s.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) snikt.png --out "$set_dir/icon_${s}x$s@2x.png" >/dev/null
done
iconutil -c icns "$set_dir" -o Snikt.icns
echo "만듦: $PWD/Snikt.icns"
