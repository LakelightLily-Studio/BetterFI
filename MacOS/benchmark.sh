#!/bin/zsh
set -eu

project_dir=${0:A:h}
mkdir -p "$project_dir/bin"
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/App/PickPrompt.swift" "$project_dir/App/PickPromptRecognizer.swift" "$project_dir/App/PickFrameRunner.swift" \
    "$project_dir/App/PickNameFilter.swift" "$project_dir/App/PickNameRules.swift" "$project_dir/App/ItemNameRecognizer.swift" \
    "$project_dir/App/MusicNoteDetector.swift" \
    "$project_dir/Tests/RecognitionBenchmark.swift" -o "$project_dir/bin/RecognitionBenchmark"
"$project_dir/bin/RecognitionBenchmark" "$project_dir/bin/BetterGI Mac.app/Contents/Resources"
