#!/bin/zsh
# Use the original web pages from the matching BetterGI release, unmodified.
set -eu
base=${0:A:h}
out=$1/Pathing
cache="$base/bin/route-source"
archive=${BETTERGI_PATHING_ARCHIVE:-"$cache/verified.7z"}
mkdir -p "$cache" "$out/Editor" "$out/ScriptRepo"
if [[ ! -f "$archive" ]]; then
    tmp=$(mktemp "$cache/BetterGI.XXXXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    curl --fail --location --retry 3 --max-filesize 488224816 \
        'https://github.com/babalae/better-genshin-impact/releases/download/0.67.0/BetterGI_v0.67.0.7z' -o "$tmp"
    mv "$tmp" "$archive"
fi
expected=7bbe9f9a108b46cb9ae2e9164d3fbbfe7f8655a9ab9c377a203064a45a822079
[[ $(shasum -a 256 "$archive" | cut -d' ' -f1) = "$expected" ]] || { print -u2 "BetterGI 0.67.0 发行包校验失败"; exit 1; }
stage=$(mktemp -d "$cache/pages.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
/usr/bin/bsdtar -xf "$archive" -C "$stage" BetterGI/Assets/Map/Editor/index.html BetterGI/Assets/Web/ScriptRepo/index.html
cp "$stage/BetterGI/Assets/Map/Editor/index.html" "$out/Editor/"
cp "$stage/BetterGI/Assets/Web/ScriptRepo/index.html" "$out/ScriptRepo/"
