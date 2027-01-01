#!/usr/bin/env bash
# Build Chidori.app from this checkout in the release configuration and sign it.
# Usage: scripts/build-app.sh VERSION COMMIT IDENTITY APP
#
# Only `just release` calls this, with CHIDORI_RELEASING=yes. VERSION and COMMIT are only written into the app;
# the tag doesn't have to exist yet. IDENTITY is the name of the signing
# certificate, and APP is the path of the app to create.
set -euo pipefail

if (($# != 4)); then
  echo "usage: $0 VERSION COMMIT IDENTITY APP" >&2
  exit 2
fi
version=$1 commit=$2 identity=$3 app=$4
# The app it builds has the release's identifier, and with it the settings of
# the installed chidori.
if [[ "${CHIDORI_RELEASING:-}" != yes ]]; then
  echo "Only \`just release\` builds the app. For a development build, use \`just run\`." >&2
  exit 1
fi
cd "$(dirname "$0")/.."

# With another identifier the installed app would be a development build and
# open the development catalog.
template=scripts/Info.plist
known=$(sed -n 's/^ *static let releaseBundleIdentifier = "\(.*\)"$/\1/p' Sources/ChidoriApp/App/AppBuild.swift)
used=$(plutil -extract CFBundleIdentifier raw -o - "$template")
if [[ -z "$known" || "$known" != "$used" ]]; then
  echo "The bundle identifier in $template ($used) isn't AppBuild.releaseBundleIdentifier ($known)." >&2
  exit 1
fi

# As in release.sh, others that wait for a build slot let it go first (slot.sh).
CHIDORI_NICE=0 just build-release
products=$(swift build -c release --show-bin-path)
# The catalog number comes from the migrations in this very build.
number=$("$products/CatalogNumber")
dsym="$products/Chidori.dSYM"
if [[ ! -d "$dsym" ]]; then
  echo "The release build made no Chidori.dSYM at $dsym." >&2
  exit 1
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Chidori" "$app/Contents/MacOS/Chidori"
cp -R "$dsym" "$app.dSYM"
# The icon, in all styles that macOS has. Before signing, because the signature covers it.
# actool hands the work to a helper, ibtoold, which goes on running:
# - It may have started in another folder, so the paths have to be absolute.
# - It keeps open what it got from its first caller. So never call actool in a build slot:
#   the slot would stay taken.
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - "$template")
icon="$app.icon"
mkdir "$icon"
xcrun actool "$PWD/Assets/AppIcon/Chidori.icon" --compile "$icon" --app-icon Chidori \
  --platform macosx --target-device mac --minimum-deployment-target "$minimum" \
  --output-partial-info-plist "$icon/partial.plist" --errors --warnings --output-format human-readable-text
# It also succeeds without making one, for example if it doesn't know the name.
if [[ ! -s "$icon/Assets.car" ]]; then
  echo "actool made no Assets.car from Assets/AppIcon/Chidori.icon." >&2
  exit 1
fi
cp "$icon/Assets.car" "$app/Contents/Resources/Assets.car"
# The time of this build, not of the commit, which can be older. The Z at the end is UTC.
release_date=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sed -e "s/@VERSION@/$version/" -e "s/@COMMIT@/$commit/" -e "s/@CATALOG_NUMBER@/$number/" \
  -e "s/@RELEASE_DATE@/$release_date/" "$template" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

# Remember that a later Swift Build may change the linker flags again (#616).
expected_min=$(plutil -extract LSMinimumSystemVersion raw -o - "$app/Contents/Info.plist")
expected_sdk=$(xcrun --show-sdk-version)
built=$(vtool -show-build "$app/Contents/MacOS/Chidori")
platform=$(awk '$1 == "platform" { print $2; exit }' <<< "$built")
minos=$(awk '$1 == "minos" { print $2; exit }' <<< "$built")
sdk=$(awk '$1 == "sdk" { print $2; exit }' <<< "$built")
if [[ "$platform" != MACOS || "$minos" != "$expected_min" || "$sdk" != "$expected_sdk" ]]; then
  echo "The built app records platform $platform, minimum macOS $minos and SDK $sdk, but expected MACOS $expected_min with SDK $expected_sdk." >&2
  exit 1
fi

# --force replaces the temporary signature that the linker adds.
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
