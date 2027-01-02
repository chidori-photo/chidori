# Commits, pull requests and merging

How a finished change gets onto `main`. [AGENTS.md](../AGENTS.md#commits-and-pull-requests) has what always holds, such as what needs the maintainer's approval. How the checks work is in [CI.md](CI.md).

## Before the first push

- **Label:** behavior changes in the data lane, bug fixes included, get the `behavior` label before `just local-check` or `just merge` runs.
- **The `test:` commit comes first.** Its tests compile and fail at run time. Stub with a wrong value or a thrown error; a crash doesn't count.
- **Behavior of scripts:** make `just test-scripts` fail first, quote that in the pull request and leave the label off.
- **Exempt** are renames, formatting, wording, dependency updates and CI tooling; say so in the pull request.
- **Run `git fetch origin && just red-first`.** If it fails, or the `test:` commit isn't on a recent `origin/main`, redo the branch now, while it is only on this Mac. Once pushed, its first commit can't be corrected without a force-push, and a second pull request has to replace the first.
- **Get the [review](DELEGATING.md#a-review) too,** and open the pull request only once its findings are fixed and `just red-first` passed: an open pull request is ready for `just merge`.
- **To try a commit first,** `just local-check` runs the check of `just merge` in a clean worktree and only prints the result. It includes `just red-first` if the commit's open pull request has the `behavior` label.

## The pull request

- **Title:** a Conventional Commit that names one behavior in one sentence. If it needs "and", make it two pull requests. Moving code and changing behavior are also two, so that a review of the move only looks for differences.
- **One for each behavior, not for each issue:** an issue with several independent points gets several. Preparation that changes nothing goes in first, on its own. A rule stays together with its test, scenario and documentation.
- **Pictures:** a pull request that changes what is seen shows it, before and after, in light and dark, with made-up data only ([how](CI.md#pictures-in-pull-requests)). Not needed for a change that a sentence tells just as well, such as a word or a menu item. They go on the branch `pr-assets`, never into `main`.
- **What a review finds** is fixed in the same pull request only if this change caused it, or if the promise in its title isn't true without it. Anything else becomes an issue.
- **Above about 500 changed lines,** look for a place to split before you ask for a review. If there is none, say why in the pull request.

## Merging

- **When everything else is done,** run `just merge <number>`, with up to three finished pull requests. A single one waits for others that are about to be done, unless the maintainer or another task waits for it. [What it does](CI.md#merging).
- **Resolve their review comments first:** it leaves out a pull request with an open one before the check, and names the file, and also one with the label `fast-lane` that changes a critical file.
- **It tests them on the current `main` itself,** so no `just local-check` before, and no merging `main` into the branch unless it names a conflict or asks for it. If it refuses because the scripts in your worktree aren't `main`'s, start it as it says.
- **If `main` moved twice,** isn't what was tested, or nobody knows whether something was merged, tell the maintainer instead of looping.
- **`CI`** runs on `main` once a day, not after merging. Don't wait for it, don't add macOS jobs to pull requests, and tell the maintainer when it fails.

## Stacked work

Stack work when that saves waiting, such as when two changes touch the same files or both add a migration.

1. Start the upper branch on the lower one, in a worktree of its own, but keep it on this Mac until the lower one is merged: `just red-first` judges a branch's first commit against `main`.
2. Then put only its own commits on the new `main` (`git rebase --onto origin/main <last commit of the lower branch>`), the `test:` commit first, and push it. So nothing pushed is ever rewritten.
3. If it was pushed already, that takes a new branch and a new pull request in place of the old one, because force-pushing still needs approval.

Each one is reviewed and merged as above, the lower one first.
