#!/usr/bin/env bash
# Build, install, tag and publish a release of chidori on this Mac
# (docs/decisions/0018-versions-and-releases.md, docs/RELEASING.md).
#
# Usage: scripts/release.sh [VERSION]    (for example 0.0.1)
#
# Without a version it takes the next one: 0.0.10 after 0.0.9.
#
# Everything that can fail does so before the installed app changes. If only
# tagging or publishing failed, running it again from the same commit finishes
# the release without installing twice.
set -euo pipefail
# shellcheck source=scripts/checks.sh
. "$(dirname "$0")/checks.sh"

# The tests replace both folders. The catalog's path is the one in
# AppCatalogLocation for a release. The home folder comes from the user database,
# as $HOME may be another one, which the app ignores.
applications=${CHIDORI_RELEASE_APPLICATIONS:-/Applications}
support=${CHIDORI_RELEASE_SUPPORT:-}
if [[ -z "$support" ]]; then
  support="$(eval "cd ~$(id -un) && pwd -P")/Library/Application Support"
fi
app="$applications/Chidori.app"
catalog="$support/Chidori/catalog.sqlite"
# Crash symbols of the installed version, moved beside its app once it is replaced.
dsym="$support/Chidori.dSYM"
# One folder per previous version, with its app and the backups of its catalog.
releases="$support/Chidori Releases"

die() {
  echo "$*" >&2
  exit 1
}

version_pattern='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
version=${1:-}
if (($# > 1)) || [[ -n "$version" && ! "$version" =~ $version_pattern ]]; then
  echo "usage: $0 [VERSION] (three numbers, such as 0.0.1)" >&2
  exit 2
fi

# Print the versions on standard input oldest first, without any other lines.
sort_versions() {
  { grep -E "$version_pattern" || true; } | sort -t . -k 1,1n -k 2,2n -k 3,3n
}

kept_versions() {
  if [[ -d "$releases" ]]; then
    find "$releases" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort_versions
  fi
}

# For each of the three newest catalog numbers in the kept backups, the version with the newest
# backup. The newest number is usually that of the catalog in use. The other two backups are
# the last ones from before a release changed the catalog. The time in the name decides, and
# not the version: after going back, the newest backup belongs to an older one.
# Of two backups from the same second, the newer version's counts, hence the stable sort.
versions_before_changes() {
  local kept old file
  kept=$(kept_versions) || return
  for old in $kept; do
    for file in "$releases/$old/chidori-$old-catalog-v"*.sqlite; do
      if [[ "${file##*/}" =~ -catalog-v([0-9]+)-([0-9]+T[0-9]+Z) ]]; then
        echo "${BASH_REMATCH[2]} ${BASH_REMATCH[1]} $old"
      fi
    done
  done | sort -s -k 1,1 | awk '{ newest[$2] = $3 } END { for (number in newest) print number, newest[number] }' |
    sort -rn | awk 'NR <= 3 { print $2 }'
}

# plist_value APP KEY
plist_value() {
  plutil -extract "$2" raw -o - "$1/Contents/Info.plist"
}

# query DATABASE SQL — the options undo any settings in ~/.sqliterc.
query() {
  sqlite3 -batch -noheader -list "$1" "$2"
}

# The number of a catalog's newest migration: 1 for v1_chosen_folders.
catalog_number() {
  query "$1" "SELECT max(CAST(substr(identifier, 2) AS INTEGER)) FROM grdb_migrations"
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/chidori-release.XXXXXX")
previous="" # The installed version's folder in $releases, once it is needed.
backup=""
old_app_moved=no
new_app_started=no
publishing=no
cleanup() {
  local status=$? new_app_in_place=no
  set +e
  # A second Ctrl-C must not stop this halfway.
  trap '' INT TERM HUP
  # If the new app's move started, $tmp no longer has it and $app exists, the move
  # finished.
  if [[ "$new_app_started" == yes && -e "$app" && ! -e "$tmp/Chidori.app" ]]; then
    new_app_in_place=yes
  fi
  if [[ -n "$previous" && -e "$previous/Chidori.app" ]]; then
    if [[ "$new_app_in_place" == yes ]]; then
      : # The old version was kept before the new app was installed.
    elif [[ "$old_app_moved" == yes || ! -e "$app" ]]; then
      # The new app isn't in place, so restore the old one, dropping any part of the new.
      rm -rf "$app"
      mv "$previous/Chidori.app" "$app" ||
        echo "The installed app is now at $previous/Chidori.app. Move it back to $app." >&2
    else
      # Part of a failed move of the old app, whose original is still in place.
      rm -rf "$previous/Chidori.app"
    fi
  fi
  if [[ -n "$previous" && ! -e "$previous/Chidori.app" ]]; then
    # Without its app there, the old version is still installed.
    if [[ -n "$backup" ]]; then rm -f "$backup" "$backup-journal" "$backup-wal" "$backup-shm"; fi
    rmdir "$previous" 2>/dev/null
  fi
  rm -rf "$tmp"
  if [[ $status != 0 && $publishing == yes ]]; then
    echo "chidori $version is installed, but not fully published. Run \`just release $version\` again from commit $commit to finish." >&2
  fi
}
trap cleanup EXIT

# --- 1. Check ---------------------------------------------------------------

cd "$(dirname "$0")/.."
commit=$(git rev-parse HEAD)
# Without the option, a setting of git can hide new files.
changes=$(git status --porcelain --untracked-files=all)
if [[ -n "$changes" ]]; then
  die "This checkout has uncommitted changes. Commit or remove them first."
fi
git fetch --quiet --tags origin "+refs/heads/main:refs/remotes/origin/main"

installed=""
if [[ -e "$app" ]]; then
  installed=$(plist_value "$app" CFBundleShortVersionString) || die "Can't read the version of $app."
  # It becomes a folder name below.
  [[ "$installed" =~ $version_pattern ]] || die "$app has an unknown version: $installed"
fi

# Installed and kept versions count too: one whose tag failed has no tag.
newest=$({ git tag --list 'v*' | sed 's/^v//'; kept_versions; echo "$installed"; } | sort_versions | tail -n 1)

if [[ -z "$version" ]]; then
  if [[ -n "$installed" && "$(plist_value "$app" ChidoriCommit)" == "$commit" ]]; then
    # Nothing is new since the installed version, but publishing it may have failed.
    version=$installed
  elif [[ -z "$newest" ]]; then
    version=0.0.1
  else
    # Everything up to the last dot, and the number after it plus one.
    version="${newest%.*}.$((${newest##*.} + 1))"
  fi
  echo "No version given, so this is $version."
fi

# --- 5. Tag and publish -----------------------------------------------------

# Do whatever is still missing. This is defined here because a release that was
# already installed skips the steps in between.
publish() {
  publishing=yes
  local tag="v$version" number repo
  number=$(plist_value "$app" ChidoriCatalogNumber)
  if ! git show-ref --verify --quiet "refs/tags/$tag"; then
    git tag --annotate --message "chidori $version, catalog v$number" "$tag" "$commit"
  fi
  if [[ "$(git rev-parse "$tag^{commit}")" != "$commit" ]]; then
    die "The tag $tag exists for another commit."
  fi
  git push --quiet origin "refs/tags/$tag"
  repo=$(gh repo view "$(git remote get-url origin)" --json nameWithOwner --jq .nameWithOwner)
  if ! gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    gh release create "$tag" --repo "$repo" --verify-tag --title "chidori $version" \
      --notes "Catalog v$number." --generate-notes
  fi
  echo "Released chidori $version, catalog v$number."
}

if [[ "$installed" == "$version" ]]; then
  built_from=$(plist_value "$app" ChidoriCommit)
  if [[ "$built_from" != "$commit" ]]; then
    die "chidori $version is already installed, from another commit ($built_from). Check that commit out to finish its release, or use a newer version."
  fi
  echo "chidori $version is already installed. Only publishing it."
  publish
  exit
fi

if [[ "$commit" != "$(git rev-parse refs/remotes/origin/main)" ]]; then
  die "This commit isn't the latest origin/main. Check that out first."
fi

if [[ "$version" == "$newest" ||
  "$(printf '%s\n' "$version" "$newest" | sort_versions | tail -n 1)" != "$version" ]]; then
  die "$version isn't newer than $newest."
fi

if [[ -z "$installed" && -e "$catalog" ]]; then
  die "chidori isn't installed, but there is a catalog at $catalog. Don't delete it: it may hold your labels. See \"If chidori is missing from Applications\" in docs/RELEASING.md."
fi
if [[ -n "$installed" && -e "$releases/$installed/Chidori.app" ]]; then
  die "There is already a chidori $installed at $releases/$installed. Remove that copy first; the installed one will be kept there."
fi
# Print what is wrong with the catalog's file, or nothing. It looks at a copy, as
# the app does: SQLite makes an empty file a new database and then deletes the
# changes left next to it.
catalog_problem() {
  local copy="$tmp/look/catalog.sqlite" suffix
  if [[ ! -e "$catalog" ]]; then echo "there is no catalog at $catalog"; return; fi
  mkdir -p "$tmp/look"
  rm -f "$copy"*
  for suffix in "" -wal -journal; do
    if [[ -n "$suffix" && ! -e "$catalog$suffix" ]]; then continue; fi
    # -c shares the blocks on the disk instead of copying them. Only macOS has it.
    if ! cp -c "$catalog$suffix" "$copy$suffix" 2>/dev/null && ! cp "$catalog$suffix" "$copy$suffix"; then
      echo "the catalog at $catalog can't be read"
      return
    fi
  done
  if ! query "$copy" "SELECT count(*) FROM sqlite_master" >/dev/null; then
    echo "the catalog at $catalog can't be read"
  # Without the table this is an error, and without a migration in it nothing.
  elif [[ -z "$(catalog_number "$copy" 2>/dev/null)" ]]; then
    echo "the catalog at $catalog is empty"
  fi
}

# Looking in the wrong place, or a lost catalog, must not pass for a new one: the
# new version could change the real catalog without a backup.
require_catalog() {
  local problem
  if [[ -z "$installed" ]]; then return; fi
  problem=$(catalog_problem)
  if [[ -n "$problem" ]]; then
    die "chidori $installed is installed, but $problem. Nothing was installed. If you have never opened chidori, open it once, quit it and start again. Otherwise don't open it: see \"Restore a backup from the NAS\" in docs/RELEASING.md."
  fi
}
require_catalog

if ! identity=$(git config chidori.signingIdentity) || [[ -z "$identity" ]]; then
  die "No signing certificate is set. Run: git config chidori.signingIdentity \"<certificate name>\" (docs/RELEASING.md)"
fi
# macOS keeps permissions such as NAS access only for the same certificate.
identities=$(security find-identity -p codesigning)
if [[ "$identities" != *"\"$identity\""* ]]; then
  die "No signing certificate is named \"$identity\". See docs/RELEASING.md."
fi

# Whether `just merge` noted that these very files passed the check, with the tools
# this Mac has now. Anything else, also a note that can't be read, means no.
passed_already() {
  local used text extra unseen
  # `git status` doesn't show what .gitignore names, such as a package that is edited
  # here or replaced by another, but it would be in the app, and nobody tested it. So
  # this lists all files that aren't in the commit.
  extra=$(git ls-files --others -- Sources Packages .swiftpm/configuration) && [[ -z "$extra" ]] &&
    # Nor does it show changes to files marked assume-unchanged or skip-worktree. All
    # others have an H here.
    unseen=$(git ls-files -v | sed '/^H /d') && [[ -z "$unseen" ]] &&
    used=$(tools) && text=$(cat "$note" 2>/dev/null) &&
    [[ "${text#*$'\n'}" == "$(git rev-parse "$commit^{tree}")"$'\n'"$used" ]] &&
    passed=${text%%$'\n'*}
}
if passed_already; then
  echo "Left out just check: just merge passed it on $passed for the same files, with the same tools and without skipped tests."
else
  # A missing ffmpeg must fail the video tests, never skip them.
  CHIDORI_NICE=0 CHIDORI_REQUIRE_FFMPEG=1 just check
fi

# --- 2. Build and sign ------------------------------------------------------

CHIDORI_RELEASING=yes bash scripts/build-app.sh "$version" "$commit" "$identity" "$tmp/Chidori.app"
identifier=$(plist_value "$tmp/Chidori.app" CFBundleIdentifier)

# The check and the build take minutes and read the files of this checkout.
changes=$(git status --porcelain --untracked-files=all)
if [[ -n "$changes" || "$(git rev-parse HEAD)" != "$commit" ]]; then
  die "The checkout changed during the release. Start again."
fi

# --- 3. Back up the catalog -------------------------------------------------

wait_until_closed() {
  local running
  while true; do
    # Separate from the test below, so that a failure here stops the release.
    running=$(lsappinfo find "bundleid=$identifier")
    if [[ -z "$running" ]]; then return; fi
    echo "chidori is open. Quit it, then press Return."
    read -r || die "chidori is still open. Quit it, then start again."
  done
}

wait_until_closed
# The check and the build took minutes. If another release finished meanwhile,
# moving the app would put it inside the copy that release kept.
now_installed=""
if [[ -e "$app" ]]; then now_installed=$(plist_value "$app" CFBundleShortVersionString); fi
if [[ "$now_installed" != "$installed" || (-n "$installed" && -e "$releases/$installed/Chidori.app") ]]; then
  die "Another version of chidori was installed during the release. Start again."
fi
# The catalog can be gone by now too.
require_catalog
if [[ -n "$installed" ]]; then
  previous="$releases/$installed"
  mkdir -p "$previous"
  number=$(catalog_number "$catalog")
  name="chidori-$installed-catalog-v$number-$(date -u +%Y%m%dT%H%M%SZ).sqlite"
  backup="$previous/$name"
  echo "Backing up the catalog..."
  # From inside the folder, so its path needs no quoting for SQLite.
  (cd "$previous" && query "$catalog" ".backup $name")
  # The copy uses SQLite's write-ahead log like the catalog, which would leave
  # two more files beside it whenever it is opened. Make it a single file.
  # macOS's SQLite keeps one of them then, although it no longer means anything.
  query "$backup" "PRAGMA journal_mode = DELETE" >/dev/null
  rm -f "$backup-shm"
  # An empty database passes the integrity check, so compare the number too.
  if [[ "$(query "$backup" "PRAGMA integrity_check")" != ok ||
    "$(catalog_number "$backup")" != "$number" ]]; then
    die "The backup is damaged. Nothing was installed."
  fi
fi

# --- 4. Install -------------------------------------------------------------

wait_until_closed
# Both moves only rename a folder, because all of these are on the Mac's own
# disk. If the second one fails, `cleanup` moves the old app back.
if [[ -n "$installed" ]]; then
  mv "$app" "$previous/Chidori.app"
  old_app_moved=yes
fi
new_app_started=yes
if ! mv "$tmp/Chidori.app" "$app"; then
  rm -rf "$app"
  die "Can't install the new app."
fi
echo "Installed chidori $version."

# Print the UUID that an executable shares with its crash symbols, or nothing.
uuid() {
  dwarfdump --uuid "$1" 2>/dev/null | awk '{ print $2 }'
}
# Crash symbols are worth less than an installation. So they move only now, when a
# failure has nothing to undo, and never stop the release. `mv` would put them inside a
# folder that is in their place, so that has to be gone first.
keep_symbols() {
  local found
  if [[ -e "$dsym" ]]; then
    found=$(uuid "$dsym/Contents/Resources/DWARF/Chidori")
    # They are another version's after going back by hand or an interrupted release.
    if [[ -n "$found" && "$found" == "$(uuid "$previous/Chidori.app/Contents/MacOS/Chidori")" ]]; then
      rm -rf "$previous/Chidori.app.dSYM" && mv "$dsym" "$previous/Chidori.app.dSYM"
    else
      rm -rf "$dsym" && echo "Removed $dsym: these crash symbols don't belong to the replaced version."
    fi
  fi
  [[ ! -e "$dsym" ]] && mv "$tmp/Chidori.app.dSYM" "$dsym"
}
keep_symbols || echo "Couldn't keep all crash symbols. chidori itself is installed." >&2

# Keep the version just replaced, even if it is an old one I went back to, the two newest
# others, and those from before the catalog changed. Remove only what a release put there.
if [[ -n "$installed" ]]; then
  # Without knowing which ones those are, nothing may go.
  if before_changes=$(versions_before_changes); then
    kept_versions |
      awk -v replaced="$installed" -v also="${before_changes//$'\n'/ }" '
        BEGIN { split(also, a, " "); for (i in a) keep[a[i]] = 1 }
        $0 != replaced { v[++n] = $0 }
        END { for (i = 1; i <= n - 2; i++) if (!(v[i] in keep)) print v[i] }' |
      while read -r old; do
        rm -rf "$releases/$old/Chidori.app"
        rm -rf "$releases/$old/Chidori.app.dSYM"
        rm -f "$releases/$old/chidori-$old-catalog-v"*.sqlite
        rmdir "$releases/$old" || echo "Left your own files in $releases/$old."
      done || echo "Couldn't remove an old version from $releases. The next release tries again." >&2
  else
    echo "Couldn't read which catalog the kept versions have, so none was removed." >&2
  fi
fi

publish
