#!/bin/zsh
set -eu

project_dir=${0:A:h}
mkdir -p "$project_dir/bin"
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/App/PickOCREngine.swift" "$project_dir/App/PickPrompt.swift" "$project_dir/App/PickPromptRecognizer.swift" "$project_dir/App/PickFrameRunner.swift" \
    "$project_dir/App/PickFrameStream.swift" "$project_dir/App/PickFramePixels.swift" "$project_dir/App/PlayCoverGame.swift" \
    "$project_dir/App/PickNameFilter.swift" "$project_dir/App/PickNameRules.swift" "$project_dir/App/ItemNameRecognizer.swift" \
    "$project_dir/App/MusicNoteDetector.swift" "$project_dir/App/MusicPlayMarker.swift" \
    "$project_dir/App/MusicAlbumEntry.swift" "$project_dir/App/MusicAlbumSettings.swift" \
    "$project_dir/App/MapTextReader.swift" "$project_dir/App/MapTeleportInterface.swift" \
    "$project_dir/App/AutoEatTrigger.swift" "$project_dir/Tests/AutoEatChecks.swift" \
    "$project_dir/Tests/RecognitionBenchmark.swift" -o "$project_dir/bin/RecognitionBenchmark"
"$project_dir/bin/RecognitionBenchmark" "$project_dir/bin/BetterFI.app/Contents/Resources"

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/App/MapRoute.swift" "$project_dir/App/MapRouteValue.swift" "$project_dir/App/MapRoutePoint.swift" \
    "$project_dir/App/MapRouteScene.swift" "$project_dir/App/MapRouteError.swift" \
    "$project_dir/App/MapRouteLibrary.swift" "$project_dir/App/MapRouteRepository.swift" \
    "$project_dir/App/MapScreenBounds.swift" "$project_dir/App/MapPlayerPosition.swift" \
    "$project_dir/App/MapCaptureContent.swift" "$project_dir/App/MapCombatCommands.swift" "$project_dir/App/CombatInput.swift" \
    "$project_dir/App/CombatRecording.swift" "$project_dir/App/ConditionalCombatStrategy.swift" \
    "$project_dir/App/CombatAvatarAction.swift" "$project_dir/App/CombatSearchPattern.swift" \
    "$project_dir/App/CombatComboSkill.swift" "$project_dir/App/CombatDetectionOverlay.swift" "$project_dir/App/MapTeleportInterface.swift" \
    "$project_dir/App/MapTextReader.swift" "$project_dir/App/MapTeleportLabels.swift" \
    "$project_dir/App/AutoFightConfiguration.swift" "$project_dir/App/MapDispatchGroup.swift" \
    "$project_dir/App/CombatStrategyLibrary.swift" "$project_dir/App/BetterFIPaths.swift" \
    "$project_dir/App/AutoComboPlan.swift" "$project_dir/App/AutoComboPlanner.swift" "$project_dir/App/AutoComboGatewayTree.swift" \
    "$project_dir/App/MapMaskAPI.swift" "$project_dir/App/MapMaskProjection.swift" "$project_dir/App/MapTeleportCatalog.swift" \
    "$project_dir/Tests/MapRouteChecks.swift" -o "$project_dir/bin/MapRouteChecks"
"$project_dir/bin/MapRouteChecks" \
    "$project_dir/../BetterGenshinImpact/GameTask/AutoBoss/Assets/Pathing/爆炎树前往.json" \
    "$project_dir/bin/BetterFI.app/Contents/Resources/BetterFI.MapScript" \
    "$project_dir/../BetterGenshinImpact/User/AutoFight/群友分享/万能战斗策略（萌新推荐）.txt"
