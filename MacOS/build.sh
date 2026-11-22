#!/bin/zsh
set -eu

project_dir=${0:A:h}
repo_dir=${project_dir:h}
build_dir="$project_dir/bin"
bundle="$build_dir/BetterGI Mac.app"
mkdir -p "$build_dir"
staging=$(mktemp -d "$build_dir/.stage.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT

dotnet_path=${BETTERGI_DOTNET:-dotnet}
template="$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/F.png"
pick_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Other"]/@Version)' \
    "$repo_dir/BetterGenshinImpact/BetterGenshinImpact.csproj")
if [[ -z "$pick_assets_version" ]]; then
    printf '无法从 Windows 项目读取 BetterGI.Assets.Other 版本。\n' >&2
    exit 1
fi
contents="$staging/BetterGI Mac.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

"$dotnet_path" publish "$project_dir/Recognition/BetterGI.Mac.Recognition.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    "-p:BetterGIPickAssetsVersion=$pick_assets_version" \
    --output "$contents/Resources/Recognition"

cp "$template" "$contents/Resources/F.png"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/icon_settings.png" "$contents/Resources/icon_settings.png"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoSkip/Assets/1920x1080/icon_option.png" "$contents/Resources/icon_option.png"
"$contents/Resources/Recognition/BetterGI.Mac.Recognition" --self-test "$contents/Resources/F.png"
for list in black white fuzzy_white; do
    test -s "$contents/Resources/Recognition/PickRules/default_pick_${list}_lists.json"
done

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/*.swift -o "$contents/MacOS/BetterGI Mac"
cp "$project_dir/App/Info.plist" "$contents/Info.plist"

identity="BetterGI Local Development"
keychain="$HOME/Library/Keychains/BetterGI-Mac-Signing.keychain-db"
password_file="$HOME/Library/Application Support/BetterGI Mac Signing/keychain-password"
if [[ -f "$keychain" && -f "$password_file" ]]; then
    security unlock-keychain -p "$(<"$password_file")" "$keychain"
    codesign --force --sign "$identity" "$staging/BetterGI Mac.app"
else
    printf '提示：未找到固定签名身份，本次使用临时签名。运行 zsh MacOS/setup-signing.sh 可避免重复授权。\n' >&2
    codesign --force --sign - "$staging/BetterGI Mac.app"
fi
codesign --verify --strict "$staging/BetterGI Mac.app"
if [[ -d "$bundle" ]]; then
    rm -r -- "$bundle"
fi
mv "$staging/BetterGI Mac.app" "$bundle"
printf '%s\n' "$bundle"
