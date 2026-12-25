# Common chidori recipes for humans and coding agents.
# Run `just --list` (or just `just`) to see everything.
#
# Recipes that build or test run in one of three slots for the whole Mac, with a
# time limit in seconds; benchmarks take all three (scripts/slot.sh). In a
# terminal and on hosted CI nothing waits.

slot := "bash scripts/slot.sh"

# List available recipes.
default:
    @just --list

# Build the production package (debug). Fails if Package.resolved is out of
# date; run `swift package resolve` after changing dependencies.
build:
    @{{slot}} 900 swift build --force-resolved-versions

# Build the production package (release).
build-release:
    @{{slot}} 900 swift build -c release --force-resolved-versions

# It also fails when a test process quits before its tests are done.
# Run the production Swift Testing suite; arguments go to `swift test`.
[positional-arguments]
test *args:
    @{{slot}} 600 bash scripts/run-tests.sh "$@"

# Build and test the production package; preferred check before committing.
check:
    @{{slot}} 900 just build-and-test

[private]
build-and-test: build test

# Check a pull request title is a Conventional Commit (matches CI).
check-pr-title title:
    @bash scripts/check-pr-title.sh {{quote(title)}}

# Lint GitHub Actions workflows with actionlint and zizmor.
lint-workflows:
    actionlint
    zizmor --no-progress .github/workflows

# Notes are left out: most of them flag what these scripts do on purpose.
# Look for mistakes in the shell scripts with ShellCheck.
lint-scripts:
    shellcheck --severity=warning scripts/*.sh scripts/tests/*.sh

# Test the scripts in scripts/.
test-scripts:
    @bash scripts/tests/red-first.test.sh
    @bash scripts/tests/changed-paths.test.sh
    @bash scripts/tests/run-tests.test.sh
    @bash scripts/tests/with-temporary-home.test.sh
    @bash scripts/tests/test-summary.test.sh
    @bash scripts/tests/local-check.test.sh
    @bash scripts/tests/release.test.sh
    @bash scripts/tests/slot.test.sh

# Check a pull request's commit in a clean worktree and post the required
# `Local check` status to GitHub. Push and open the pull request first.
local-check rev="HEAD":
    @bash scripts/local-check.sh {{quote(rev)}}

# Verify the branch's first commit is a test: commit failing at runtime.
red-first base="origin/main":
    @{{slot}} 900 bash scripts/red-first.sh {{quote(base)}}

# Classify a commit range as docs-only (true) or code (false).
changed-paths base="origin/main" head="HEAD":
    @bash scripts/changed-paths.sh {{quote(base)}} {{quote(head)}}

# Run a development build of the app; it never opens the real catalog.
run: build
    swift run --skip-build Chidori

# See docs/RELEASING.md. Agents run this only when the maintainer asks for a release.
# Build, sign, install, tag and publish a release on this Mac; without a version, the next one.
release version="":
    @bash scripts/release.sh {{quote(version)}}

# Run the M2 thumbnail pipeline exit benchmark (release; synthetic by default).
bench-m2:
    @{{slot}} --all 3600 swift run -c release M2Bench

# Compare ways of reading photo metadata for indexing (release; synthetic by default).
bench-index-read:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions IndexReadBench

# Time decoding photos with 12 and 48 megapixels, and compare ways of reading them (release; synthetic).
bench-large-photos:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions LargePhotoBench

# Time the shuffle strategies with up to 1,000,000 photos (release; synthetic).
bench-shuffle:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions ShuffleBench

# It measures internal parts of the app, so it needs a build of its own.
# Measure how much progress updates slow down the window and indexing (release; synthetic).
bench-progress:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions --scratch-path .build/bench-progress \
        -Xswiftc -enable-testing -Xswiftc -DPROGRESS_BENCH ProgressBench

# Its own build directory, because the flags would rebuild everything for the
# next normal release build.
# Time scrolling, refreshing and shuffling a folder of up to 3,500,000 photos (release; synthetic).
bench-loaded-items:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions --scratch-path .build/bench-loaded-items -Xswiftc -enable-testing -Xswiftc -DCHIDORI_BENCH LoadedItemsBench

# Time ordering sessions, shuffled and sorted, on synthetic catalogs with 1,000,000 and 3,500,000 photos (release).
bench-shuffle-sessions:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions ShuffleSessionBench

# Time changing, counting and searching keywords in catalogs with 1,000,000 and 3,500,000 photos (release; synthetic).
bench-keywords:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions KeywordBench

# Time finding the photos of smart collections in a catalog with 3,500,000 photos (release; synthetic).
bench-smart-collections:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions SmartCollectionBench

# Time matching moved files, and opening a folder meanwhile, with 3,500,000 new photos (release; synthetic).
bench-move-matching:
    @{{slot}} --all 3600 swift run -c release --force-resolved-versions MoveMatchingBench
