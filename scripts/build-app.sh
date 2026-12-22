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

just build-release
products=$(swift build -c release --show-bin-path)
# The catalog number comes from the migrations in this very build.
number=$("$products/CatalogNumber")

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Chidori" "$app/Contents/MacOS/Chidori"
# Before signing, because the signature covers it.
cp Assets/AppIcon/Chidori.icns "$app/Contents/Resources/Chidori.icns"
sed -e "s/@VERSION@/$version/" -e "s/@COMMIT@/$commit/" -e "s/@CATALOG_NUMBER@/$number/" \
  "$template" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

# --force replaces the temporary signature that the linker adds.
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
