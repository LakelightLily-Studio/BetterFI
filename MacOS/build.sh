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
contents="$staging/BetterGI Mac.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

"$dotnet_path" publish "$project_dir/Recognition/BetterGI.Mac.Recognition.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    --output "$contents/Resources/Recognition"

cp "$template" "$contents/Resources/F.png"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/icon_settings.png" "$contents/Resources/icon_settings.png"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoSkip/Assets/1920x1080/icon_option.png" "$contents/Resources/icon_option.png"
"$contents/Resources/Recognition/BetterGI.Mac.Recognition" --self-test "$contents/Resources/F.png"

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/*.swift -o "$contents/MacOS/BetterGI Mac"
cp "$project_dir/App/Info.plist" "$contents/Info.plist"

codesign --force --sign - "$staging/BetterGI Mac.app"
codesign --verify --strict "$staging/BetterGI Mac.app"
if [[ -d "$bundle" ]]; then
    rm -r -- "$bundle"
fi
mv "$staging/BetterGI Mac.app" "$bundle"
printf '%s\n' "$bundle"
