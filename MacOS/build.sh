#!/bin/zsh
set -eu

project_dir=${0:A:h}
repo_dir=${project_dir:h}
build_dir="$project_dir/bin"
bundle="$build_dir/BetterFI.app"
mkdir -p "$build_dir"
staging=$(mktemp -d "$build_dir/.stage.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT

dotnet_path=${BETTERGI_DOTNET:-dotnet}
windows_project="$repo_dir/BetterGenshinImpact/BetterGenshinImpact.csproj"
windows_version=$(xmllint --xpath 'string(/Project/PropertyGroup/Version)' "$windows_project")
pick_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Other"]/@Version)' "$windows_project")
map_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Map"]/@Version)' "$windows_project")
model_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Model"]/@Version)' "$windows_project")
if [[ -z "$pick_assets_version" || -z "$map_assets_version" || -z "$model_assets_version" ]]; then
    printf '无法从 Windows 项目读取 BetterGI 资源包版本。\n' >&2
    exit 1
fi
contents="$staging/BetterFI.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
zsh "$project_dir/pathing-assets.sh" "$contents/Resources"

# 直接打包 Windows 源文件，macOS 与同次构建的原版页面使用同一份 XAML。
ui_source="$repo_dir/BetterGenshinImpact"
ui_resources="$contents/Resources/WindowsUI"
mkdir -p "$ui_resources/"{Fonts,Images}
cp "$ui_source/App.xaml" "$ui_resources/App.xaml"
while IFS= read -r -d '' source; do
    relative="${source#$ui_source/}"
    [[ "$relative" == *QuestVoice* ]] && continue
    mkdir -p "$ui_resources/${relative:h}"
    cp "$source" "$ui_resources/$relative"
done < <(find "$ui_source/View" -type f -name '*.xaml' -print0)
cp "$ui_source/Resources/Fonts/"{MiSans-Regular,Fgi-Regular}.ttf "$ui_resources/Fonts/"
cp "$ui_source/Resources/Images/account-records-watermark.png" "$ui_resources/Images/"
cp -X "$project_dir/Branding/banner.png" "$ui_resources/Images/"
cp "$project_dir/Fluent/"{FluentSystemIcons-Regular.ttf,FluentSystemIcons-Filled.ttf,Symbols.json,LICENSE,FluentSystemIcons.LICENSE} "$ui_resources/Fonts/"
cp "$project_dir/Fluent/"{Dark,Light,MainNavigation}.xaml "$ui_resources/"

# 应用内徽章和 Finder、Dock 使用的系统图标分别打包。
logo="$project_dir/Branding/logo.png"
sips -z 128 128 "$logo" --out "$ui_resources/Images/logo.png" >/dev/null
# .icon 由 actool 编译成 Assets.car，运行时通过 CFBundleIconName 查找，无需单独打包 ICNS。
icon="$project_dir/Branding/BetterFI.icon"
icon_build="$staging/AppIcon"
mkdir -p "$icon_build"
if ! xcrun actool --compile "$icon_build" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon BetterFI --output-partial-info-plist "$icon_build/Info.plist" \
    --errors --warnings "$icon" >"$icon_build/actool.plist" 2>&1; then
    cat "$icon_build/actool.plist" >&2
    exit 1
fi
# 某些 Xcode 版本对现有 SVG 图标目录只生成部分信息 plist，不生成 Assets.car。
# 优先使用本次 actool 结果，缺失时复用同一工作树中已验证的 BetterFI 图标资源。
if [[ ! -s "$icon_build/Assets.car" ]]; then
    fallback_icon=$(find "$build_dir" -path '*/BetterFI.app/Contents/Resources/Assets.car' -type f -size +0c -print -quit)
    if [[ -z "$fallback_icon" ]]; then
        printf 'actool 未生成 Assets.car，且找不到可复用的 BetterFI 图标资源。\n' >&2
        exit 1
    fi
    cp -X "$fallback_icon" "$icon_build/Assets.car"
fi
# 签名要求包内图标没有 Finder 扩展属性或资源分支。
cp -X "$icon_build/Assets.car" "$contents/Resources/Assets.car"

"$dotnet_path" publish "$project_dir/Recognition/BetterFI.Mac.Recognition.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    "-p:BetterGIPickAssetsVersion=$pick_assets_version" "-p:BetterGIMapAssetsVersion=$map_assets_version" \
    "-p:BetterGIModelAssetsVersion=$model_assets_version" \
    --output "$contents/Resources/Recognition"

# 无图策略计算进程独立发布，不链接视觉依赖。
"$dotnet_path" publish "$project_dir/CombatLogic/BetterFI.CombatLogic.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    --output "$contents/Resources/CombatLogic"
"$contents/Resources/CombatLogic/BetterFI.CombatLogic" --self-test

for key in F E G L; do
    cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/$key.png" "$contents/Resources/$key.png"
done
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoTrackPath/Assets/tp.json" "$contents/Resources/TeleportPoints.json"
mkdir -p "$contents/Resources/Teleport"
cp "$repo_dir/BetterGenshinImpact/GameTask/QuickTeleport/Assets/1920x1080/"*.png "$contents/Resources/Teleport/"
element_templates="$repo_dir/BetterGenshinImpact/GameTask/Common/Element/Assets/1920x1080"
wood_templates="$repo_dir/BetterGenshinImpact/GameTask/AutoWood/Assets/1920x1080"
cp "$element_templates/"{paimon_menu,in_domain,page_close_white,btn_back_teyvat,wonderland_close,btn_black_confirm,party_btn_choose_view,party_btn_delete,key_space,key_x}.png "$contents/Resources/Teleport/"
cp "$wood_templates/"{menu_bag,exit_welcome,confirm}.png "$contents/Resources/Teleport/"
fish_templates="$repo_dir/BetterGenshinImpact/GameTask/AutoFishing/Assets/1920x1080"
cp "$fish_templates/"{switch_bait,wait_bite,lift_rod,exit_fishing}.png "$contents/Resources/Teleport/"
cp "$element_templates/btn_white_confirm.png" "$contents/Resources/Teleport/"
skill_assets="$contents/Resources/SkillCooldown"
fight_assets="$ui_source/GameTask/AutoFight/Assets"
mkdir -p "$skill_assets"
cp "$element_templates/"{paimon_menu,in_domain,index_1,index_2,index_3,index_4,current_avatar_threshold}.png "$skill_assets/"
cp "$fight_assets/1920x1080/"{p,1p}.png "$fight_assets/combat_avatar.json" "$skill_assets/"
cp "$fight_assets/1920x1080/"{experience_57,experience_58,experience_60}.png "$contents/Resources/Teleport/"
cp "$fight_assets/1920x1080/confirm.png" "$contents/Resources/Teleport/fight_confirm.png"
cp -R "$ui_source/User/AutoFight" "$contents/Resources/CombatStrategies"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --skill-cooldown-self-test "$skill_assets"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/icon_settings.png" "$contents/Resources/icon_settings.png"
story_source="$ui_source/GameTask/AutoSkip/Assets"
story_assets="$contents/Resources/AutoStory"
mkdir -p "$story_assets"
cp "$story_source/1920x1080/"*.png "$story_source/hangout.json" "$story_assets/"
cp "$contents/Resources/"{F,E,G}.png "$story_assets/"
cp "$contents/Resources/Teleport/"{paimon_menu,MapScaleButton,MapSettingsButton,btn_black_confirm,btn_white_confirm}.png "$story_assets/"
for rule in default_pause pause select; do
    mv "$contents/Resources/Recognition/StoryRules/${rule}_options.json" "$story_assets/"
done
test -s "$contents/Resources/Recognition/StoryVoice/silero_vad.onnx"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --story-self-test "$story_assets"
music_assets="$contents/Resources/MusicGame"
mkdir -p "$music_assets"
cp "$ui_source/GameTask/AutoMusicGame/Assets/1920x1080/"*.png "$music_assets/"
cp "$element_templates/btn_white_confirm.png" "$music_assets/"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --music-self-test "$music_assets"
eat_assets="$contents/Resources/AutoEat"
mkdir -p "$eat_assets"
cp "$ui_source/GameTask/AutoEat/Assets/1920x1080/"{Recovery,Resurrection}.png "$eat_assets/"
cp "$story_assets/icon_option.png" "$contents/Resources/icon_option.png"
for key in F E G; do
    "$contents/Resources/Recognition/BetterFI.Mac.Recognition" --self-test "$contents/Resources/$key.png"
done
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --map-self-test "$contents/Resources/Recognition/MapAssets"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --combat-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --route-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --quick-teleport-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --map-mask-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
for list in black white fuzzy_white; do
    test -s "$contents/Resources/Recognition/PickRules/default_pick_${list}_lists.json"
done

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/*.swift -o "$contents/MacOS/BetterFI"
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/Tools/MapScriptWorker.swift" -o "$contents/Resources/BetterFI.MapScript"
cp "$project_dir/App/Info.plist" "$contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BetterFIWindowsVersion string $windows_version" "$contents/Info.plist"

identity="BetterGI Local Development"
keychain="$HOME/Library/Keychains/BetterGI-Mac-Signing.keychain-db"
password_file="$HOME/Library/Application Support/BetterGI Mac Signing/keychain-password"
if [[ -f "$keychain" && -f "$password_file" ]]; then
    security unlock-keychain -p "$(<"$password_file")" "$keychain"
    codesign --force --sign "$identity" "$staging/BetterFI.app"
else
    printf '提示：未找到固定签名身份，本次使用临时签名。运行 zsh MacOS/setup-signing.sh 可避免重复授权。\n' >&2
    codesign --force --sign - "$staging/BetterFI.app"
fi
codesign --verify --strict "$staging/BetterFI.app"
if [[ -d "$bundle" ]]; then
    rm -r -- "$bundle"
fi
mv "$staging/BetterFI.app" "$bundle"
printf '%s\n' "$bundle"
