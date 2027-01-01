# Common chidori recipes for humans and coding agents.
# Run `just --list` (or just `just`) to see everything.
#
# Recipes that build or test run in one of three slots for the whole Mac, with a
# time limit in seconds; all tests together take two, and benchmarks all three
# (scripts/slot.sh). In a terminal and on hosted CI nothing waits.

slot := "bash scripts/slot.sh"

# List available recipes.
default:
    @just --list --unsorted

# It fails if Package.resolved is out of date; run `swift package resolve` after
# changing dependencies.
# Build the production package (debug).
[group('Develop')]
build:
    @{{slot}} 900 bash scripts/swift-build.sh --force-resolved-versions

# On hosted CI, where this belongs to the time for building and not to that for the tests.
# Build the tests as well (debug), without running them.
[group('Develop')]
build-tests:
    @{{slot}} 900 bash scripts/swift-build.sh --build-tests --force-resolved-versions

# It also fails when a test process quits before its tests are done.
# Run the production Swift Testing suite; arguments choose tests, such as --filter, or --part app for the app's.
[positional-arguments]
[group('Develop')]
test *args:
    @{{slot}} {{if args =~ '^(--part app)?$' { "--two" } else { "" }}} 600 bash scripts/run-tests.sh "$@"

# `just merge` runs more of them, and the nightly run and a release run all.
# Build, and run all tests but the app's, plus the app tests in files that the branch changed; the check while working.
[group('Develop')]
quick base="origin/main":
    @{{slot}} 600 bash scripts/quick-check.sh {{quote(base)}}

# What `just merge` runs for most changes. The nightly run and a release run all tests.
# Build, and run all tests but the app's, plus the app tests of each area that the branch changed.
[group('Develop')]
check-affected base="origin/main":
    @{{slot}} 900 bash scripts/quick-check.sh --areas {{quote(base)}}

# The list is a text file that isn't committed; docs/CI.md says how to write one.
# Try a list of mutants, small mistakes put into the code on purpose, and say which of them the tests that they name don't notice; with --all before the list, try all tests.
[positional-arguments]
[group('Develop')]
mutants *args:
    @bash scripts/try-mutants.sh "$@"

# Try swift-mutation-testing on the lines that the branch changed in Sources/ChidoriDomain, and list the survivors; takes one build slot and ends after 45 minutes of work.
[group('Develop')]
changed-mutants base="origin/main":
    @bash scripts/changed-mutants.sh {{quote(base)}}

# Build and test the production package.
[group('Develop')]
check:
    @{{slot}} --two 900 just build-and-test

[private]
build-and-test: build test

# Check a pull request title is a Conventional Commit (matches CI).
[group('Pull requests')]
check-pr-title title:
    @bash scripts/check-pr-title.sh {{quote(title)}}

# The files are named, so that zizmor never looks into worktrees/.
# Lint GitHub Actions workflows with actionlint and zizmor, and Dependabot's settings with zizmor.
[group('Scripts and CI')]
lint-workflows:
    actionlint
    zizmor --no-progress .github/workflows .github/dependabot.yml

# Notes are left out: most of them flag what these scripts do on purpose.
# Look for mistakes in the shell scripts with ShellCheck.
[group('Scripts and CI')]
lint-scripts:
    shellcheck --severity=warning scripts/*.sh scripts/tests/*.sh

# Test the scripts in scripts/.
[group('Scripts and CI')]
test-scripts:
    @bash scripts/tests/run-all.sh

# It judges the pushed or unpushed commit as `just merge` will, and changes nothing on GitHub.
# Try a commit in a clean worktree before asking for a merge, and print the result.
[group('Pull requests')]
local-check rev="HEAD":
    @bash scripts/local-check.sh {{quote(rev)}}

# It runs the check itself and posts the required `Merge check` status, so `just local-check` isn't needed before.
# Test up to three finished pull requests together on top of main, once, and merge them in this order.
[group('Pull requests')]
[positional-arguments]
merge +pulls:
    @bash scripts/merge.sh "$@"

# Verify the branch's first commit is a test: commit failing at runtime.
[group('Pull requests')]
red-first base="origin/main":
    @{{slot}} 900 bash scripts/red-first.sh {{quote(base)}}

# Classify a commit range as docs-only (true) or code (false).
[group('Pull requests')]
changed-paths base="origin/main" head="HEAD":
    @bash scripts/changed-paths.sh {{quote(base)}} {{quote(head)}}

# Run a development build of the app; it never opens the real catalog.
[group('Develop')]
run: build
    swift run --skip-build Chidori

# See docs/RELEASING.md. AGENTS.md says when agents may run this.
# Build, sign, install, tag and publish a release on this Mac; without a version, the next one.
[group('Release')]
release version="":
    @bash scripts/release.sh {{quote(version)}}

# Build the production package (release).
[group('Release')]
build-release:
    @{{slot}} 900 bash -c 'bash scripts/swift-build.sh -c release --force-resolved-versions --product Chidori && bash scripts/swift-build.sh -c release --force-resolved-versions --product CatalogNumber'

# Run the M2 thumbnail pipeline exit benchmark (release; synthetic by default).
[group('Benchmarks')]
bench-m2:
    @{{slot}} --all 3600 bash scripts/run-bench.sh M2Bench

# Compare ways of reading photo metadata for indexing (release; synthetic by default).
[group('Benchmarks')]
bench-index-read:
    @{{slot}} --all 3600 bash scripts/run-bench.sh IndexReadBench

# Time decoding photos with 12 and 48 megapixels, and compare ways of reading them (release; synthetic).
[group('Benchmarks')]
bench-large-photos:
    @{{slot}} --all 3600 bash scripts/run-bench.sh LargePhotoBench

# Only a folder on the NAS can show a change. The second argument is a command that prints the
# status time and path of each file there, best run on the NAS (docs/benchmarks/original-reads.md).
# It isn't kept away from the NAS like the benchmarks, and writes only into a new folder in the one named.
# See whether reading made-up files in a folder changes their status time.
[positional-arguments]
[group('Benchmarks')]
check-status-time folder *look:
    @{{slot}} 900 bash scripts/swift-build.sh -c release --force-resolved-versions --product OriginalReads
    @.build/release/OriginalReads status-time "$@"

# Not named bench-…, because those run without the NAS (scripts/run-bench.sh).
# Measure bytes and time per photo with made-up files in a folder, by path and as chidori reads them (release).
[positional-arguments]
[group('Benchmarks')]
measure-original-reads folder *copies:
    @{{slot}} 900 bash scripts/swift-build.sh -c release --force-resolved-versions --product OriginalReads
    @{{slot}} --all 1800 .build/release/OriginalReads measure "$@"

# Time thumbnails in view on a made-up slow NAS, with and without indexing (release; synthetic).
[group('Benchmarks')]
bench-waiting-thumbnails:
    @{{slot}} --all 3600 bash scripts/run-bench.sh WaitingThumbnailsBench

# Time how fast a check reads fingerprints on a made-up slow NAS, and thumbnails in view beside it (release; synthetic).
[group('Benchmarks')]
bench-fingerprints:
    @CHIDORI_FINGERPRINTS=1 {{slot}} --all 3600 bash scripts/run-bench.sh WaitingThumbnailsBench

# Time the shuffle strategies with up to 1,000,000 photos (release; synthetic).
[group('Benchmarks')]
bench-shuffle:
    @{{slot}} --all 3600 bash scripts/run-bench.sh ShuffleBench

# It measures internal parts of the app, so it needs a build of its own.
# Measure how much progress updates slow down the window and indexing (release; synthetic).
[group('Benchmarks')]
bench-progress:
    @{{slot}} --all 3600 bash scripts/run-bench.sh ProgressBench --scratch-path .build/bench-progress \
        -Xswiftc -enable-testing -Xswiftc -DPROGRESS_BENCH

# Its own build directory, because the flags would rebuild everything for the
# next normal release build.
# Time scrolling, refreshing and shuffling a folder of up to 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-loaded-items:
    @{{slot}} --all 3600 bash scripts/run-bench.sh LoadedItemsBench --scratch-path .build/bench-loaded-items -Xswiftc -enable-testing -Xswiftc -DCHIDORI_BENCH

# Time ordering sessions, shuffled and sorted, on synthetic catalogs with 1,000,000 and 3,500,000 photos (release).
[group('Benchmarks')]
bench-shuffle-sessions:
    @{{slot}} --all 3600 bash scripts/run-bench.sh ShuffleSessionBench

# Time counting the photos of 40,000 folders and of 10,000 keywords, with 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-photo-counts:
    @CHIDORI_PHOTO_COUNTS=1 {{slot}} --all 3600 bash scripts/run-bench.sh ShuffleSessionBench

# Time checking a catalog with 3,500,000 photos for damage, alone and while folders are opened (release; synthetic).
[group('Benchmarks')]
bench-catalog-check:
    @CHIDORI_CATALOG_CHECK=1 {{slot}} --all 3600 bash scripts/run-bench.sh ShuffleSessionBench

# Time changing, counting and searching keywords in catalogs with 1,000,000 and 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-keywords:
    @{{slot}} --all 3600 bash scripts/run-bench.sh KeywordBench

# Time finding the photos of smart collections in a catalog with 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-smart-collections:
    @{{slot}} --all 3600 bash scripts/run-bench.sh SmartCollectionBench

# Time matching moved files, opening a folder meanwhile, and the search for twins, with 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-move-matching:
    @{{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench

# Time a check of 40,000 folders of which ten changed, on a made-up NAS that answers at once (release; synthetic).
[group('Benchmarks')]
bench-changed-folders:
    @CHIDORI_CHANGED_FOLDERS=1 {{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench

# Time how long a label waits while an index job of up to 48,000 folders starts, pauses, goes on or ends (release; synthetic).
[group('Benchmarks')]
bench-index-jobs:
    @CHIDORI_INDEX_JOBS=1 {{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench

# Time a round of matching in which every file size has to wait for a photo without a fingerprint (release; synthetic).
[group('Benchmarks')]
bench-blocked-sizes count="300000":
    @CHIDORI_BLOCKED_SIZES={{quote(count)}} {{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench

# Time what comes between two parts of reading the photos without a fingerprint, with 3,500,000 photos (release; synthetic).
[group('Benchmarks')]
bench-reading-left:
    @CHIDORI_READING_LEFT=1 {{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench

# Time how long a label waits while a folder with 270,000 photos, or thousands of folders, goes missing or gets another name (release; synthetic).
[group('Benchmarks')]
bench-missing-folders:
    @CHIDORI_MISSING_FOLDERS=1 {{slot}} --all 3600 bash scripts/run-bench.sh MoveMatchingBench
