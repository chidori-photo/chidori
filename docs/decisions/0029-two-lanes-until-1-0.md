# 0029: Two lanes until 1.0

- **Status:** Accepted, by the maintainer on 2026-12-28.
- **Date:** 2026-12-28
- **Decides:** which changes get the full rigor before 1.0, what a merge tests, and when all of it comes back.

## Context

chidori has one user and changes every day. Proving each change with a scenario, a failing test, mutants and a separate review takes longer than most changes to the window themselves, and a bug there costs a minute. But since 2026-12-28 the catalog is the only place for the user's labels, ratings and keywords. A label that is lost or on the wrong photo can go unnoticed until the good backups are gone. So the risk decides, not a rule for everything.

## Decision

**Data lane**, with full rigor: a scenario, a failing test first (label `behavior`), mutants, and an independent review.

- the catalog, its migrations, and backups, also their settings
- what finds changes on the NAS, and which file is which
- whatever sets labels, ratings or keywords, also which photos that reaches: the selection, menus, keys, undo
- renaming and moving files, once it exists
- scripts that merge, release, back up or change real data
- concurrency that these depend on

**Fast lane**, label `fast-lane`: everything that is only looked at, such as layout, the toolbar, the sidebar, the wording and look of messages, zoom, motion and the look of Settings.

- No scenario, no failing test first, no mutants and no separate review. The main session reads the diff and looks at the result, in light and dark.
- Logic in the core still gets tests, because its rules are hard to find again later.
- New window tests come once a feature has settled. Existing tests stay, unless they pin a design that was replaced.
- Documents only for decisions, and where one would become wrong.

A change that belongs to both, or where it isn't clear, goes into the data lane.

**Merges** run the core's tests and those of the app that the change affects ([docs/CI.md](../CI.md#affected-tests)). All tests run every night, and before every release. So `main` can have a broken window test for a day, but a release can't.

## Lighter until 0.5

Approved by the maintainer on 2027-01-01, after an audit of the process ([#1416](https://github.com/nledford/chidori/issues/1416), [#1421](https://github.com/nledford/chidori/issues/1421)):

1. **Mutants in the data lane only** for rules that decide which photos a label, rating or keyword reaches, and that protect files and backups, or where a review doubts a test. In six lists of that day, 47 of 49 were noticed at the first try, and the other two only showed missing tests. The reviews of the same night found two ways in which a copy got a label for good ([#1386](https://github.com/nledford/chidori/issues/1386)), so the reviews stay.
2. **Merges in groups:** a finished pull request waits for others that are about to be done, up to three, unless somebody waits for it.
3. **Documents only for decisions, rules and what the user sees.** `docs/ARCHITECTURE.md` changes with modules, ports and invariants, not with each type. Scenarios stay.
4. **Rare faults wait** with the label `deferred` and a comment that says when they come back, if they neither lose what the user added nor leave it on a wrong photo for good.

**Given up:** some missing tests are noticed later, and a pull request can wait a while. **Comes back:** 1 and 3 before 0.5, 2 and 4 with the steps before 1.0.

## Faster until 0.5

Approved by the maintainer on 2027-01-02 ([#1505](https://github.com/nledford/chidori/issues/1505)). In the 200 pull requests merged from December 28 to January 2, the median from the first commit to the merge was 2.8 hours in the data lane (13 looked at) and 0.6 hours in the fast lane (10). 76 of the 200 were documents, tests, CI or refactoring. Three changes to messages, the folder tree and the state of the volume took three or four reviews each. Nearly every review found a real fault, and several were new in the fix before.

**The data lane has two parts:**

- **Critical:** what can lose or misplace a label, rating or keyword, writes or migrates the catalog, touches backups, decides which photo is shown, selected or changed, which file a picture came from or what is missing, changes files on the NAS, and the scripts that merge, release or check. All rules stay as they are. Every change to a file in [`scripts/critical-paths.txt`](../../scripts/critical-paths.txt) is critical, and so is any other change that does one of these things. The files decide, not the title, because such faults look harmless: Loupe view seems to be layout, but reports which photo is shown, and labels rely on that. If a critical file only gets another look, there is no behavior to test first, but the independent review stays.
- **Standard:** other behavior, such as the state of the volume, what is under way, or when a message appears and what it claims. Only its wording and look are for the fast lane. A scenario, a failing test first and one independent review. No mutants.

**In Standard, two rounds of review:** one of the change, one of the fixes. What the second finds is fixed with a failing test and without a third, or the change isn't merged. If a fix touches something critical, the change is critical.

**Besides:**

1. **About one pull request in five** is for the process, CI, documents or refactoring. Tests that protect data, and moves that prepare a feature, don't count.
2. **No new window tests** in the fast lane until a feature is two weeks old.
3. **Spikes** answer a question in two hours at most, with a prototype that is never merged, on temporary catalogs and without writing to the NAS. The result is to drop it or to rebuild it.
4. **An unfinished feature** may be merged if it is compiled out of releases. It has an issue with the date on which it is finished or removed, adds no migration and never writes the catalog. What it changes in other files follows their lane.
5. **Rare findings from reading the code** go into one list for each area instead of an issue each, unless they are critical.
6. **One release a day** at most, except for a fix. Who approves it stays as it is.
7. **Two critical changes** at a time, and one migration that isn't released yet.

**Given up:** some faults in messages and states are found in use. **Ends before 0.5,** with the list of critical files kept as long as there are two lanes.

**Rejected:** judging by the title or the label alone, because nobody notices a mistake in it; and a limit for reviews of critical changes, because those of these days found two ways to label a photo or folder wrongly that were older than the changes ([#1498](https://github.com/nledford/chidori/issues/1498), [#1500](https://github.com/nledford/chidori/issues/1500)).

## Not relaxed

The [invariants](../ARCHITECTURE.md#system-invariants), a backup before a release that changes the catalog, migrations that are never edited, tests in temporary folders, and Swift 6's strict concurrency without warnings.

## Back to full rigor

**Before 0.5,** the first version that renames files: 1 and 3 of [what is lighter until then](#lighter-until-05) and [what is faster](#faster-until-05) end, and every file operation is in the data lane, with a trial on copies.

**Before 1.0,** in this order:

1. No new features, only fixes.
2. All tests at each merge again: `few_tests_affected` in `scripts/checks.sh` goes.
3. Delete experiments and settings that nobody uses.
4. Go through the merged pull requests with the label `fast-lane`: what stayed gets scenarios and tests, most used first.
5. Failing test first for every bug fix.
6. Independent reviews by area: selection and labels, NAS access, the window, the rest.
7. Bring the documents up to date.
8. Rehearse on copies: an update from the oldest catalog, a restore, a NAS that disconnects during work.

It is ready when no known bug can lose or misplace what the user added, 14 nightly runs in a row passed without a second try, a restore and an update from an old catalog worked, every change with the label `fast-lane` has a test or a noted reason why not, and nothing that the maintainer reported from daily use still has to be worked around. There is no fixed time of use to wait for (the maintainer, 2027-01-01).

## Rejected

- **Less rigor everywhere:** a wrong label is seen too late to repair.
- **No tests at merges:** the core's tests take three minutes and find most of what is expensive later.
- **Full rigor only right before 1.0:** renaming and moving come earlier, and touch the original files.
