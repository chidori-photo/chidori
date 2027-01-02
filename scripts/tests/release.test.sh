#!/usr/bin/env bash
# Tests for `just release` (features/app/releases.feature), in a throwaway
# repository and home folder. Git and SQLite are real. The commands that check,
# build, sign, publish or look at open apps are fakes, so nothing here touches
# /Applications, ~/Library, the keychain or GitHub.
# Usage: scripts/tests/release.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

export LC_ALL=C WORK="$work" HOME="$work/home" TMPDIR="$work/tmp"
export CHIDORI_RELEASE_APPLICATIONS="$work/Applications"
export CHIDORI_RELEASE_SUPPORT="$work/Support"
export CHIDORI_MERGE_DIR="$work/merge"
app="$CHIDORI_RELEASE_APPLICATIONS/Chidori.app"
catalog="$CHIDORI_RELEASE_SUPPORT/Chidori/catalog.sqlite"
releases="$CHIDORI_RELEASE_SUPPORT/Chidori Releases"
identity="chidori test"

# --- Commands ---------------------------------------------------------------

# Each command in bin/ writes its call to $WORK/calls. It fails if the call
# matches the pattern in $FAIL, and otherwise runs the fake in fakes/ or the
# real command.
mkdir -p "$work/bin" "$work/fakes" "$work/products" "$work/merge" "$HOME" "$TMPDIR"

fake() { cat > "$work/fakes/$1"; chmod +x "$work/fakes/$1"; }

# `just check` runs $WORK/during-check, to change things during a release.
fake just <<'SH'
#!/usr/bin/env bash
echo "$1 nice=${CHIDORI_NICE:-}" >> "$WORK/nice"
case $1 in
  check) if [[ -e "$WORK/during-check" ]]; then . "$WORK/during-check"; fi ;;
  build-release)
    echo "built from $(git rev-parse HEAD)" > "$WORK/products/Chidori"
    if [[ -n "${NO_DSYM:-}" ]]; then
      rm -rf "$WORK/products/Chidori.dSYM"
    else
      mkdir -p "$WORK/products/Chidori.dSYM/Contents/Resources/DWARF"
      echo "symbols from $(git rev-parse HEAD)" > "$WORK/products/Chidori.dSYM/Contents/Resources/DWARF/Chidori"
    fi
    ;;
esac
SH
fake swift <<'SH'
#!/usr/bin/env bash
if [[ $1 == --version ]]; then echo "Swift ${SWIFT:-6.4}"; else echo "$WORK/products"; fi
SH
fake sw_vers <<'SH'
#!/usr/bin/env bash
if [[ $1 == -buildVersion ]]; then echo "${MACOS:-26D1}"; fi
SH
fake xcodebuild <<'SH'
#!/usr/bin/env bash
printf 'Xcode 27.3\nBuild version %s\n' "${XCODE:-27X1}"
SH
# `xcrun actool FILE.icon --compile FOLDER --app-icon NAME …` compiles the icon. Like the
# real one, it can't be relied on to find a relative path, and succeeds without writing an
# icon if the file has another name. With $NO_ICON that happens always.
fake xcrun <<'SH'
#!/usr/bin/env bash
if [[ $1 != actool ]]; then printf '%s\n' "${SDK_VERSION:-27.3}"; exit; fi
icon=$2
shift 2
while (($# > 1)); do
  case $1 in --compile) folder=$2 ;; --app-icon) name=$2 ;; esac
  shift
done
if [[ "$icon" != /* || "$folder" != /* || ! -d "$icon" || ! -d "$folder" ]]; then echo "no such file" >&2; exit 1; fi
if [[ -n "${NO_ICON:-}" || "${icon##*/}" != "$name.icon" ]]; then exit; fi
echo "compiled from $(cd "$icon" && find . -type f -exec cksum {} + | sort)" > "$folder/Assets.car"
touch "$folder/$name.icns"
SH
# What `vtool -show-build` says about the executable. The checks look at its
# platform, minimum macOS and SDK; the environment can make it say something else.
fake vtool <<'SH'
#!/usr/bin/env bash
if [[ "${VTOOL_FAIL:-}" == yes ]]; then echo "vtool failed" >&2; exit 1; fi
[[ -e "${@: -1}" ]] || exit 1
printf '      cmd LC_BUILD_VERSION\n platform MACOS\n    minos %s\n      sdk %s\n' \
  "${VTOOL_MINOS:-26.0}" "${VTOOL_SDK:-27.3}"
SH
# The commit in the fake app and symbols stands for their UUID.
fake dwarfdump <<'SH'
#!/usr/bin/env bash
[[ -f $2 ]] || exit 1
echo "UUID: $(awk '{ print $NF }' "$2") (arm64) $2"
SH
for name in ffmpeg ffprobe; do
  fake "$name" <<SH
#!/usr/bin/env bash
printf '$name version %s\nbuilt with clang\n' "\${${name}_version:-9.1}"
SH
done
# The signature covers the files that are in the app by then.
fake codesign <<'SH'
#!/usr/bin/env bash
if [[ $1 == --force ]]; then ls "${@: -1}/Contents/Resources" > "$WORK/signed"; fi
SH
# The last command before the check. It runs $WORK/before-check.
fake security <<'SH'
#!/usr/bin/env bash
if [[ -e "$WORK/before-check" ]]; then . "$WORK/before-check"; fi
echo '  1) 0123456789ABCDEF "chidori test" (CSSMERR_TP_NOT_TRUSTED)'
SH
# Each look at whether chidori is open takes the next line, "open" or "closed",
# from $WORK/open. Without one it is closed.
fake lsappinfo <<'SH'
#!/usr/bin/env bash
if [[ "$(head -n 1 "$WORK/open")" == open ]]; then echo 'ASN:0x0-0x1-"chidori":'; fi
sed 1d "$WORK/open" > "$WORK/open.next"
cat "$WORK/open.next" > "$WORK/open"
SH
fake gh <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view") echo owner/repo ;;
  "release view") grep -Fxq "$3" "$WORK/published" ;;
  "release create")
    if grep -Fxq "$3" "$WORK/published"; then exit 1; fi
    echo "$3" >> "$WORK/published"
    ;;
esac
SH
# With $EMPTY_BACKUP, a backup "works" but contains nothing.
fake sqlite3 <<SH
#!/usr/bin/env bash
if [[ -n "\${EMPTY_BACKUP:-}" && "\${@: -1}" == ".backup "* ]]; then
  last="\${@: -1}"
  : > "\${last#.backup }"
  exit
fi
exec "$(command -v sqlite3)" "\$@"
SH
# The user database's answer can't be replaced, only the name it is asked for.
# `~` with this name is the folder "account" beside $HOME, never the real home.
fake id <<'SH'
#!/usr/bin/env bash
echo /../account
SH
# Hosted Linux runners have no plutil; this reads the simple plist we write.
if ! command -v plutil >/dev/null; then
  fake plutil <<'SH'
#!/usr/bin/env bash
if [[ $1 != -extract ]]; then exit 0; fi
value=$(sed -n "/<key>$2<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}" "${@: -1}")
[[ -n "$value" ]] && echo "$value"
SH
fi

for name in just swift sw_vers xcodebuild xcrun vtool dwarfdump ffmpeg ffprobe codesign security lsappinfo gh plutil git sqlite3 mv id sort; do
  if [[ -e "$work/fakes/$name" ]]; then real="$work/fakes/$name"; else real=$(command -v "$name"); fi
  cat > "$work/bin/$name" <<SH
#!/usr/bin/env bash
echo "$name \$*" >> "\$WORK/calls"
if [[ -n "\${FAIL:-}" && "$name \$*" == \$FAIL ]]; then
  # A move can fail halfway.
  if [[ $name == mv && -n "\${PARTIAL:-}" ]]; then mkdir -p "\${@: -1}/Contents"; fi
  echo "$name failed" >&2
  exit 1
fi
if [[ -n "\${AFTER:-}" && "$name \$*" == \$AFTER ]]; then
  "$real" "\$@" || exit \$?
  kill -TERM "\$PPID"
  exit 143
fi
exec "$real" "\$@"
SH
done
chmod +x "$work/bin/"*
printf '#!/usr/bin/env bash\necho "${CATALOG_NUMBER:-7}"\n' > "$work/products/CatalogNumber"
chmod +x "$work/products/CatalogNumber"
export PATH="$work/bin:$PATH"
# Some tools run scripts in a shell of their own, whose commands come before those in
# PATH. The script would then find the real home folder.
if [[ "$(bash -c 'id -un')" != /../account ]]; then
  echo "This shell ignores the fakes. Run just test-scripts instead." >&2
  exit 1
fi

# --- Repository -------------------------------------------------------------

git init --quiet --bare --initial-branch=main "$work/origin.git"
git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
git config chidori.signingIdentity "$identity"
git remote add origin "$work/origin.git"
mkdir -p scripts Sources/ChidoriApp/App
cp "$root/scripts/release.sh" "$root/scripts/build-app.sh" "$root/scripts/checks.sh" scripts/
cp "$root/.gitignore" .
cp "$root/scripts/Info.plist" scripts/ 2>/dev/null || true
mkdir -p Assets/AppIcon
cp -R "$root/Assets/AppIcon/Chidori.icon" Assets/AppIcon/
cp "$root/Sources/ChidoriApp/App/AppBuild.swift" Sources/ChidoriApp/App/
git add .
git commit --quiet -m base
git push --quiet origin main

# land — merges a new commit into main.
land() {
  git commit --quiet --allow-empty -m change
  git push --quiet origin main
}

# --- Helpers ----------------------------------------------------------------

# start VERSION... — an empty Mac, then a release of each version in turn. The
# app creates its catalog when it is first opened, so the first release does.
start() {
  rm -rf "$CHIDORI_RELEASE_APPLICATIONS" "$CHIDORI_RELEASE_SUPPORT"
  mkdir -p "$CHIDORI_RELEASE_APPLICATIONS" "$CHIDORI_RELEASE_SUPPORT"
  : > "$work/published"
  : > "$work/open"
  rm -f "$work/during-check"
  git tag --list | while read -r tag; do
    git tag --delete "$tag" >/dev/null
    git push --quiet origin ":refs/tags/$tag" 2>/dev/null || true
  done
  local version
  for version in "$@"; do
    land
    run "$version"
    if [[ $status != 0 ]]; then
      printf 'Setup failed at %s:\n%s\n' "$version" "$output"
      failures=$((failures + 1))
      return
    fi
    if [[ ! -e "$catalog" ]]; then make_catalog; fi
    sqlite3 "$catalog" "INSERT INTO labels VALUES ('added in $version')"
  done
}

make_catalog() {
  mkdir -p "$(dirname "$catalog")"
  # The app's catalog uses SQLite's write-ahead log too.
  sqlite3 "$catalog" "
    PRAGMA journal_mode = WAL;
    CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
    INSERT INTO grdb_migrations VALUES ('v1_catalog_schema'), ('v9_labels'), ('v10_newest');
    CREATE TABLE labels (name TEXT)"
}

# run VERSION — releases it; sets $status and $output.
run() {
  : > "$work/calls"
  status=0
  output=$(bash scripts/release.sh "$@" 2>&1 <<< "${INPUT:-}") || status=$?
}

# check NAME COMMAND... — one test, passing if the command succeeds.
check() {
  local name=$1
  shift
  if "$@"; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, output:\n%s\n' "$name" "$status" "$output"
    failures=$((failures + 1))
  fi
}

# Every folder, and every file with its checksum, that a release may change. For
# the catalog it is what the tables contain, because reading it already lets
# SQLite move changes from its write-ahead log into the file.
snapshot() {
  (cd "$work" && find Applications Support -type d | sort &&
    find Applications Support -type f ! -path 'Support/Chidori/catalog.sqlite*' -exec cksum {} \; | sort)
  if [[ -e "$catalog" ]]; then sqlite3 "$catalog" .dump; fi
}

called() { grep -Fq -- "$1" "$work/calls"; }
plist_has() { grep -Fq "<string>$2</string>" "$1/Contents/Info.plist"; }
is_installed() { plist_has "$app" "$1"; }
kept() { [[ "$(ls "$releases" 2>/dev/null | paste -sd ' ' -)" == "$1" ]]; }
is_released() {
  grep -Fxq "v$1" "$work/published" &&
    [[ "$(git ls-remote origin "refs/tags/v$1^{}" | cut -f 1)" == "$(git rev-parse HEAD)" ]]
}
labels_in() { sqlite3 "$1" "SELECT group_concat(name, ',') FROM labels"; }
nothing_left() { [[ -z "$(ls -A "$TMPDIR")" ]]; }

# refuses NAME TEXT VERSION — the release fails with TEXT and changes nothing.
refused() {
  [[ $status != 0 && "$output" == *"$1"* && "$(snapshot)" == "$before" &&
    "$(git tag --list)" == "$tags" ]] && nothing_left
}
refuses() {
  before=$(snapshot)
  tags=$(git tag --list)
  run "$3"
  check "$1" refused "$2"
}

# --- Releasing --------------------------------------------------------------

start 0.0.1
# symbols_from DSYM COMMIT — these crash symbols are of that commit, with nothing else inside.
symbols_from() {
  grep -Fxq "symbols from $(git rev-parse "$2")" "$1/Contents/Resources/DWARF/Chidori" && [[ "$(ls "$1")" == Contents ]]
}
current_symbols() { [[ -f "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM/Contents/Resources/DWARF/Chidori" ]]; }
first_release() {
  is_installed 0.0.1 && kept "" && is_released 0.0.1 && nothing_left && current_symbols &&
    grep -Fxq "symbols from $(git rev-parse HEAD)" "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM/Contents/Resources/DWARF/Chidori"
}
check "the first release" first_release
app_is_built() {
  plist_has "$app" io.github.chidori-photo.chidori && plist_has "$app" 7 &&
    plist_has "$app" "$(git rev-parse HEAD)" &&
    grep -Fxq "built from $(git rev-parse HEAD)" "$app/Contents/MacOS/Chidori" &&
    called "xcrun --show-sdk-version" && called "vtool -show-build" &&
    called "codesign --force --sign $identity" && ! grep -q '@[A-Z_]*@' "$app/Contents/Info.plist"
}
check "the app says what it was built from, records its SDK and is signed" app_is_built
has_icon() {
  local compiled
  compiled="compiled from $(cd "$root/Assets/AppIcon/Chidori.icon" && find . -type f -exec cksum {} + | sort)"
  # Without the name, macOS ignores the compiled icon.
  [[ "$(plutil -extract CFBundleIconName raw -o - "$app/Contents/Info.plist")" == Chidori &&
    "$(cat "$app/Contents/Resources/Assets.car")" == "$compiled" ]] &&
    called "--platform macosx" &&
    called "--minimum-deployment-target $(plutil -extract LSMinimumSystemVersion raw -o - "$app/Contents/Info.plist")"
}
check "the app has its icon, compiled for its oldest macOS" has_icon
icon_is_signed() { [[ "$(cat "$work/signed")" == Assets.car ]]; }
check "the signature covers the icon, and nothing else is in the app's resources" icon_is_signed
# The commit is years older, and the Mac isn't in the time zone of the date.
land_long_ago() { GIT_AUTHOR_DATE="2001-02-03T04:05:06Z" GIT_COMMITTER_DATE="2001-02-03T04:05:06Z" land; }
says_when_it_was_made() {
  local made
  made=$(plutil -extract ChidoriReleaseDate raw -o - "$app/Contents/Info.plist") &&
    [[ "$made" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] &&
    [[ ! "$made" < "$earliest" && ! "$made" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]]
}
start
land_long_ago
earliest=$(date -u +%Y-%m-%dT%H:%M:%SZ)
TZ=UTC-14 run 0.0.1
check "the app says when it was made, in UTC" says_when_it_was_made
only_a_release_builds_it() {
  ! bash scripts/build-app.sh 0.0.2 HEAD "$identity" "$work/other.app" 2>/dev/null && [[ ! -e "$work/other.app" ]]
}
check "nothing but a release builds the app" only_a_release_builds_it

CATALOG_NUMBER=11 start 0.0.1 0.0.2
backup=$(ls "$releases/0.0.1/"*.sqlite 2>/dev/null || true)
update_keeps_the_old_version() {
  is_installed 0.0.2 && kept 0.0.1 && plist_has "$releases/0.0.1/Chidori.app" 0.0.1 &&
    [[ "$(basename "$backup")" == chidori-0.0.1-catalog-v10-*.sqlite ]] &&
    [[ "$(labels_in "$backup")" == "added in 0.0.1" ]] && is_released 0.0.2 &&
    [[ "$(ls "$releases/0.0.1" | wc -l)" -eq 3 ]] &&
    grep -Fxq "symbols from $(git rev-parse HEAD~1)" "$releases/0.0.1/Chidori.app.dSYM/Contents/Resources/DWARF/Chidori" &&
    grep -Fxq "symbols from $(git rev-parse HEAD)" "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM/Contents/Resources/DWARF/Chidori"
}
check "the replaced version is kept with a backup and its symbols" update_keeps_the_old_version
check "the GitHub release names the catalog number" called "--notes Catalog v11."

# --- Choosing the version ---------------------------------------------------

start
land
run
check "the first release without a number is 0.0.1" first_release

start 0.0.9
land
run
next_after_installed() { [[ $status == 0 ]] && is_installed 0.0.10 && kept 0.0.9 && is_released 0.0.10; }
check "without a number, the last part goes up by one" next_after_installed
before=$(snapshot)
run
nothing_new() { [[ $status == 0 && "$(snapshot)" == "$before" && "$(git tag --list | wc -l)" -eq 2 ]] && ! called "just "; }
check "without a number and without a new commit, nothing is released" nothing_new

# Only a fetch knows this tag. It is newer than the installed version.
git tag v0.2.3 HEAD~1
git push --quiet origin v0.2.3
git tag --delete v0.2.3 >/dev/null
land
run
next_after_tag() { [[ $status == 0 ]] && is_installed 0.2.4; }
check "without a number, tags on GitHub count too" next_after_tag

land
FAIL="git push*" run
before=$(snapshot)
run
finishes_without_number() { [[ $status == 0 && "$(snapshot)" == "$before" ]] && is_released 0.2.5 && ! called "just "; }
check "without a number, a release that wasn't published is finished" finishes_without_number

# --- Refusing ---------------------------------------------------------------

start 0.0.2 0.0.9
land
touch untracked
refuses "an untracked file" "uncommitted changes" 0.0.10
git config status.showUntrackedFiles no
refuses "an untracked file that git is set not to show" "uncommitted changes" 0.0.10
git config --unset status.showUntrackedFiles
rm -f untracked
echo changed >> scripts/Info.plist
refuses "a changed file" "uncommitted changes" 0.0.10
git checkout --quiet -- .

git commit --quiet --allow-empty -m unmerged
refuses "a commit that isn't on main" "isn't the latest origin/main" 0.0.10
git push --quiet origin HEAD:main
git reset --quiet --hard HEAD~1
# Pushing moved origin/main here too. Set it back, so that only a fetch knows.
git update-ref refs/remotes/origin/main HEAD
refuses "a commit that main has moved past" "isn't the latest origin/main" 0.0.10
git reset --quiet --hard "$(git ls-remote origin refs/heads/main | cut -f 1)"

for version in 0.0.9 0.0.8 0.0.1; do
  refuses "$version after 0.0.9" "0.0.9" "$version"
done
for version in v0.0.10 0.0 0.0.10-beta 0.0.010 ../0.0.10; do
  refuses "the version '$version'" "three numbers" "$version"
done

# Someone else's tag, which only a fetch knows.
git tag v0.1.0
git push --quiet origin v0.1.0
git tag --delete v0.1.0 >/dev/null
before=$(snapshot)
run 0.0.10
older_than_remote_tag() { [[ $status != 0 && "$output" == *0.1.0* && "$(snapshot)" == "$before" ]]; }
check "a version older than a tag on GitHub" older_than_remote_tag
git push --quiet origin :refs/tags/v0.1.0
git tag --delete v0.1.0 >/dev/null 2>&1 || true

git config --unset chidori.signingIdentity
refuses "no certificate name" "chidori.signingIdentity" 0.0.10
git config chidori.signingIdentity "chidori"
refuses "a certificate that isn't there" "No signing certificate" 0.0.10
git config chidori.signingIdentity "$identity"

sed 's/chidori-photo.chidori"/chidori-photo.other"/' Sources/ChidoriApp/App/AppBuild.swift > "$work/AppBuild.swift"
cp "$work/AppBuild.swift" Sources/ChidoriApp/App/AppBuild.swift
git commit --quiet -am "another identifier"
git push --quiet origin main
refuses "a bundle identifier the app doesn't know" "bundle identifier" 0.0.10
git revert --no-edit HEAD >/dev/null
git push --quiet origin main

mv "$app" "$work/moved.app"
refuses "a catalog without an installed app" "isn't installed" 0.0.10
mv "$work/moved.app" "$app"

# Installed, but its catalog isn't where the release looks.
start 0.0.1
land
rm -rf "$CHIDORI_RELEASE_SUPPORT/Chidori"
refuses "an installed app without a catalog" "there is no catalog at $catalog" 0.0.2
check "an installed app without a catalog: nothing is checked or built" eval '! called "just "'

# The file is there, but the labels aren't in it. SQLite must not open it: it
# would delete the changes left next to an empty file. So `snapshot`, which opens
# it, can't be used here.
bytes() { (cd "$CHIDORI_RELEASE_SUPPORT/Chidori" && find . -type f -exec cksum {} \; | sort); }
left_alone() {
  [[ $status != 0 && "$output" == *"$1"*"Restore a backup from the NAS"* && "$(bytes)" == "$before" ]] &&
    ! called "just " && is_installed 0.0.1 && [[ ! -e "$releases" ]] &&
    ! git show-ref --quiet refs/tags/v0.0.2 && nothing_left
}
for problem in "is empty" "has only SQLite's header" "has no migration" "is damaged"; do
  start 0.0.1
  land
  rm -f "$catalog"*
  text="the catalog at $catalog is empty"
  case $problem in
    "is empty") : > "$catalog" ;;
    "has only SQLite's header") sqlite3 "$catalog" "PRAGMA journal_mode = WAL" >/dev/null ;;
    "has no migration") sqlite3 "$catalog" "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)" ;;
    "is damaged") head -c 8192 /dev/zero | tr '\0' x > "$catalog"; text="the catalog at $catalog can't be read" ;;
  esac
  echo "left over" > "$catalog-wal"
  before=$(bytes)
  run 0.0.2
  check "the catalog $problem" left_alone "$text"
done

# The Mac stopped before SQLite moved the first changes into the catalog's file.
start 0.0.1
land
sqlite3 "$catalog" "PRAGMA wal_checkpoint(TRUNCATE)" >/dev/null
mkdir "$work/stopped"
rm -f "$catalog"*
sqlite3 "$catalog" "
  PRAGMA journal_mode = WAL;
  CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
  INSERT INTO grdb_migrations VALUES ('v10_newest');" ".shell cp \"$catalog\" \"$catalog-wal\" \"$work/stopped/\"" >/dev/null
rm -f "$catalog"*
cp "$work/stopped/"* "$(dirname "$catalog")/"
run 0.0.2
check "a catalog that is still in SQLite's write-ahead log" eval '[[ $status == 0 ]] && is_installed 0.0.2'

# The app ignores $HOME, so a catalog there isn't the one to back up. If the
# release takes it anyway, it ends at the check.
start 0.0.1
land
mkdir -p "$work/account" "$HOME/Library/Application Support/Chidori"
touch "$HOME/Library/Application Support/Chidori/catalog.sqlite"
account=$(cd "$work/account" && pwd -P)
CHIDORI_RELEASE_SUPPORT="" FAIL="just check*" refuses "a catalog only in another \$HOME" \
  "there is no catalog at $account/Library/Application Support/Chidori/catalog.sqlite" 0.0.2
rm -rf "$HOME/Library"

# --- Failing ----------------------------------------------------------------

# Three kept versions, so that a failure could lose one.
start 0.0.1 0.0.2 0.0.3 0.0.4
land
fails() { FAIL=$2 refuses "$1" "$3" 0.0.5; }
fails "the fetch fails" "git fetch*" "git failed"
fails "the check fails" "just check*" "just failed"
fails "the build fails" "just build-release*" "just failed"
NO_DSYM=yes refuses "a build without crash symbols" "made no Chidori.dSYM" 0.0.5
fails "compiling the icon fails" "xcrun actool*" "xcrun failed"
NO_ICON=yes refuses "actool succeeds without making an icon" "made no Assets.car" 0.0.5
VTOOL_FAIL=yes refuses "vtool fails" "vtool failed" 0.0.5
VTOOL_SDK=27.2 refuses "the binary records another SDK" "SDK 27.2" 0.0.5
VTOOL_MINOS=26.1 refuses "the binary records another minimum macOS" "minimum macOS 26.1" 0.0.5
fails "signing fails" "codesign --force*" "codesign failed"
fails "the signature is wrong" "codesign --verify*" "codesign failed"
fails "looking for an open chidori fails" "lsappinfo*" "lsappinfo failed"
fails "the backup fails" "sqlite3*.backup*" "sqlite3 failed"
fails "the backup is damaged" "sqlite3*integrity_check*" "backup is damaged"
EMPTY_BACKUP=yes refuses "the backup is empty" "backup is damaged" 0.0.5
fails "keeping the old app fails" "mv $app *" "mv failed"
PARTIAL=yes fails "keeping the old app fails halfway" "mv $app *" "mv failed"
fails "installing the new app fails" "mv $TMPDIR/*/Chidori.app $app" "mv failed"
PARTIAL=yes fails "installing the new app fails halfway" "mv $TMPDIR/*/Chidori.app $app" "mv failed"

start 0.0.1
rm -rf "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM"
mkdir -p "$releases"
land
FAIL="mv $TMPDIR/*/Chidori.app $app" refuses "a failure installing after a version without crash symbols" "mv failed" 0.0.2
run 0.0.2
without_old_symbols() {
  [[ $status == 0 ]] && is_installed 0.0.2 && [[ ! -e "$releases/0.0.1/Chidori.app.dSYM" ]] &&
    current_symbols && [[ "$(ls "$releases/0.0.1" | wc -l)" -eq 2 ]]
}
check "a release from a version without crash symbols keeps the new ones" without_old_symbols

echo 'touch untracked' > "$work/during-check"
refuses "a file added during the check" "changed during the release" 0.0.5
rm -f untracked
git config status.showUntrackedFiles no
refuses "a file added during the check that git is set not to show" "changed during the release" 0.0.5
git config --unset status.showUntrackedFiles
rm -f untracked
echo 'git commit --quiet --allow-empty -m new' > "$work/during-check"
refuses "a commit added during the check" "changed during the release" 0.0.5
git reset --quiet --hard HEAD~1
rm "$work/during-check"

for _ in 1 2 3; do echo open >> "$work/open"; done
refuses "chidori stays open" "still open" 0.0.5
: > "$work/open"

echo open > "$work/open"
INPUT=$'\n' run 0.0.5
asked_to_quit() {
  [[ $status == 0 && "$output" == *"Quit it"*"$1"* ]] && is_installed "$2" && called .backup
}
check "chidori is open until I quit it" asked_to_quit "Backing up" 0.0.5
land
printf 'closed\nopen\n' > "$work/open"
INPUT=$'\n' run 0.0.6
check "I open chidori again during the backup" asked_to_quit "Installed" 0.0.6

# Another release of 0.0.3 finishes while 0.0.2 is being checked.
start 0.0.1
land
cat > "$work/during-check" <<'SH'
kept="$CHIDORI_RELEASE_SUPPORT/Chidori Releases/0.0.1"
app="$CHIDORI_RELEASE_APPLICATIONS/Chidori.app"
mkdir -p "$kept"
cp -R "$app" "$kept/"
sed 's/>0\.0\.1</>0.0.3</' "$kept/Chidori.app/Contents/Info.plist" > "$app/Contents/Info.plist"
SH
run 0.0.2
other_release_wins() {
  [[ $status != 0 && "$output" == *"Another version of chidori was installed"* ]] &&
    is_installed 0.0.3 && kept 0.0.1 && [[ ! -e "$releases/0.0.1/Chidori.app/Chidori.app" ]] &&
    ! git show-ref --quiet refs/tags/v0.0.2 && nothing_left
}
check "another release finishes during this one" other_release_wins
rm "$work/during-check"

start 0.0.1
land
AFTER="mv $TMPDIR/*/Chidori.app $app" run 0.0.2
interrupted_after_new_app() {
  [[ $status != 0 ]] && is_installed 0.0.2 && plist_has "$releases/0.0.1/Chidori.app" 0.0.1 &&
    ls "$releases/0.0.1/"*.sqlite >/dev/null && ! git show-ref --quiet refs/tags/v0.0.2 && nothing_left
}
check "a stop just after moving the new app keeps the old version" interrupted_after_new_app

start 0.0.1
mkdir -p "$releases"
land
AFTER="mv $app *" refuses "a stop just after moving the old app" "" 0.0.2

# Crash symbols are worth less than an installation: without them it goes on.
symbols="$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM"
released_without_symbols() {
  [[ $status == 0 && "$output" == *"$1"* ]] && is_installed 0.0.2 && is_released 0.0.2 && nothing_left &&
    plist_has "$releases/0.0.1/Chidori.app" 0.0.1 && ls "$releases/0.0.1/"*.sqlite >/dev/null
}
for step in "mv $symbols *" "mv $TMPDIR/*.app.dSYM*"; do
  start 0.0.1
  land
  PARTIAL=yes FAIL=$step run 0.0.2
  check "'${step//$work\//}' fails halfway" released_without_symbols "Couldn't keep all crash symbols"
  check "'${step//$work\//}' fails halfway: no symbols inside others" eval '[[ ! -e "$symbols/Chidori.app.dSYM" ]]'
  land
  run 0.0.3
  check "the release after '${step//$work\//}' failed keeps its symbols" symbols_from "$symbols" HEAD
done
start 0.0.1
land
FAIL="dwarfdump*" run 0.0.2
unknown_symbols() {
  released_without_symbols "Removed $symbols" && [[ ! -e "$releases/0.0.1/Chidori.app.dSYM" ]] && symbols_from "$symbols" HEAD
}
check "crash symbols whose version can't be read aren't kept" unknown_symbols

start 0.0.1
land
echo 'rm -rf "$CHIDORI_RELEASE_SUPPORT/Chidori"' > "$work/during-check"
run 0.0.2
catalog_disappeared() {
  [[ $status != 0 && "$output" == *"there is no catalog at $catalog"* && ! -e "$catalog" && ! -e "$releases" ]] &&
    called "just check" && is_installed 0.0.1 && ! git show-ref --quiet refs/tags/v0.0.2 && nothing_left
}
check "the catalog disappears during the check" catalog_disappeared
rm "$work/during-check"

# --- The check that just merge has passed -------------------------------------

# passed COMMIT — the note that `just merge` leaves after testing these files.
note="$CHIDORI_MERGE_DIR/passed"
passed() {
  printf '%s\n' "2026-12-26 14:05" "$(git rev-parse "$1^{tree}")" "26D1" "Xcode 27.3" "Build version 27X1" "Swift 6.4" \
    "ffmpeg version 9.1" "ffprobe version 9.1" > "$note"
}
# change — merges a commit that changes a file, unlike land.
change() {
  echo "$RANDOM $(git rev-parse HEAD)" > Sources/changed
  git add Sources/changed
  land
}

start 0.0.1
change
passed HEAD
# Squashing makes another commit of the same files.
git commit --quiet --amend -m squashed
git push --quiet --force origin main
# Xcode leaves this in a checkout that it opened. It doesn't change what is built.
mkdir -p .swiftpm/xcode
touch .swiftpm/xcode/state
run 0.0.2
check_left_out() {
  [[ $status == 0 && "$output" == *"Left out just check"*"2026-12-26 14:05"* ]] && ! called "just check" &&
    called "just build-release" && called "codesign --verify" && called .backup && is_installed 0.0.2 &&
    kept 0.0.1 && is_released 0.0.2 && nothing_left
}
check "the files that just merge has tested aren't checked again, but all else is done" check_left_out
# Both then get the next build slots, and a benchmark makes way for them (slot.sh).
check "the check and the build go before others that wait for a slot" \
  test "$(sort -u "$work/nice" | paste -sd ' ' -)" = "build-release nice=0 check nice=0"

checked() { [[ $status == 0 && "$output" != *"Left out"* ]] && called "just check" && is_installed "$1"; }
# checks_after NAME CODE — runs the code after a note that fits, and then the check
# must run. Settings before the call hold for the release too.
patch=2
checks_after() {
  patch=$((patch + 1))
  change
  passed HEAD
  eval "$2"
  run "0.0.$patch"
  check "the check runs: $1" checked "0.0.$patch"
}
checks_after "there is no note" 'rm "$note"'
checks_after "main has other files since" change
checks_after "only documents changed since" 'mkdir -p docs; echo new > docs/new.md; git add docs; land'
XCODE=27X2 checks_after "another build of Xcode" :
MACOS=26D2 checks_after "another build of macOS" :
SWIFT=6.5 checks_after "another Swift with the same Xcode" :
ffmpeg_version=9.2 checks_after "another ffmpeg" :
ffprobe_version=9.2 checks_after "another ffprobe" :
FAIL="ffprobe*" checks_after "ffprobe was removed" :
# Even if the note is from a Mac without it.
FAIL="ffprobe*" checks_after "ffprobe is missing in the note too" 'sed "\$d" "$note" > "$note.new"; mv "$note.new" "$note"'
checks_after "the note is empty" ': > "$note"'
checks_after "the note ends too early" 'head -n 3 "$note" > "$note.new"; mv "$note.new" "$note"'
checks_after "the note can't be read" 'rm "$note"; mkdir "$note"'
rmdir "$note"
# `git status` doesn't show these, but they would be in the app.
checks_after "a package that is edited here" 'mkdir -p Packages/Other; echo edited > Packages/Other/file'
rm -r Packages
checks_after "a source file that git ignores" 'mkdir -p Sources/build; echo ignored > Sources/build/file.swift'
rm -r Sources/build
checks_after "a package that is replaced by another here" 'mkdir -p .swiftpm/configuration; echo other > .swiftpm/configuration/mirrors.json'
rm -r .swiftpm
for flag in assume-unchanged skip-worktree; do
  checks_after "a changed file that git doesn't look at ($flag)" "git update-index --$flag Sources/changed; echo edited > Sources/changed"
  git update-index "--no-$flag" Sources/changed
  git checkout --quiet -- Sources/changed
done
# A new file that the first look at the checkout came too early for.
change
passed HEAD
echo 'touch Sources/new.swift' > "$work/before-check"
run 0.0.90
new_file_is_checked() {
  [[ $status != 0 && "$output" == *"changed during the release"* && "$output" != *"Left out"* ]] && called "just check"
}
check "the check runs: a new file right before it" new_file_is_checked
rm "$work/before-check" Sources/new.swift
rm -f "$note"

# --- Finishing a release ----------------------------------------------------

only_published() {
  [[ $status == 0 && "$(snapshot)" == "$before" ]] && is_released 0.0.2 &&
    ! called "just " && ! called "codesign" && ! called ".backup"
}
for step in "git tag --annotate*" "git push*" "gh repo view*" "gh release create*"; do
  start 0.0.1
  land
  FAIL=$step run 0.0.2
  before=$(snapshot)
  installed_but_not_published() {
    [[ $status != 0 && "$output" == *"just release 0.0.2"* ]] && is_installed 0.0.2 && kept 0.0.1
  }
  check "'$step' fails after installing" installed_but_not_published
  run 0.0.2
  check "running it again after '$step' failed only publishes" only_published
done
run 0.0.2
check "running it again after everything worked changes nothing" only_published

start 0.0.1
land
FAIL="git push*" run 0.0.2
git commit --quiet --allow-empty -m newer
git push --quiet origin main
refuses "finishing a release from another commit" "from another commit" 0.0.2
git reset --quiet --hard HEAD~1
before=$(snapshot)
run 0.0.2
check "finishing a release after main moved on" only_published
git reset --quiet --hard "$(git ls-remote origin refs/heads/main | cut -f 1)"

# chidori wasn't opened yet, so it has no catalog. Publishing doesn't need one.
start
land
FAIL="git push*" run 0.0.1
before=$(snapshot)
run 0.0.1
published_without_catalog() {
  [[ $status == 0 && "$(snapshot)" == "$before" && ! -e "$catalog" ]] && is_released 0.0.1 && ! called "just "
}
check "finishing the first release before chidori was opened" published_without_catalog

start 0.0.1
land
FAIL="git tag --annotate*" run 0.0.5
git tag v0.0.5 HEAD~1
refuses "the tag belongs to another commit" "another commit" 0.0.5
git tag --delete v0.0.5 >/dev/null
land
refuses "a version older than an installed one without a tag" "0.0.5" 0.0.3
mkdir "$releases/0.0.5"
mv "$app" "$releases/0.0.5/"
mv "$releases/0.0.1/Chidori.app" "$app"
refuses "a version older than a kept one without a tag" "0.0.5" 0.0.3

# --- Kept versions ----------------------------------------------------------

start 0.0.8 0.0.9 0.0.10 0.0.11
mkdir -p "$releases/notes" "$releases/0.0.7-mine"
echo mine > "$releases/notes/file"
echo mine > "$CHIDORI_RELEASE_SUPPORT/mine"
land
run 0.0.12
oldest_removed() {
  is_installed 0.0.12 && kept "0.0.10 0.0.11 0.0.7-mine 0.0.9 notes" &&
    [[ -e "$releases/notes/file" && -e "$CHIDORI_RELEASE_SUPPORT/mine" ]] &&
    ls "$releases/0.0.9/"*.sqlite >/dev/null && [[ -d "$releases/0.0.9/Chidori.app" ]] &&
    [[ -d "$releases/0.0.9/Chidori.app.dSYM" ]] && [[ ! -e "$releases/0.0.8" ]]
}
check "only the fourth-oldest version, its backup and its symbols are removed" oldest_removed

echo mine > "$releases/0.0.9/mine"
land
run 0.0.13
my_file_stays() { [[ $status == 0 && "$(ls "$releases/0.0.9")" == mine ]]; }
check "a file I put beside an old version stays" my_file_stays

# release_all VERSION... — releases each in turn, without starting over.
release_all() {
  local version
  for version in "$@"; do
    land
    run "$version"
    if [[ $status != 0 ]]; then return; fi
  done
}
# The installed version changes the catalog when it is first opened.
change_catalog() { sqlite3 "$catalog" "INSERT INTO grdb_migrations VALUES ('v$1_change')"; }

start 0.0.1 0.0.2
change_catalog 11
release_all 0.0.3 0.0.4 0.0.5 0.0.6 0.0.7
from_before_a_change() {
  [[ $status == 0 ]] && kept "0.0.1 0.0.4 0.0.5 0.0.6" && plist_has "$releases/0.0.1/Chidori.app" 0.0.1 &&
    [[ "$(labels_in "$releases/0.0.1/"chidori-0.0.1-catalog-v10-*.sqlite)" == "added in 0.0.1" ]]
}
check "the last version before the catalog changed stays with its backup, however many follow" from_before_a_change

change_catalog 12
release_all 0.0.8
change_catalog 13
release_all 0.0.9 0.0.10 0.0.11 0.0.12
from_before_two_changes() {
  [[ $status == 0 ]] && kept "0.0.10 0.0.11 0.0.6 0.0.7 0.0.9" &&
    ls "$releases/0.0.6/"*-catalog-v11-*.sqlite "$releases/0.0.7/"*-catalog-v12-*.sqlite >/dev/null
}
check "only those before the two newest changes of the catalog stay" from_before_two_changes

FAIL="sort -rn" release_all 0.0.13
none_removed() {
  [[ $status == 0 && "$output" == *"none was removed"* ]] && kept "0.0.10 0.0.11 0.0.12 0.0.6 0.0.7 0.0.9"
}
check "no version is removed while nobody knows which catalog each one has" none_removed

# I go back by hand from 0.0.5 to 0.0.3, which then has the last backup before the change.
start 0.0.1 0.0.2
change_catalog 20
release_all 0.0.3 0.0.4 0.0.5
mkdir "$releases/0.0.5"
mv "$app" "$releases/0.0.5/"
mv "$releases/0.0.3/Chidori.app" "$app"
# The times in the names only tell seconds, and a fast computer makes two backups in one.
for backup in "$releases"/*/*-catalog-v20-*.sqlite; do
  mv "$backup" "${backup%-*}-20260101T000000Z.sqlite"
done
sqlite3 "$catalog" "INSERT INTO labels VALUES ('added after going back')"
release_all 0.0.6
change_catalog 30
release_all 0.0.7 0.0.8 0.0.9 0.0.10
newest_backup_before_a_change() {
  local backups=("$releases/0.0.3/"*-catalog-v20-*.sqlite)
  [[ $status == 0 ]] && kept "0.0.1 0.0.3 0.0.7 0.0.8 0.0.9" &&
    [[ "$(labels_in "${backups[${#backups[@]} - 1]}")" == *"added after going back" ]]
}
check "after going back, the newest backup before a change stays, and not that of the newest version" newest_backup_before_a_change

change_catalog 40
release_all 0.0.11
change_catalog 100
release_all 0.0.12 0.0.13 0.0.14 0.0.15
numbers_in_order() { [[ $status == 0 ]] && kept "0.0.10 0.0.12 0.0.13 0.0.14 0.0.9"; }
check "catalog 100 is newer than 20" numbers_in_order

# Crash symbols that are left over when chidori was never installed or is gone.
start
mkdir -p "$symbols/Contents/Resources/DWARF"
echo "symbols from elsewhere" > "$symbols/Contents/Resources/DWARF/Chidori"
land
FAIL="mv $TMPDIR/*/Chidori.app $app" refuses "a failure installing beside left over crash symbols" "mv failed" 0.0.1
run 0.0.1
left_over_symbols() { first_release && symbols_from "$symbols" HEAD && [[ "$output" == *"Removed $symbols"* ]]; }
check "left over crash symbols are replaced" left_over_symbols

# Going back by hand from 0.0.2 to 0.0.1 without moving any crash symbols.
go_back_with_the_app_only() {
  start 0.0.1 0.0.2
  first=$(git rev-parse HEAD~1)
  mkdir "$releases/0.0.2"
  mv "$app" "$releases/0.0.2/"
  mv "$releases/0.0.1/Chidori.app" "$app"
  land
}
go_back_with_the_app_only
run 0.0.3
own_symbols_stay() {
  [[ $status == 0 && "$output" == *"Removed $symbols"* ]] && is_installed 0.0.3 &&
    symbols_from "$releases/0.0.1/Chidori.app.dSYM" "$first" && symbols_from "$symbols" HEAD
}
check "crash symbols of another version don't replace the right ones" own_symbols_stay

go_back_with_the_app_only
rm -r "$releases/0.0.1/Chidori.app.dSYM"
run 0.0.3
no_wrong_symbols() {
  [[ $status == 0 && "$output" == *"Removed $symbols"* ]] && is_installed 0.0.3 &&
    plist_has "$releases/0.0.1/Chidori.app" 0.0.1 && [[ ! -e "$releases/0.0.1/Chidori.app.dSYM" ]] && symbols_from "$symbols" HEAD
}
check "crash symbols of another version aren't kept beside the app" no_wrong_symbols

start 0.0.1
mkdir -p "$releases/0.0.1/Chidori.app.dSYM/Contents"
land
run 0.0.2
symbols_not_nested() {
  [[ $status == 0 && "$output" != *"Removed $symbols"* ]] &&
    symbols_from "$releases/0.0.1/Chidori.app.dSYM" HEAD~1 && symbols_from "$symbols" HEAD
}
check "the right crash symbols replace a folder that is in their place" symbols_not_nested

# Going back as docs/RELEASING.md says, from 0.0.4 to the oldest kept version.
start 0.0.1 0.0.2 0.0.3 0.0.4
mkdir "$releases/0.0.4"
mv "$app" "$releases/0.0.4/"
mv "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM" "$releases/0.0.4/Chidori.app.dSYM"
mv "$releases/0.0.1/Chidori.app" "$app"
mv "$releases/0.0.1/Chidori.app.dSYM" "$CHIDORI_RELEASE_SUPPORT/Chidori.dSYM"
land
refuses "a number that was used before going back" "0.0.4" 0.0.4
run 0.0.5
kept_after_going_back() {
  is_installed 0.0.5 && kept "0.0.1 0.0.3 0.0.4" && plist_has "$releases/0.0.1/Chidori.app" 0.0.1 &&
    [[ "$(ls "$releases/0.0.1/"*.sqlite | wc -l)" -ge 1 ]] &&
    [[ "$(labels_in "$(ls "$releases/0.0.1/"*.sqlite | tail -n 1)")" == *"added in 0.0.4" ]] &&
    [[ -d "$releases/0.0.1/Chidori.app.dSYM" ]] && [[ -d "$releases/0.0.4/Chidori.app.dSYM" ]] &&
    current_symbols
}
check "the version I went back to is kept with its crash symbols" kept_after_going_back

start 0.0.1 0.0.2
cp -R "$releases/0.0.1/Chidori.app" "$work/copy.app"
mkdir "$releases/0.0.2"
cp -R "$app" "$releases/0.0.2/"
land
refuses "a copy of the installed version is already kept" "already" 0.0.3

if ((failures > 0)); then
  echo "$failures release test(s) failed" >&2
  exit 1
fi
