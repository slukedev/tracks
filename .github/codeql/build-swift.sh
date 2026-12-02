#!/bin/bash
# The build CodeQL watches to extract the Swift code: the Rust engine the apps link, the
# project from project.yml, then unsigned Debug builds of both apps. Each app scheme also
# builds its widgets, and the iOS one its App Clip, so this covers every Swift target.
#
#   .github/codeql/build-swift.sh [derived-data-path]
#
# Run it under `codeql database create --language=swift --command=...` to make a database.
# It needs a CodeQL that supports Swift 6.4 and Xcode 27, which none does yet (see
# .github/workflows/codeql.yml), so the workflow keeps the Swift job switched off.
set -euo pipefail
cd "$(dirname "$0")/../.."
DERIVED_DATA="${1:-build/codeql}"

Engine/build-apple.sh
xcodegen generate

for scheme in "Tracks (iOS)" "Tracks (macOS)"; do
  case "$scheme" in
    *iOS*) destination="generic/platform=iOS" ;;
    *) destination="generic/platform=macOS" ;;
  esac
  # A clean build, so every file is compiled while CodeQL watches. No signing (CI has no
  # certificates) and no index store, which the extractor doesn't need.
  status=0
  xcodebuild clean build \
    -project Tracks.xcodeproj \
    -scheme "$scheme" \
    -configuration Debug \
    -destination "$destination" \
    -derivedDataPath "$DERIVED_DATA" \
    -skipPackagePluginValidation \
    -skipMacroValidation \
    CODE_SIGNING_ALLOWED=NO \
    COMPILER_INDEX_STORE_ENABLE=NO \
    > "$DERIVED_DATA.log" 2>&1 || status=$?
  grep -E "error:|BUILD (SUCCEEDED|FAILED)" "$DERIVED_DATA.log" || true
  if [ "$status" -ne 0 ]; then
    echo "✗ $scheme didn't build (exit $status); the full log is $DERIVED_DATA.log" >&2
    exit "$status"
  fi
done
