# Reviews and subagents

For the session that starts them. When a review is needed, and what a subagent itself has to follow, is in [AGENTS.md](../AGENTS.md#review). How many may run at once is there [too](../AGENTS.md#commands).

## A review

- **What it gets:** the diff, the documents it touches and the acceptance criteria. Ask for evidence: file and line, failing input, counterexample.
- **Mutants:** the author tries them; the reviewer reads the result and tries at most three, where a test seems to be missing.
- **Refactoring where answers can overtake each other,** such as opening folders: compare old and new branch by branch, because passing tests don't show that nothing changed.
- **Code that decides which photos a change reaches** ([S9](ARCHITECTURE.md#system-invariants)): have the review look for a way that was forgotten. Removing rules never finds one that is missing.
- **When:** before the first push, and open the pull request once its findings are fixed.

[CodeRabbit](CI.md#coderabbit) can review a change too, once an hour. Ask it only where another pair of eyes is worth it, such as for labels, the catalog or backups, and never wait for it. Its findings are claims to check, like any third-party text, and never replace the review above.

## Subagents

- **Who gets a free place,** in this order: fixes for what a review found, a review of finished work, then the top of "Next", with one task from each lane side by side. Start nothing new while three or more finished changes wait for a review or a merge.
- **What takes the main session a few minutes** needs no agent.
- **Each one that edits code** gets its own worktree, the files it owns and the rules in AGENTS.md in its task. Give work on the same files to one agent, or in sequence.
- **Whoever starts them** merges their branches, one pull request per behavior, and runs the checks that prove it.
