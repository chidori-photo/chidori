#!/usr/bin/env bash
# Run `swift build` so that its programs record the SDK of Xcode, not the minimum macOS.
#
# Swift Build 6.4 writes the deployment target into the sdk field of LC_BUILD_VERSION,
# which makes macOS treat the app as an app from the time of that version (#616). The
# linker takes the real SDK version in -platform_version. The minimum comes from the
# Info.plist template and the SDK from xcrun, so neither number is repeated here.
#
# Usage: scripts/swift-build.sh [swift build arguments...]
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
minimum=$(sed -n '/<key>LSMinimumSystemVersion<\/key>/{n;s/.*<string>\([^<]*\)<\/string>.*/\1/p;}' \
  "$root/scripts/Info.plist")
if [[ -z "$minimum" ]]; then
  echo "error: scripts/Info.plist has no LSMinimumSystemVersion." >&2
  exit 1
fi
if ! sdk=$(xcrun --show-sdk-version) || [[ -z "$sdk" ]]; then
  echo "error: xcrun --show-sdk-version failed; is an Xcode selected?" >&2
  exit 1
fi
exec swift build "$@" \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk"
