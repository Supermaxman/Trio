set -euo pipefail
mode=$1
scheme="Trio Tests"
if [[ $mode == build ]]; then scheme="Trio"; fi
args=(-workspace Trio.xcworkspace -scheme "$scheme" -configuration Debug -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath "$RUNNER_TEMP/MealBuild" -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation -skipMacroValidation -parallel-testing-enabled NO -quiet)
if [[ $mode == test ]]; then
  args+=(-resultBundlePath "$RUNNER_TEMP/MealTests.xcresult"
         -only-testing:TrioTests/MealDraftTests -only-testing:TrioTests/MealDraftTransportTests
         -only-testing:TrioTests/MealDraftMigrationTests -only-testing:TrioTests/CarbsStorageTests
         -only-testing:TrioTests/CarbEntryMutationServiceTests)
fi
xcodebuild "$mode" "${args[@]}" COMPILER_INDEX_STORE_ENABLE=NO 'CODE_SIGN_IDENTITY=-' CODE_SIGN_STYLE=Manual 'DEVELOPMENT_TEAM=' 'PROVISIONING_PROFILE_SPECIFIER=' BUNDLE_IDENTIFIER=org.example.mealdraftstrio TRIO_APP_GROUP_ID=group.org.example.mealdraftstrio
