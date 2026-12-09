#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

project=MlemNetworkInspector.xcodeproj
scheme=MlemNetworkInspector
destination="platform=macOS,arch=$(uname -m)"
products="$PWD/build"
app="Mlem Network Inspector.app"
mode="${1:-release}"

case "$mode" in
  test|test-core|test-ui)
    case "$mode" in
      test-core) set -- -only-testing:MlemTests ;;
      test-ui) set -- -only-testing:MlemUITests ;;
      test) set -- ;;
    esac
    python3 scripts/check-localizations.py
    mkdir -p "$products/tests"
    result="$products/tests/$(date -u +%Y%m%dT%H%M%SZ)-$$.xcresult"
    xcodebuild -project "$project" -scheme "$scheme" -destination "$destination" \
      -configuration Debug -derivedDataPath "$products/DerivedData" \
      -parallel-testing-enabled NO -resultBundlePath "$result" "$@" test
    ;;
  debug|release|dmg)
    configuration="Release"
    if [[ "$mode" == debug ]]; then configuration="Debug"; fi
    xcodebuild -project "$project" -scheme "$scheme" -destination "$destination" \
      -configuration "$configuration" -derivedDataPath "$products/DerivedData" build
    mkdir -p "$products/$configuration"
    ditto "$products/DerivedData/Build/Products/$configuration/$app" "$products/$configuration/$app"
    codesign --verify --deep --strict "$products/$configuration/$app"
    if [[ "$mode" == dmg ]]; then
      staging="$(mktemp -d)"
      trap 'rm -rf "$staging"' EXIT
      ditto "$products/$configuration/$app" "$staging/$app"
      ln -s /Applications "$staging/Applications"
      hdiutil create -ov -format UDZO -volname "Mlem Network Inspector" -srcfolder "$staging" \
        "$products/$configuration/Mlem Network Inspector.dmg"
      hdiutil verify "$products/$configuration/Mlem Network Inspector.dmg"
    fi
    printf '%s\n' "$products/$configuration/$app"
    ;;
  *)
    printf '%s\n' 'Usage: scripts/build.sh [debug|release|test|test-core|test-ui|dmg]' >&2
    exit 2
    ;;
esac
