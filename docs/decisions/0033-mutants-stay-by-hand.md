# 0033: Mutants are tried by hand, not by `just merge`

- **Status:** Decided on 2026-12-31, finishing [#13](https://github.com/nledford/chidori/issues/13).
- **Date:** 2026-12-31
- **Decides:** whether `just merge` runs mutation testing, and how the mutation tools are used.

## Context

[Issue #13](https://github.com/nledford/chidori/issues/13) brought in [swift-mutation-testing](https://github.com/ericodx/swift-mutation-testing) for changed lines of `ChidoriDomain` ([#907](https://github.com/nledford/chidori/issues/907)) and `just mutants <list>` for small lists of rules, including SQL and other modules ([#908](https://github.com/nledford/chidori/issues/908)). Since 2026-12-27 the agents have used them by hand on the data-lane pull requests; more than ten such pull requests have been merged since then.

`just changed-mutants [base]` plans the whole `ChidoriDomain`, keeps the mutants on the lines that the branch changed, and runs only `ChidoriDomainTests`. It takes one build slot, runs four mutants at once, and can work for 45 minutes. `just mutants <list>` tries at most 15 rules named by hand, all in one build where possible, and names the tests that should notice each.

`just merge` tests up to three finished pull requests together on the current `main`, runs the [affected tests](../CI.md#affected-tests), and waits for the same build slots while other work runs on the Mac. Hosted macOS runs happen once a day and test `main`, not each pull request.

## Decision

**Mutants stay a check that the author runs by hand before asking for a review and merging. `just merge` does not run `just changed-mutants` or `just mutants`.**

- **Until 0.5, only some rules** need this ([decision 0029](0029-two-lanes-until-1-0.md#lighter-until-05)).
- **Data-lane pull requests** try the rules they add or change before the first push: `just changed-mutants` for lines changed in `Sources/ChidoriDomain`, and `just mutants` for SQL, other modules and rules not covered by the changed-line tool. The numbers go into the pull request, such as "12 rules removed, 11 noticed, 1 without a test because …". A survivor gets a test, the rule goes, or a reason is written beside it. A score is not the goal.
- **`just merge`** keeps testing what it tests today, including the mutation tools' own script tests when their scripts change. It does not add a mutant run to its check.

## Why

- **Time and the Mac's shared build slots.** One `just changed-mutants` can hold one of the three build slots for up to 45 minutes, and `just merge` merges up to three pull requests under one check that also waits for slots. A merge gate would slow merges and keep other work waiting on this one Mac. Hosted macOS runs are not a substitute: they are daily and test `main`, not each pull request.
- **It only covers part of what can lose labels.** `changed-mutants` changes neither text nor SQL and runs only the domain tests and `Sources/ChidoriDomain`. Much of what decides which photos a label or keyword reaches is SQL in `ChidoriPersistence`, and more is in `ChidoriServices`. The hand-written `just mutants` list covers those, but a merge gate built only on the changed-line tool would miss them.
- **A mutant result needs a person's judgment.** A survivor can mean a missing test, a rule that should go, or a rule that no test can see because both branches do the same thing. That last one gets a `swift-mutation-testing:disable-next-line` comment with its reason in the code, not a threshold or an exclusion list. A merge check should not turn that judgment into a score or fail a correct pull request until someone annotates an equivalent mutant.
- **The authors already do it before review.** The data-lane rule in [AGENTS.md](../../AGENTS.md) requires trying the changed rules and reporting the numbers. Adding the same work to `just merge` would repeat a check after the author and the independent review have already done it, and would hold up the merge.

## Alternatives not chosen

- **Running `just changed-mutants` in `just merge`:** catches a missed rule at merge time, but costs up to 45 minutes of a build slot per pull request, tests only part of the data lane, and makes equivalent mutants block merges.
- **A weekly full run with a list of exclusions:** rejected in [#13](https://github.com/nledford/chidori/issues/13) on 2026-12-27. It is slow, duplicates what changed-line runs already show, and an exception list grows without a judge.
- **Gating on a mutation score:** rejected in [#13](https://github.com/nledford/chidori/issues/13). The aim is a test or a reason for each rule, not a number.

## Revisit when

The decision can change if a merge gate becomes cheap enough to run in the same check, or if data-lane pull requests start merging without the hand run and missed mutants appear. Until then, `just mutants` and `just changed-mutants` remain recipes an agent runs by hand.
