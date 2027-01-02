# CI and pull requests

Every change lands through a pull request into `main` on GitHub (`chidori-photo/chidori`).

## Required checks on `main`

The `Protect main` ruleset requires:

- **`Merge check`** — posted by `just merge`, run on the maintainer's Mac, and by nothing else. See below.
- **`Pull request title`** — `.github/workflows/pr-title.yml`. The title must be a Conventional Commit; run `just check-pr-title "<title>"` locally. Only GitHub Actions can post this one.

Pull requests are squash-merged with linear history; force pushes and branch deletion on `main` are blocked. `just merge` makes sure that what it merges was tested on the current `main`, so the ruleset's own rule for this, "Require branches to be up to date before merging", isn't needed ([#662](https://github.com/chidori-photo/chidori/issues/662)). While it is on, only one pull request can be merged per check. Auto-merge is off, because it would take any success, also one that a killed `just merge` left behind.

Nobody can bypass these rules, also not the maintainer, whose account the agents use ([#725](https://github.com/chidori-photo/chidori/issues/725)). If a check itself is broken and the change that repairs it can't get in, the maintainer adds "Organization admin" to the bypass list of the ruleset `Protect main` in the repository's settings, merges that one pull request, and removes it again. An agent asks for that and never does it.

## Merge check

Hosted Macs can take many minutes to start and the free plan runs only a few at once, so merging does not wait for them. Instead, `just merge` runs this check on the maintainer's Mac and posts the result as the `Merge check` commit status. `just local-check` runs the same check on one commit, by default the current one, to try it before asking for a merge. It judges the commit as it is, not on top of the current `main`, prints the result and changes nothing on GitHub. The rules are in `scripts/checks.sh`, which both use. The check:

1. checks out the commit in a temporary worktree with no build products (uncommitted changes are not checked);
2. runs the [affected tests](#affected-tests) with `CHIDORI_REQUIRE_FFMPEG=1`, so the tests of the real ffmpeg and ffprobe adapters fail instead of being skipped when a tool is missing. The result says how many tests were [skipped](#skipped-tests), and why. Docs-only changes skip this step;
3. runs `just test-scripts` and `just lint-scripts` when anything in `scripts/`, the `Justfile` or a file that they read (`AppBuild.swift`, the app icon, `.shellcheckrc`) differs from `main`, when a file in `Sources/` was moved or deleted (it may be one of the [critical files](decisions/0029-two-lanes-until-1-0.md#faster-until-05)), or when Git can't tell, because these scripts guard merges, releases and backups. This step has no time limit;
4. runs the red-first check when the pull request carries the `behavior` label: the first commit after the merge base must be a `test:` commit that compiles and whose tests fail at runtime. Only the tests in the files that it adds or changes run, so one that changes no file with tests is refused. A crash of one of them (for example at a `fatalError` stub) does not count; a crash only in other tests goes unnoticed here. `just local-check` finds the label through the open pull request with this commit, and says so when it didn't run this step.

A step that got no build slot (status 75), took too long (124) or was interrupted (130, 143) says nothing about the commit, and neither does an Xcode or ShellCheck that doesn't work on this Mac (69). That is no result, not a failure: `just merge` posts `error` instead of `failure` and stops. A test that failed before the time was up is a failure, though, and running it again isn't the answer: `just check` then ends with 1 instead of 124.

The status is only as honest as whoever posts it, because anyone with write access can post one: never post it by hand. The nightly `CI` run on `main` is the independent check.

### Affected tests

Until 1.0, a merge doesn't run every test ([decision 0029](decisions/0029-two-lanes-until-1-0.md)). `just check-affected` builds and runs all tests but the app's, and those of the app that

- are in a folder of `Tests/ChidoriAppTests` that the change touches, or
- are in the folder of the same name for each folder of `Sources/ChidoriApp` that it touches: `Tests/ChidoriAppTests/Loupe` for `Sources/ChidoriApp/Loupe`, or
- are in a file with the line `// just quick always runs this file.`, because a change anywhere, or only in a document, can break them.

It is `just check`, with all tests, if

- these folders have a quarter of the app's tests or more, because one process takes longer for those than five do for all: on 2026-12-29, those of `Browser` alone, 31%, ran into the limit of 15 minutes twice, while all tests took 6 minutes,
- one of them has no tests, such as `Onboarding`, whose tests are in another folder,
- the change edits what all app tests share (`Tests/ChidoriAppTests/Support`), or removes or renames a test file, which `run-tests.sh` can know by name, or
- it changes how tests are built or run (`Package.swift`, `Package.resolved`, `.swiftpm`, `Tests/TestHome`, the `Justfile`, `run-tests.sh`, `quick-check.sh`, `with-temporary-home.sh`).

The result says which of the two ran.

So a change can break an app test in another folder, and a change to the core any app test. `main` then has it until the nightly `CI` run or the next release finds it. Neither leaves anything out: `just release` runs `just check` unless all tests passed for the same files. For a change that reaches far, run `just check` in its worktree before `just merge`.

### Skipped tests

A skipped test proves nothing, so the status says how many there were and a short reason, such as "12 tests skipped (display asleep)", and the output of `just merge` and `just local-check` names each of them with its reason. If the log shows no finished test run, both say "skipped tests unknown". GitHub takes at most 140 characters, so a longer status is cut between two of its parts, or else between two words, and ends with "...". The output has all of it.

GitHub's Mac has an older macOS than the maintainer's, which lays out the right panel in another way. So tests with `.likeOnTheMaintainersMac` are skipped there, with that reason, and run again once GitHub has macOS 27.4 ([#1328](https://github.com/nledford/chidori/issues/1328)). `just merge` and `just release` run them as before, because they run on the maintainer's Mac.

Some tests take pictures of the window, which macOS doesn't draw while the display is off. So both commands keep the display on until they end (`caffeinate -d`). That doesn't turn on a display that is off already, for example at night: then these tests are skipped and named, and the change is merged all the same. So a change to the window can be merged although the tests of the window didn't run. Refusing it would stop nearly all work at night, because most changes touch the window. Nothing makes up for the skipped tests by itself: after merges with this reason, run `just check` on `main` once the display is on. It runs them, but a failure can then be the fault of an earlier change.

## Compiler warnings

Every target in `Package.swift` sets `.treatAllWarnings(as: .error)`, so `just build`, `just test`, `just local-check` and the nightly `CI` run fail when a change adds a Swift compiler warning. No log parsing is needed. `DeprecatedDeclaration` warnings stay warnings, so a newer macOS SDK or Xcode doesn't stop the build before its replacements are found; the AppKit accessibility test helpers still call a few deprecated methods on purpose. Fix a non-deprecation warning before asking for a review or a merge.

## Merging

`just merge 12 14 15` merges up to three finished pull requests with one check, in this order. One is the usual case, docs-only or not. It only looks at what is on GitHub and changes nobody's branch, so it can be started in any worktree whose `merge.sh`, `checks.sh` and `slot.sh` are those of the current `main`. In another one it refuses and says how to get them. So a pull request that changes these scripts is judged and merged by `main`'s copies.

1. **Prepare:** it says how the last nightly run on `main` [ended](#additional-checks), and repeats that at the end if it is a warning. It takes back every `success` that an earlier run left on an open pull request. It leaves out a pull request that is a draft, isn't based on `main`, has a wrong title, a failed [check of GitHub's](#githubs-other-checks) (it names it) or an unresolved review comment, has the label `fast-lane` but changes a [critical file](decisions/0029-two-lanes-until-1-0.md#faster-until-05) (it names the first), or conflicts with `main` or an earlier one, and goes on with the others. If GitHub doesn't say whether a comment is unresolved, or there are more threads than the 100 that it lists at once, that counts as unresolved. The heads of the others get the status `pending`.
2. **Test:** it squashes each one on top of the current `main` in a temporary worktree and runs the check above once for the result. Whether that is docs-only or changes scripts is judged for the whole; red-first runs for each branch with the `behavior` label by itself. If the whole fails, each head gets an `error`, not a `failure`, and they are tested and merged one at a time.
3. **Merge:** right before each merge it looks again at the head, base, title, labels, review comments, [GitHub's other checks](#githubs-other-checks) and `main`, and only then posts `success`. The commit gets the title with the number, and the text of the pull request up to its `## Checks` heading.
4. **Compare:** after each merge, the files on `main` must be exactly those that were tested. Otherwise it stops and merges nothing more.

If `main` moves meanwhile, it starts again once, and then stops. The last lines name each pull request with its commit or the reason why it wasn't merged. The status is 0 only if all are merged, 75 if another `just merge` runs or no [build slot](#build-slots) was free for an hour in all, 124 after a time limit, and 69 if a tool doesn't work on this Mac.

- **Only one runs at a time.** A second call refuses and says who runs, because the first may need more than an hour, longer than an agent's tool waits.
- **No answer to a merge:** if the connection is lost while GitHub merges, it looks for the merge for about two minutes. If that doesn't settle it, it says that nobody knows whether the pull request was merged, and stops. Look at the pull request on GitHub; then run `just check` on `main` in either case: it may hold one of them without the others it was tested with.
- **Stopped or killed:** call it again with the same numbers; what is merged already is skipped. When it is stopped, it replaces every `pending` and `success` first; a second Ctrl-C or SIGTERM ends it without that, after 20 seconds at most if GitHub hangs, or 2 minutes during a fetch.
- **What can stay behind:** after `kill -9`, a second signal or without a network, a `pending` can stay on a head, and also a `success`, if that happens between posting it and merging, which can take five minutes while GitHub finishes other checks. With that `success` GitHub would merge the pull request from its web page, even if `main` has changed since the check. The next `just merge` takes it back, whichever pull requests it names, so call it again soon.
- **Between two merges** `main` holds a state that was only tested together with the next one. If the next one can't be merged after all, the script says so: run `just check` on that `main`.
- **Logs** of the last run are in `/tmp/chidori-merge-<user id>`.

### GitHub's other checks

Not only the [required ones](#required-checks-on-main): a pull request with a failed `Workflow lint` isn't merged either. `just merge` looks at the check runs and commit statuses of the newest commit, before its own check and again right before the merge.

- **Failed** before its check: the pull request is left out, and the message names the check. Failed later: it isn't merged.
- **Still running** before its check: it goes on, so the two run at the same time. Right before the merge it waits up to five minutes. Then it doesn't merge this pull request and names what still runs: call again once that is done. `Pull request title` counts as running until it has passed, also while GitHub doesn't list it yet.
- **Only the newest run** of each check counts, as `gh pr checks` lists them. Skipped and neutral count as passed. A canceled one without a newer run counts as failed, because nothing says that it passed, and GitHub also cancels a job that ran out of time: run it again.
- **Left out:** `Merge check`, which is its own and from an earlier run, and CodeRabbit (below).
- **No check at all** is an answer, not an error. No answer is one: after three tries the pull request isn't merged.

### The note for `just release`

Once all that was tested together is merged and `main` has exactly the tested files, `just merge` writes `/tmp/chidori-merge-<user id>/passed`, so that `just release` doesn't [repeat the check](RELEASING.md#when-the-check-is-left-out). It does so only if `just check` ran, not `just check-affected`, and no test was skipped. The note is plain text: when the check passed, the Git tree of the files, the build of macOS, and what Xcode, Swift, ffmpeg and ffprobe say about their versions.

`just release` compares it with its own commit and tools, and runs the check if anything differs or can't be read. The commit itself isn't compared, because squashing makes a new one, and the `Merge check` status isn't used, because anyone with write access can post one. A merge without a note leaves the one before, which is still true for its own files. The note may be lost at any time, for example at a restart: then the check runs. It has no date of expiry: a note counts, however old it is, as long as the files and these tools are the same. What else could change the result [isn't compared](RELEASING.md#when-the-check-is-left-out).

## CodeRabbit

CodeRabbit, an outside service, reviews a pull request when a comment says `@coderabbitai review`, set up in [`.coderabbit.yaml`](../.coderabbit.yaml). It is a second pair of eyes: it is set up to post no status, `just merge` ignores one that it posts all the same, and it doesn't touch descriptions, labels or branches. Each of its comments has to be answered and resolved before `just merge`, like those of any review: `just merge` leaves a pull request with an open one out before its check, looks again right before the merge, and names the file. GitHub's own rules for `main` may not ask for that, so nothing else does. It never starts by itself, because only one review an hour is free, and nothing waits for it. `coderabbit review --agent --committed --base origin/main` does the same before anything is pushed, up to three times an hour. `--use-credits` costs money: never use it.

## Pictures in pull requests

A pull request that changes what is seen shows it, so that the maintainer needn't build it. The pictures are on the branch [`pr-assets`](https://github.com/nledford/chidori/tree/pr-assets), which is never merged, so none of them gets into `main`.

**Taking them**

- **In a throwaway test** in `Tests/ChidoriAppTests/`, with `just test --filter <name>`; it isn't committed. It draws the real view with the made-up data of `PreviewFixtures`, never on the maintainer's screen and never from the installed app or a development build.
- **A plain view:** an `NSHostingView` in a fixed size, with `appearance` set to `.aqua` and then `.darkAqua`, `bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)`.
- **With glass, the toolbar or a whole window:** `PretendWindow.picture(showing:)`, which asks macOS for the finished window. `cacheDisplay` leaves out glass.
- **Which ones:** before and after, in light and dark, cut to what changed. Add the smallest window if the layout changes. Usually 2 to 4 pictures, not every combination. Movement can't be shown; say in words what moves.
- **Look at them before you add them:** nothing cut off, no text over another, and nothing real in them. The branch is public.

**Adding them**

```sh
git fetch origin && git worktree add -B pr-assets worktrees/pr-assets origin/pr-assets  # once; later: git pull --ff-only
# copy the PNG files into worktrees/pr-assets/<issue>-<what>/, such as 1290-statistics/
git add <folder> && git commit -m "docs: pictures for #<issue>" && git push origin pr-assets
```

If the push is refused, somebody else was faster: `git pull --rebase` and push again. Never force-push it, and never change or remove a folder that is there.

In the description, as a table with before and after beside each other:

```markdown
| Before | After |
|---|---|
| <img src="https://raw.githubusercontent.com/nledford/chidori/pr-assets/<folder>/before-dark.png" width="400"> | <img src="https://raw.githubusercontent.com/nledford/chidori/pr-assets/<folder>/after-dark.png" width="400"> |
```

## Build slots

The `just` recipes that build, test or measure run through `scripts/slot.sh`. All sessions and worktrees on the Mac share three slots:

| Command | Slots |
|---|---:|
| All tests in [five processes](#several-processes): `just test` without arguments, `just check`, and the merge check when it runs that; also the app's alone, `just test --part app` | 2 |
| Benchmarks, so that nothing disturbs the times | 3 |
| Everything else, such as `just mutants`, `just changed-mutants`, `just build`, `just quick`, `just check-affected` and with it most merge checks, `just test --filter …` and `just red-first` | 1 |

So at most six processes run tests at once: one run of all tests and one of chosen tests. Only `just changed-mutants` runs up to four in its slot, each with the tests of the core, which are small. Who waits gets free slots in this order, however long the others have waited; what already runs finishes:

1. what `just merge`, `just local-check` and `just release` start,
2. a benchmark, but [not while a merge or release is under way](#a-benchmark-makes-way); until these two have their slots, nobody after them gets one,
3. a run of all tests,
4. everything else. While a run of all tests waits, only the third slot is open to it.

A command that needs several slots keeps those it has while it waits for the rest, and gives them back when one before it in this list comes. A merge check and a benchmark take whichever slots are free. A run of all tests waits for the first two, so if a merge check has the others, it can keep the first one unused until that ends. A merge check therefore waits only for what runs already: at most one run of all tests, or a benchmark.

While it waits, a command says at once and then every minute who goes first and who runs, as far as it knows, such as `Waiting for a build slot: a benchmark in worktrees/example has waited for 9 minutes and goes first.` So nobody has to look for the reason in the list of processes, or to touch the files in `/tmp/chidori-slots-<user id>`: whoever locks one writes into it who that is. The lock decides who has a slot; the name is only for these messages, and for benchmarks and lists of mutants to recognize a merge or release ([#1016](https://github.com/chidori-photo/chidori/issues/1016)).

A command waits up to 15 minutes for a slot and then ends with status 75. What one `just merge` or `just local-check` starts waits up to an hour, red-first and the check together, because it goes first anyway and only a slot is missing. The time limits for the work itself don't include the wait. Everything but benchmarks runs with a low priority, so that the Mac stays usable, except what `just merge`, `just local-check` and `just release` start: on a busy Mac the checks of merges came to their time limit, and everybody waited for them. After its time limit it is stopped with every process it started, and ends with status 124. If it ran the tests, the output first names those that had failed and those still running; if any had failed, or a test process had crashed, the status is 1 instead. `just red-first` stays at 124, because its tests are meant to fail. In a terminal and on hosted CI nothing waits and there is no limit; `just merge` always waits and has the limits, because its output goes to a file.

### A benchmark makes way

A benchmark needs all three slots, so while a merge or release check ran, it would only keep the free ones unused. While such a check waits or runs, it therefore has no turn and no slot, and all others go past it. While it waits, it says so ([#1378](https://github.com/chidori-photo/chidori/issues/1378)).

- **How it sees one:** by the name that the check writes into its files, and by the lock that `just merge` has from its start to its end, also between two checks. Once it has looked twice, a second apart, and seen neither, it is second in the list again.
- **Its 15 minutes** don't include this time, but after an hour in all it gives up too.
- **What it doesn't see:** `just local-check` while that tests the scripts, which takes no slot, and a release in a terminal.
- **Between two steps of a merge,** such as red-first and the check, builds that went past it can take a slot, as when no benchmark waits.
- **One that runs already** goes on, and the merge waits for it.

### A list of mutants makes way

`just mutants` can hold a slot for 50 minutes. So between two mutants, or two of its first builds, it gives the slot back if a merge or release check waits for one. It says so, waits for another slot and goes on there ([#1420](https://github.com/chidori-photo/chidori/issues/1420)). No test run that has ended is repeated, and the build is kept.

- **How it sees one:** `slot.sh --merge-waits` looks for the name that a check writes while it waits, also with an older `slot.sh` in another worktree. A check that runs already, or a merge that needs no slot just then, doesn't stop a list.
- **How long the check still waits:** until the mutant that is being tried is decided, or until the one of the first builds that is running is done: each mutant that the compiler refuses can take another build of up to 15 minutes. With `--all`, it waits for one of the up to three test runs of a mutant, and that of the app's tests can take 30 minutes.
- **Afterwards** the list waits like any other build. It has 55 minutes in all then instead of 50, and may wait until they are over instead of for 15 minutes. If it gets no slot by then, it ends with 75, and says how to go on.
- **`just changed-mutants`** doesn't make way.

## Additional checks

- **`CI`** — `.github/workflows/ci.yml`. Builds `main` on two clean hosted Macs once a day and tests it, [a part of the tests on each](#two-macs-at-night); the one with the shorter part also builds the release version, which nothing else does before `just release`. Any branch on demand (`gh workflow run ci.yml --ref <branch>`). It is scheduled for the night, but GitHub can start it hours later. It does not run after merges: there were so many that their runs kept replacing each other while they waited for a Mac, the nightly one included. So a problem that only a clean Mac shows can go unnoticed for a day; after a risky change, such as a new Xcode or a new action in `ci.yml`, start a run by hand. A newer run on the same branch replaces one that still waits. It does not block merging, because what fixes `main` has to be merged too; when it fails on `main`, fix that before merging anything else.
- **`Nightly result`** — `.github/workflows/nightly-result.yml`. Runs after every `CI` run on `main`, also one started by hand, and keeps one issue while `main` fails: "The nightly CI run on main failed". It opens the issue, adds a comment for each further failure, and closes it after a run that passes. Only success counts as passing, so a run that GitHub canceled, even before it began, counts as failed. When GitHub never started a job, the issue can appear before the rerun below passes and closes it. The run that ended last counts, so one that GitHub canceled while it waited doesn't hide an older one that passed later. While a run is being repeated, its last attempt counts, and the issue stays as it is until the run ends again. `just merge` reads the last run itself, says how it ended, how long ago and whether it is running again, and never refuses because of it. It warns after a failure, when no run ended for two days, and when the issue doesn't match a run that ended at least 15 minutes ago and isn't being repeated, because then this workflow probably failed itself. `scripts/nightly-result.sh` does both.
- **`Workflow lint`** — `.github/workflows/workflow-lint.yml`. Runs when anything in `.github/`, `scripts/` or the `Justfile` changes. Runs `just lint-workflows` (actionlint and zizmor for the workflows, zizmor also for `.github/dependabot.yml`), `just lint-scripts` (ShellCheck, because these scripts guard merging, releases and backups) and `just test-scripts`. ShellCheck's warnings and errors fail it, its notes don't. It isn't a required check, so look at it before merging.
- **`Rerun jobs GitHub never started`** — `.github/workflows/rerun-never-started.yml`. When a `CI` run ends in failure and GitHub canceled a job it never gave a runner (no runner, no steps, and the "not acquired by Runner" annotation), reruns that run's failed jobs. It does nothing for cancelled runs, superseded runs, real failures beside the dropped job, or attempts at the cap (four attempts, so three automatic reruns). It never checks out pull-request code and skips fork runs.

## Toolchain

`CI` runs on GitHub's `xcode-27` runner image (macOS 27, Apple silicon) with Xcode 27.3, build 27C47, the same build used locally. The image's default Xcode is older, so `ci.yml` selects 27.3 through `DEVELOPER_DIR`. It first prints its toolchain and fails if the build is not `XCODE_BUILD`, because the image can repoint `Xcode_27.3.app` to another build. To move to another Xcode, change `DEVELOPER_DIR` and `XCODE_BUILD` in `ci.yml`, and the runner label for a new major version. If GitHub drops 27.3 from the image, the job fails at `Check toolchain` instead of falling back to another compiler.

That Mac differs from the maintainer's: it has three cores, macOS 27.0.1, one pixel per point and scroll bars that are always visible. A window test that depends on the last two gets them from `HostedApp` (`pixelsPerPoint`, `scrollBars`), so that it finds the same on every Mac. Older versions of SwiftUI also leave a view that they replace in the window for longer.

Swift Build 6.4 writes the minimum macOS version into the SDK field of `LC_BUILD_VERSION` (#616). `scripts/swift-build.sh` passes `-platform_version macos <minimum> <SDK>` to the linker, taking the minimum from `scripts/Info.plist` and the SDK from `xcrun --show-sdk-version`. `just build`, `just test`, the benchmarks, mutants and releases use it, so they link as apps for the current SDK; `red-first` uses it when the commit it checks has it. `scripts/build-app.sh` checks the executable with `vtool -show-build` and stops a release if the recorded minimum or SDK differs.

## Unfinished test runs

`swift test` reports success when a test process ends with status 0 partway through, for example because the code under test calls `exit(0)`. So `just test` runs it through `scripts/run-tests.sh`, which fails unless every test run that started also printed its last line, and names the tests that were still running. `just check`, the local check, releases and `CI` all use `just test`. It relies on the wording of Swift Testing's output: without any known line it fails too. The script also makes `swift test` print each line at once, so the log of a stopped run shows which test was running.

## Few tests at once

`just test` and `just red-first` run at most four tests at once in each process. Some tests hold up a read by blocking its thread, and Swift's shared pool has only one thread per CPU core in each process: 18 on the maintainer's Mac, and three on GitHub's. So a test holds up at most two at once. One that needs a third lets another go on first (`ReadGate.pass(insteadOf:)`). When all threads were blocked, no test went on until the gates gave up after three minutes ([#478](https://github.com/chidori-photo/chidori/issues/478)). On GitHub's Macs, the tests of each process run one after another (`--no-parallel`), because two of them could hold up all three threads. The run takes about as long as without the limit, because most app tests need the main thread. In the app tests, `BlockedPoolThreads` counts the blocked threads and fails the test with a message before it takes a third one, on every Mac, or the last free one. A test lets its threads go also when it fails (`defer`), or the tests after it have fewer.

## Several processes

The tests that open windows need the main thread of their process, one after another. So `just test` without arguments runs five `swift test` at once: one for all targets but the app's, three for the files named in `own_process` in `scripts/run-tests.sh`, and one for all other app tests ([#763](https://github.com/chidori-photo/chidori/issues/763), [times](benchmarks/window-tests.md)).

GitHub's Macs run the same five, although each has only three cores ([#1078](https://github.com/chidori-photo/chidori/issues/1078)): the four of the app on one, and that of the other targets on [the other](#two-macs-at-night). The four share the cores, so each is slower, but none goes on alone for minutes at the end, as with two. What counts there is how much work all of them are together.

- **A new test or file needs no entry.** It runs with the other app tests. The last lines of a run say how long each process took. Move files between the lists only when one takes much longer than the others, and compare the times of a few runs.
- **Each test runs in exactly one process,** or the run fails. It compares the tests that ended or were skipped, by their whole IDs, with SwiftPM's list of all tests, so a wrong pattern in a list can't leave out a test. Neither can a process that quits early.
- **One failure fails the run,** but the other processes go on to their end. When the run is stopped or its time is up, all of them end.
- **The log is shared.** Each line begins with the number of its process, as in `[2]✔ Test …`. `grep '^\[2\]'` shows one alone.
- **Nothing replaces what they run.** SwiftPM lets one command at a time use a build, and the script holds SwiftPM's lock until the last process has ended. So a build in the same worktree waits for the whole run. If SwiftPM doesn't notice that lock, for example because a new version names it differently, the run fails and says so.
- **A name in `own_process` without a file** fails the run before it builds anything, so correct the list when you rename or remove such a file.
- **What they share:** each has its own home folder and sandbox, and with it its own `UserDefaults`. The folder for temporary files is the same for all, as for the worktrees, so tests give theirs a unique name. No test uses the pasteboard, and the sandbox refuses network ports.
- **One process** runs tests that arguments choose, and those of `just red-first`.

## Two Macs at night

On one Mac, the tests that don't open windows took cores from those that do, and all of them together grew into every time limit ([#1222](https://github.com/chidori-photo/chidori/issues/1222), [times](benchmarks/window-tests.md#two-macs)). So `CI` has two jobs, and the run passes only if both do:

| Job | Runs | Limit for the tests |
|---|---|---:|
| `Check (app)` | `just test --part app` | 35 minutes |
| `Check (others)` | the release build, then `just test --part others` | 30 minutes |

- **Each test runs in exactly one job,** or the run fails. One pattern in `run-tests.sh` divides the list of all tests in two, so what isn't in one part is in the other, and each job compares what it ran with its part. `just test-scripts` runs the parts that `ci.yml` names and fails if one is missing there or there twice.
- **Each builds for itself** and has its own [build cache](#build-cache), summary and artifact. If one fails, the other goes on to its end.
- **If GitHub never started one of them,** only that one is run again, unless the other failed.
- **The limit of the others** is shorter, so that a hung test still ends before the job's own 55 minutes, which also hold both builds.

## Random tests

Most tests that try random changes run in full everywhere, above all those about labels, keywords and ratings. Two that only look at where photos are in the window, `thePhotosStayThroughAnyOrderOfChanges` and `theNumberIsExactThroughAnyOrderOfChanges`, take seconds for each of their 42 seeds. A merge and `just test` run 18 of them, with either kind of scroll bars ([#763](https://github.com/chidori-photo/chidori/issues/763)). The nightly `CI` runs 14, another third each day, so all of them in three days: it sets `CHIDORI_LAYOUT_SEEDS_DAY` to the number of the day ([#1078](https://github.com/chidori-photo/chidori/issues/1078)). So a mistake that only one seed finds can be missing from the next run, which then closes the issue about the failure. The log of the failed run names the seed. After a change to how the grid keeps its place, run all of them before merging: `CHIDORI_ALL_LAYOUT_SEEDS=1 just test --filter AnyOrderOfChanges`.

## Mutants

A mutant is a small mistake put into the code on purpose, such as `>` for `>=` or a rule left out. If no test fails then, a test is missing. `just mutants <list>` tries a list of at most 15 and says which ones the tests that they name don't notice ([#908](https://github.com/chidori-photo/chidori/issues/908), [#1051](https://github.com/chidori-photo/chidori/issues/1051)). Write the list by hand and don't commit it; in `.build`, Git ignores it:

```
# Any text in SQL works too.
Sources/ChidoriPersistence/Catalog/CatalogDatabase+Ratings.swift
- items.rating <> 0 OR
+ items.rating <> 0 AND
tests: RatingContractTests

# Forgotten clean-up: without a line with +, the text is left out.
Sources/ChidoriPersistence/Catalog/CatalogDatabase+PhotoCounts.swift:64
- keywordIDs.removeAll(keepingCapacity: true)
tests: KeywordPhotoCountContractTests
```

- **What to put on it,** at most 15 for each change: the rules that [need it until 0.5](decisions/0029-two-lanes-until-1-0.md#lighter-until-05), and there also state that outlives its use, such as a `removeAll()`, a `= nil` or the call of a shared function left out. A whole function that returns a simple value, such as `nil` or `false`, says more than finer mutants inside it. Leave out simple cases, and what only affects speed or logging. A longer list is refused; those are for GitHub ([#1044](https://github.com/chidori-photo/chidori/issues/1044)).
- **The place** is a path in the current commit. Uncommitted changes aren't tried. If the text is there more than once, add the line. A list with a mistake is refused before anything is built.
- **The text** is a whole expression, such as `a && b || c` or the argument of a call, or whole statements. In a text such as SQL, it can be any part. To leave out one condition of several, write `true` for it.
- **`tests:`** is a regular expression for `--filter`, with the tests that should notice it. Only those run. If they pass, the mutant survived, and the output says so at once, also when they never get to its place. Then name the right test, or write it. The one or two files closest to the changed line are enough: each mutant runs all that it names, and twice if one fails. On December 31, 2026, 14 mutants that each named up to ten files with window tests held a build slot for half an hour, while a merge waited.
- **`just mutants --all <list>`** is for the few where you don't know which test should notice it. `tests:` may be missing, and after the named tests come all but the app's, and then the app's, until one fails. That takes minutes for each mutant, and usually 8 to 15 (30 at most) for the app's tests, because they run in one process.
- **One build for all:** `scripts/mutant-switches.py` puts each change behind a switch, just as the list has it, and `CHIDORI_MUTANT` turns one on for a test run. This happens in a temporary worktree. A part of an expression, a declaration or a value that must be constant can't have a switch. Such a change is built on its own afterwards, which takes a minute or two each, and the output says so and why.
- **Results:** `noticed` names tests that failed with the mutant and passed right after without it. If they fail then too, that is `no result`, and so is a build error, a crash or a time limit. The exit status is only 0 if every mutant was noticed. The last lines have the numbers, with the commit that they hold for. After adding a test, only try those that survived, and if the code changed too, the whole list once at the end. After a rebase, only try what changed since.
- **One list at a time** is tried on this Mac. A second one waits without a [build slot](#build-slots) and says for which worktree, so that two slots stay free for others.
- **Time:** it ends after 50 minutes, with both waits, because the tools of agents wait for an hour at most. If it has [let a merge or release go first](#a-list-of-mutants-makes-way), it has 55. Then it ends with 124, and what it didn't decide is in a list of its own, `<list>.rest`; the output says how to go on with it.

### Which rules to remove

- **Until 0.5, only rules that decide which photos a label, rating or keyword reaches, and that protect files and backups,** or where a review doubts a test ([decision 0029](decisions/0029-two-lanes-until-1-0.md#lighter-until-05)). Remove each of these once.
- **With what:** in `Sources/ChidoriDomain`, run `just changed-mutants`. For all other code, and for a clean-up or another whole statement left out, which that never tries, write one list for `just mutants`. For scripts that merge, release or back up, remove the rules by hand.
- **For each, name the one or two test files closest to the changed line,** and window tests only if nothing smaller can notice it.
- **Only a failing test counts,** with a list one that the mutant names. `no result`, a crash, a time limit or no free slot shows nothing.
- **A rule that no test misses** gets a test, or goes, or its reason is noted. How to mark one that no test can notice is [below](#the-tool-on-changed-lines).
- **Put the numbers into the pull request,** such as "12 rules removed, 11 noticed, 1 without a test because …".
- **Removing rules never finds one that is missing.** That takes a random test and a [review](DELEGATING.md#a-review).

### The tool on changed lines

`just changed-mutants [base]` runs [swift-mutation-testing](https://github.com/ericodx/swift-mutation-testing) on the lines that the branch changed in `Sources/ChidoriDomain`, and lists the mutants there that `ChidoriDomainTests` doesn't notice ([#907](https://github.com/nledford/chidori/issues/907)). It uses whichever version is installed on the Mac (Homebrew updates it routinely) and doesn't ask for or check a version. It works on HEAD, not on uncommitted changes, in a temporary worktree that it removes; `base` defaults to `origin/main`.

- **Only the changed lines:** the tool plans all of `Sources/ChidoriDomain` with `--target ChidoriDomainTests` and `--operator-tier experimental`, which includes `<` and the other relational operators, then `scripts/changed-mutants.py` keeps only the mutants whose line the branch added or changed, with every file's hash still in the plan. With no changed Swift file, no changed line or no mutant on one, it says so and ends with 0: the tool's own exit 1 for finding no mutants is not an error here.
- **One build slot,** four mutants at once (`--concurrency 4`), one mutant's test run at 120 seconds and a build at 900. The plan and the run share one slot and its time limits. The work has 45 minutes; the wait for a [build slot](#build-slots) is up to 15 minutes more. The tool runs with `--no-cache --no-warm-sandbox`; its sandboxes and temporary files live in the folder the script removes at the end, and the worktree stays as it was. Ctrl-C and the time limit stop every process the slot started.
- **The sandbox and tests at once:** test processes start through `--test-launcher`, a small program that runs `scripts/with-temporary-home.sh` and adds `--experimental-maximum-parallelization-width 4` for `swiftpm-testing-helper` only, because `xctest` rejects that argument. If the tool finds no test bundle it falls back to `swift test` without the launcher, which `Tests/TestHome` stops; such a run reports that the unmutated tests could not be run, and it is worth a report upstream.
- **What it prints:** the counts of mutants on the changed lines, and each surviving or no-coverage mutant with its place, operator and change, at most two per line and the rest as a number. A `CompileError` (the change doesn't compile) is left out with that reason and doesn't fail the run. A timeout, a survivor, no coverage, or a failed unmutated test, build, tool call, missing build slot or time limit never ends with 0. The exit status is 0 if every mutant on the changed lines was killed (or crashed) or left out because it doesn't compile, with no timeout and no failure; 1 for a survivor, no coverage, a timeout or a failed tool, plan or unmutated tests; 2 for a usage mistake or when the tool isn't installed; 75 without a build slot; 124 after the time limit.
- **A mutant that no test can notice** — one that doesn't change what the code does, which is common in the experimental tier — is left out in the code with `// swift-mutation-testing:disable-next-line <reason>` on the line before it, or `// swift-mutation-testing:disable <reason>` in the comments above its declaration, and the reason says why. The tool removes such places before it plans. Don't use it for a place a test could notice: that is a missing test. `Tests/TestHome` and test code need none.
- **Not part of `just merge`:** try it by hand, and don't run it while a merge or release waits for a slot: the tool tries all mutants in one run, which keeps its slot until the end ([decision 0033](decisions/0033-mutants-stay-by-hand.md)).

## A home folder for each run

`just test`, `just red-first` and the benchmarks give the code they run a temporary home folder and remove it at the end, so that a mistake can't reach the maintainer's catalog, caches or settings ([#568](https://github.com/chidori-photo/chidori/issues/568)). `scripts/with-temporary-home.sh` does it in two ways:

- `CFFIXED_USER_HOME` makes Foundation find the temporary folder: `FileManager`, `URL`, `NSHomeDirectory()` and `~`. It doesn't cover `UserDefaults`, the Trash, `$HOME` or the user database. The app finds iCloud Drive through it too, so a test never gets the real one. But all tests of a process would share that folder, so a test with backups names folders of its own (`CatalogBackupStores.inside`).
- A sandbox (`sandbox-exec`), which also holds for child processes, refuses what that doesn't cover:
  - **The real home folder:** `Library` and `.Trash` are closed. In the rest, nothing can be written but the `.build` folder of the worktree ([#732](https://github.com/chidori-photo/chidori/issues/732)).
  - **`/Volumes`,** with the NAS and every other disk: neither reading nor writing, not even the details of a file or a volume. macOS still tells which disks are mounted, and `statfs` works. A benchmark that is told to measure photos of yours (`CHIDORI_M2_SOURCE_DIR`, `CHIDORI_INDEX_FOLDERS`) may read there, but not write: `M2Bench` with the first variable, `IndexReadBench` with the second, and no other.
  - **`/Applications`:** nothing can be written, so a mistake can't replace the installed chidori. Reading stays possible, because Xcode is there.
  - **The network,** to other computers and within this Mac. A test may make a socket file, but can't connect to one.
  - **The service that stores `UserDefaults`,** which then keep their values only in memory.
  - **The service for alert sounds,** or macOS would beep for each key that a test's window doesn't take.

Everything else stays open: reading the rest of the home folder, writing outside of it wherever your account may, such as in the folder for temporary files, which all worktrees share, and asking other apps and services of macOS to do something, which then happens outside the sandbox. If the sandbox can't start, nothing runs, and the run fails and says so.

The build runs before, with the real home, because SwiftPM keeps its caches there. So `just test` refuses arguments that would change the build. `red-first.sh` has a copy of these lines, because it runs on its own. `just run` and releases use the real home. `Package.swift` makes every test target depend on `TestHome`, which ends the test process before its first test if the protection is missing, as with a plain `swift test` or in Xcode. It looks for the temporary home folder, and asks whether it could change the real `Library`, reach the service for `UserDefaults` or read `/Volumes`. The benchmarks don't load it, so those that may read `/Volumes` still start.

## Dependencies

`just build` and `just test` pass `--force-resolved-versions`, so a `Package.swift` change without a matching `Package.resolved` fails locally and in CI. After changing dependencies, run `swift package resolve` and commit both files.

Dependabot (`.github/dependabot.yml`) opens pull requests once a month: one for all actions, and one per Swift package. It waits a week after a release, going by the date of the GitHub release or the tag, which its author controls. **Read what changed between the two versions before running anything,** not only the release notes: `just local-check` runs the new package on the Mac that holds the real catalog, and a merged action runs with the repository's rights. For an action, also check that the new commit belongs to the release it names. Then check the branch out and treat it like any other pull request. If the build says that `Package.resolved` is out of date, run `swift package resolve` and push the result. After a push by someone else, Dependabot no longer updates that pull request itself. Tools that `scripts/install-actionlint.sh` or Homebrew install are not covered.

Dependabot alerts report known security problems, and secret scanning with push protection stops pushes that contain known kinds of keys and tokens. Both are repository settings. Secret scanning knows no NAS names, paths or library details, so keep those out by hand.

## Build cache

Each job of a `CI` run saves `.build` and the SwiftPM cache as soon as its build is complete, before the tests. So the next run has this build also when tests fail. The key is made of the Xcode build, the job's part, the `Package.resolved` hash and the commit, and the next run restores the newest entry for its Xcode build and part, but never one from another branch than its own or `main`. GitHub keeps 10 GB for the whole repository and removes what was used longest ago. On 2026-12-30 an entry took up to 1.3 GB, so with two for each run, those of about the last four runs fit. `just local-check` uses no build cache.

## Test reports

Each job of a `CI` run writes a summary: the toolchain, test counts, failed tests, skipped tests with their reasons, crashed test processes, the tests that were running when a run was stopped, and build and test times. It warns when the tests took more than 80% of their limit or were stopped there. A run with this warning can still pass, so look at the summary now and then, and then make the tests faster instead of the limit longer. `scripts/test-summary.sh` makes it from the test log. The Build step compiles the tests too (`just build-tests`), so the build time in the summary includes that and the cache holds them. It comes after the release build, because after that one a debug build compiles nearly everything again. The Test step has its own [limit](#two-macs-at-night), so a hung test still gets a summary and an artifact. When a job fails, its artifact `test-report-<part>-<attempt>` holds the log and any crash reports for 14 days.

## Docs-only paths

`docs/**`, any `*.md`, `features/**`, `.impeccable/**` and `.opencode/**` count as docs-only when *every* changed path matches. Not `docs/RELEASING.md`, because the app opens one of its headings and a test looks for it, nor anything in `Sources` and `Tests`. A stacked pull request must also be docs-only compared with `main`. Everything else — including `.github/workflows/**`, `scripts/**`, `Justfile`, Swift sources and tests — needs the full local check.

The checks and `just merge` run `changed-paths.sh`, `check-pr-title.sh`, `red-first.sh`, `nightly-result.sh` and `critical-file.sh` with its list `critical-paths.txt` from `main`, not from the pull request, and `just merge` refuses to run with a `merge.sh`, `checks.sh` or `slot.sh` other than `main`'s. If pull requests are merged together, the list as the ones before it leave it counts too. So a pull request cannot classify itself as docs-only or harmless, or loosen those rules. A change to these scripts takes effect once merged.

These come from the tested commit, so a pull request can loosen the check that judges it. Review changes to them by hand:

- the `Justfile`, which decides what `just check`, `just test-scripts` and `just lint-scripts` run;
- `slot.sh`, `run-tests.sh`, `unfinished-tests.awk`, `failed-tests.awk` and `with-temporary-home.sh`, through which the tests run there;
- the script tests in `scripts/tests/`, and a `.shellcheckrc`, which can silence ShellCheck;
- `.github/workflows/pr-title.yml`. `just merge` checks the title itself, with the script from `main`.

## Local commands

[AGENTS.md](../AGENTS.md#commands) lists the everyday recipes. While working, use `just quick`: it leaves out the app's tests, which take most of the time, except those in files that the branch changed and a few that any change can break. `just merge` runs more of them ([Affected tests](#affected-tests)). These check single parts of the merge gate:

| Command | Does |
|---|---|
| `just check-pr-title "<title>"` | Validate a pull request title |
| `just red-first [base]` | Verify that the branch's first commit is a `test:` commit that fails at run time |
| `just changed-paths [base] [head]` | Print `true` for a docs-only commit range, else `false` |
