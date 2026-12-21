# CI and pull requests

GitHub (`chidori-photo/chidori`) is primary. Every change lands through a pull request into `main`; Tangled is a read-only mirror updated by `.github/workflows/mirror.yml`.

## Required checks on `main`

The `Protect main` ruleset requires:

- **`Check`** — `.github/workflows/ci.yml`. On code changes, runs `just build` and `just test` (together, `just check`) on macOS with Homebrew's `ffmpeg` installed and `CHIDORI_REQUIRE_FFMPEG=1`, so the tests of the real ffmpeg and ffprobe adapters fail instead of being skipped when a tool is missing. On docs-only pull requests, `scripts/changed-paths.sh` lets the job report from Ubuntu with the macOS steps skipped so the required check still completes quickly. Pushes to `main`, manual runs, failed classification and any non-docs path run the full macOS check.
- **`Pull request title`** — `.github/workflows/pr-title.yml`. The title must be a Conventional Commit; run `just check-pr-title "<title>"` locally.

Pull requests are squash-merged with linear history; force pushes and branch deletion on `main` are blocked.

## Additional checks

- **`Red-first check`** — `.github/workflows/red-first.yml`. Runs on pull requests carrying the `behavior` label. The first commit after the merge base must be a `test:` commit whose tests compile and fail at runtime; a crash (for example a `fatalError` stub) does not count. Run `just red-first` locally.
- **`Workflow lint`** — `.github/workflows/workflow-lint.yml`. Runs when workflows, scripts or the `Justfile` change. Runs `just lint-workflows` (actionlint + zizmor) and `just test-scripts`.
- **`Rerun jobs GitHub never started`** — `.github/workflows/rerun-never-started.yml`. When a `CI` or `Red-first` run ends in failure and GitHub canceled a job it never gave a runner (no runner, no steps, and the "not acquired by Runner" annotation), reruns that run's failed jobs. It does nothing for cancelled runs, superseded runs, real failures beside the dropped job, or attempts at the cap (four attempts, so three automatic reruns). It never checks out pull-request code and skips fork runs.

## Toolchain

macOS jobs run on GitHub's `xcode-27` runner image (macOS 27, Apple silicon) with Xcode 27.3, build 27C47, the same build used locally. The image's default Xcode is older, so `ci.yml` and `red-first.yml` select 27.3 through `DEVELOPER_DIR`. Each macOS job first prints its toolchain and fails if the build is not `XCODE_BUILD`, because the image can repoint `Xcode_27.3.app` to another build. To move to another Xcode, change `DEVELOPER_DIR` and `XCODE_BUILD` in both files, and the runner label for a new major version. If GitHub drops 27.3 from the image, the jobs fail at `Check toolchain` instead of falling back to another compiler.

## Dependencies

`just build` and `just test` pass `--force-resolved-versions`, so a `Package.swift` change without a matching `Package.resolved` fails locally and in CI. After changing dependencies, run `swift package resolve` and commit both files.

## Build cache

Each push to `main` that passes saves `.build` and the SwiftPM cache under a key made of the Xcode build, the `Package.resolved` hash and the commit. Pull requests restore the newest entry for their Xcode build and save nothing. GitHub evicts old entries.

## Test reports

Every macOS job writes its toolchain to the job summary; `Check` adds test counts, failed tests, skipped tests with their reasons, crashed test processes, and build and test times. `scripts/test-summary.sh` makes it from the test log. The Test step has its own 12-minute limit, so a hung test still gets a summary and an artifact. When the job fails, the `test-report-<attempt>` artifact holds the log, the xunit results and any crash reports for 14 days. SwiftPM writes no xunit file when a test process crashes; use the log and the crash report then.

## Docs-only paths

`docs/**`, any `*.md`, `features/**`, `.impeccable/**` and `.opencode/**` count as docs-only when *every* changed path matches. Everything else — including `.github/workflows/**`, `scripts/**`, `Justfile`, Swift sources and tests — runs the macOS check.

CI runs `changed-paths.sh`, `check-pr-title.sh` and `red-first.sh` from `main`, not from the pull request or its base, which in a stack is another pull request's branch. So a pull request cannot classify itself as docs-only or loosen its own checks. A change to these scripts takes effect once merged. A pull request can still edit `ci.yml` itself, because GitHub runs the pull request's copy: review workflow changes by hand.

## Mirror

`mirror.yml` pushes `main` and `v*` tags to Tangled. It needs the repository secret `TANGLED_MIRROR_KEY` (SSH key for the Tangled account); until it is set, the workflow warns and skips the push.

## Local commands

| Command | Does |
|---|---|
| `just check` | Build and test the production package |
| `just check-pr-title "<title>"` | Validate a Conventional Commit PR title |
| `just lint-workflows` | Lint GitHub Actions workflows with actionlint and zizmor |
| `just test-scripts` | Test the CI helper scripts |
| `just red-first [base]` | Verify the branch's first commit is a runtime-failing `test:` commit |
| `just changed-paths [base] [head]` | Print `true` for a docs-only commit range, else `false` |
