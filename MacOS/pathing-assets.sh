#!/bin/zsh
# Use the original web pages from the matching BetterGI release.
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

# 固定版本的编辑器没有外部打开文件接口。仅在打包副本上公开原有导入函数，
# 等底图初始化后再接收路线，避免切图清空用户尚未保存的点位。
/usr/bin/perl -0777 -i -pe '
    s/await WV\(\),GV\(\),qV\(\)/window.betterFIReady=(async()=>{await WV();GV();await qV()})();window.betterFIOpen=async(data,path)=>{await window.betterFIReady;const scene=data.info.map_name||"Teyvat";if(!Qs[scene])throw Error("未知地图");if(scene!==fc.value){if(vc.value.length)throw Error("请先保存当前路线并关闭编辑器，再打开其他地图");await JV(scene)}const index=vc.value.findIndex(item=>item.savedPath===path);if(index>=0)gH(index);else pH(data,path)}/
        or die "无法接入地图编辑器的导入入口";
' "$out/Editor/index.html"
