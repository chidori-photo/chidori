#!/usr/bin/env bash
# Tests for scripts/swift-build.sh, and that the recipes that build pass its flags.
# Usage: scripts/tests/swift-build.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
export CHIDORI_SLOT=held
failures=0

mkdir -p "$work/bin" "$work/root/scripts"
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WORK/swift.calls"
SH
cat > "$work/bin/xcrun" <<'SH'
#!/usr/bin/env bash
if [[ "${XCRUN_FAIL:-}" == yes ]]; then exit 1; fi
printf '%s\n' "${SDK_VERSION:-27.3}"
SH
chmod +x "$work/bin/swift" "$work/bin/xcrun"
export PATH="$work/bin:$PATH"

check() {
  if "${@:2}"; then
    echo "ok: $1"
  else
    printf 'FAILED: %s\n' "$1"
    failures=$((failures + 1))
  fi
}
# build ARGUMENT... — runs the copied helper; its swift calls are in $work/swift.calls.
build() {
  : > "$work/swift.calls"
  bash "$work/root/scripts/swift-build.sh" "$@"
}
# called TEXT — whether the last swift call contains TEXT.
called() { grep -Fq -- "$1" "$work/swift.calls"; }

package_min=$(sed -nE 's/.*\.macOS\(\.v([0-9]+)\).*/\1.0/p' "$root/Package.swift")
plist_min=$(sed -n '/<key>LSMinimumSystemVersion<\/key>/{n;s/.*<string>\([^<]*\)<\/string>.*/\1/p;}' "$root/scripts/Info.plist")
check "Package.swift and Info.plist name the same minimum macOS" test "$package_min" = "$plist_min"

cp "$root/scripts/swift-build.sh" "$work/root/scripts/"
cp "$root/scripts/Info.plist" "$work/root/scripts/"
build --build-tests --product Example
check "the helper passes the flags of Swift Build's bug to the linker" \
  called "build --build-tests --product Example -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3"

sed -i.old 's|<string>26.0</string>|<string>27.0</string>|' "$work/root/scripts/Info.plist"
build --force-resolved-versions
check "the minimum comes from Info.plist" called "macos -Xlinker 27.0 -Xlinker 27.3"
SDK_VERSION=27.4 build
check "the SDK comes from xcrun" called "macos -Xlinker 27.0 -Xlinker 27.4"
mv "$work/root/scripts/Info.plist.old" "$work/root/scripts/Info.plist"

sed '/<key>LSMinimumSystemVersion<\/key>/,+1d' "$work/root/scripts/Info.plist" > "$work/root/scripts/Info.plist.new"
mv "$work/root/scripts/Info.plist.new" "$work/root/scripts/Info.plist"
status=0
build > "$work/output" 2>&1 || status=$?
check "without a minimum the helper fails" test "$status" -ne 0 -a ! -s "$work/swift.calls"
check "it says which key is missing" grep -Fq "LSMinimumSystemVersion" "$work/output"
cp "$root/scripts/Info.plist" "$work/root/scripts/Info.plist"
status=0
XCRUN_FAIL=yes build > "$work/output" 2>&1 || status=$?
check "without xcrun the helper fails" test "$status" -ne 0 -a ! -s "$work/swift.calls"
check "it says which tool failed" grep -Fq "xcrun" "$work/output"

# The recipes use the helper, so development builds do too.
recipes() {
  : > "$work/swift.calls"
  (cd "$root" && just "--justfile" "$root/Justfile" "$@") > "$work/output" 2>&1
}
recipes build
check "just build uses the helper" called "build --force-resolved-versions -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3"
recipes build-tests
check "just build-tests uses the helper" called "build --build-tests --force-resolved-versions -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3"
recipes build-release
check "a release builds Chidori with the helper" \
  called "build -c release --force-resolved-versions --product Chidori -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3"
check "a release builds CatalogNumber with the helper" \
  called "build -c release --force-resolved-versions --product CatalogNumber -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3"
check "a release builds nothing else" test "$(wc -l < "$work/swift.calls")" -eq 2

exit $((failures > 0))
